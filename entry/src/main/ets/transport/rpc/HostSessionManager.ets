import { HostStore, PairedHostRecord } from '../../storage/HostStore';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from './OrcaRpcClient';

export interface HostConnectionBundle {
  host: PairedHostRecord;
  rpc: OrcaRpcClient;
  hostStatus: Record<string, Object>;
  capabilities: string[];
}

/**
 * Keeps one live E2EE v2 OrcaRpcClient alive while the app is in the foreground across
 * Index <-> NativeHostPage <-> NativeChatPage transitions, deduplicates concurrent connects
 * (so Index pre-warming seamlessly hands off to NativeHostPage), and pauses timers in background.
 */
export class HostSessionManager {
  private static instance: HostSessionManager | null = null;
  private activeHostId: string = '';
  private activeRpc: OrcaRpcClient | null = null;
  private activeHostRecord: PairedHostRecord | null = null;
  private activeHostStatus: Record<string, Object> = {};
  private activeCapabilities: string[] = [];
  private isAppBackgrounded: boolean = false;

  // In-flight handshake deduplication
  private inFlightHostId: string = '';
  private inFlightPromise: Promise<HostConnectionBundle> | null = null;

  static getInstance(): HostSessionManager {
    if (!HostSessionManager.instance) {
      HostSessionManager.instance = new HostSessionManager();
    }
    return HostSessionManager.instance;
  }

  getActiveRpc(hostId: string): OrcaRpcClient | null {
    if (this.activeHostId === hostId && this.activeRpc !== null) {
      return this.activeRpc;
    }
    return null;
  }

  getActiveHost(hostId: string): PairedHostRecord | null {
    if (this.activeHostId === hostId && this.activeHostRecord !== null) {
      return this.activeHostRecord;
    }
    return HostStore.getInstance().getHostById(hostId);
  }

  getActiveCapabilities(hostId: string): string[] {
    if (this.activeHostId === hostId) {
      return this.activeCapabilities;
    }
    return [];
  }

  getActiveHostStatus(hostId: string): Record<string, Object> {
    if (this.activeHostId === hostId) {
      return this.activeHostStatus;
    }
    return {};
  }

  onAppBackground(): void {
    this.isAppBackgrounded = true;
    if (this.activeRpc !== null) {
      this.activeRpc.setAppBackgrounded(true);
    }
  }

  onAppForeground(): void {
    this.isAppBackgrounded = false;
    if (this.activeRpc !== null) {
      this.activeRpc.setAppBackgrounded(false);
    }
  }

  /**
   * Silently pre-warms the E2EE v2 connection to a host in the foreground (e.g. from Index).
   * If the user taps the host while pre-warming is still running, ensureConnected() joins the same promise.
   */
  prewarmHost(hostId: string): void {
    if (this.isAppBackgrounded || hostId.length === 0) {
      return;
    }
    if (
      this.activeHostId === hostId &&
      this.activeRpc !== null &&
      this.activeRpc.getSnapshot().state === 'connected'
    ) {
      return;
    }
    if (this.inFlightHostId === hostId && this.inFlightPromise !== null) {
      return;
    }
    this.ensureConnected(hostId).catch(() => {
      // silent background prewarm failure is harmless; foreground tap will retry with UI feedback
    });
  }

  async ensureConnected(
    hostId: string,
    onStage?: (stage: string) => void,
    onLog?: (line: string) => void
  ): Promise<HostConnectionBundle> {
    const host = HostStore.getInstance().getHostById(hostId);
    if (!host) {
      throw new Error('未找到该主机记录');
    }

    // Fast path: already connected to this host
    if (
      this.activeHostId === hostId &&
      this.activeRpc !== null &&
      this.activeRpc.getSnapshot().state === 'connected'
    ) {
      this.activeHostRecord = host;
      return {
        host,
        rpc: this.activeRpc,
        hostStatus: this.activeHostStatus,
        capabilities: this.activeCapabilities
      };
    }

    // Join an existing in-flight connect for the same host (e.g. started by Index prewarm)
    if (this.inFlightHostId === hostId && this.inFlightPromise !== null) {
      if (onStage) {
        onStage('正在完成加密握手...');
      }
      return this.inFlightPromise;
    }

    if (this.activeHostId !== hostId) {
      this.disconnectActive();
    } else if (this.activeRpc !== null) {
      this.activeRpc.disconnect();
      this.activeRpc = null;
    }

    const connectTask = this.performConnect(host, onStage, onLog)
      .finally(() => {
        if (this.inFlightHostId === hostId) {
          this.inFlightHostId = '';
          this.inFlightPromise = null;
        }
      });

    this.inFlightHostId = hostId;
    this.inFlightPromise = connectTask;
    return connectTask;
  }

  private async performConnect(
    host: PairedHostRecord,
    onStage?: (stage: string) => void,
    onLog?: (line: string) => void
  ): Promise<HostConnectionBundle> {
    if (onStage) {
      onStage(`正在建立 E2EE v2 连接...`);
    }

    const rpc = new OrcaRpcClient(host);
    rpc.setAutoReconnect(true);
    if (this.isAppBackgrounded) {
      rpc.setAppBackgrounded(true);
    }
    const bootListener: ConnectionListener = {
      onLog: (line: string) => {
        if (onLog) {
          onLog(line);
        }
      },
      onStateChange: (_snap: RpcConnectionSnapshot) => {}
    };
    rpc.addListener(bootListener);

    try {
      await rpc.connect();
      this.activeHostId = host.id;
      this.activeRpc = rpc;
      this.activeHostRecord = host;

      // Run status.get + relay refresh + lastConnected persistence in background so workspace list loads immediately
      this.refreshHostMetadataInBackground(rpc, host);

      return {
        host,
        rpc,
        hostStatus: this.activeHostStatus,
        capabilities: this.activeCapabilities
      };
    } catch (e) {
      rpc.removeListener(bootListener);
      rpc.disconnect();
      throw e as Error;
    } finally {
      rpc.removeListener(bootListener);
    }
  }

  private refreshHostMetadataInBackground(rpc: OrcaRpcClient, host: PairedHostRecord): void {
    host.lastConnected = Date.now();
    HostStore.getInstance().upsertHost(host).catch(() => {});

    rpc.sendRequest('status.get', null, 15000)
      .then((statusResp) => {
        if (statusResp.ok && statusResp.result && this.activeRpc === rpc) {
          const hostStatus = statusResp.result as Record<string, Object>;
          this.activeHostStatus = hostStatus;
          this.activeCapabilities = Array.isArray(hostStatus['capabilities'])
            ? (hostStatus['capabilities'] as string[])
            : [];
        }
      })
      .catch(() => {});

    rpc.ensureRelayProvisioned()
      .then((relay) => {
        if (relay) {
          host.relay = relay;
          HostStore.getInstance().upsertHost(host).catch(() => {});
        }
      })
      .catch(() => {});
  }

  disconnectHostIfActive(hostId: string): void {
    if (this.activeHostId === hostId) {
      this.disconnectActive();
    }
  }

  disconnectActive(): void {
    if (this.activeRpc !== null) {
      this.activeRpc.disconnect();
      this.activeRpc = null;
    }
    this.activeHostId = '';
    this.activeHostRecord = null;
    this.activeHostStatus = {};
    this.activeCapabilities = [];
    this.inFlightHostId = '';
    this.inFlightPromise = null;
  }
}
