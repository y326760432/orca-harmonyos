import { HostStore, PairedHostRecord } from '../../storage/HostStore';
import { LocalNotificationService } from '../../services/LocalNotificationService';
import { NativeSessionStatus, NativeSessionSummary } from '../../services/OrcaModels';
import {
  AgentStatusUpdate,
  OrcaNativeService,
  OrcaRemoteNotificationEvent
} from '../../services/OrcaNativeService';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from './OrcaRpcClient';
import { NetworkProxyConfig, ProxyError, ProxyErrorCode } from '../proxy/ProxyConfig';
import { ProxyConfigChangeListener, ProxyRoutingPolicy } from '../proxy/ProxyRoutingPolicy';
import { LocalProxyBridge } from '../proxy/LocalProxyBridge';
import { ArkWebProxyManager } from '../proxy/ArkWebProxyManager';

export interface HostConnectionBundle {
  host: PairedHostRecord;
  rpc: OrcaRpcClient;
  hostStatus: Record<string, Object>;
  capabilities: string[];
}

interface TrackedSessionMeta {
  kind: 'agent-chat' | 'terminal';
  sessionId: string;
  terminalHandle: string;
  tabId: string;
  paneKey: string;
  title: string;
  agent: string;
  worktreeId: string;
  worktreeSelector: string;
  worktreeName: string;
  worktreePath: string;
  repoName: string;
}

/**
 * Keeps one live E2EE v2 OrcaRpcClient alive across Index <-> NativeHostPage <-> NativeChatPage,
 * deduplicates concurrent connects, monitors global agent status/notifications to trigger local
 * HarmonyOS notifications, and manages on-demand background keep-alive when tasks are running.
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
  private inFlightRpc: OrcaRpcClient | null = null;
  private connectionGeneration: number = 0;
  private lastErrorCodeByHost: Map<string, ProxyErrorCode> = new Map();
  private proxyListener: ProxyConfigChangeListener | null = null;

  // Global notification & background keep-alive tracking
  private monitorStatusSubId: string = '';
  private monitorNotifySubId: string = '';
  private monitorConnListener: ConnectionListener | null = null;
  private lastMonitorGeneration: number = -1;
  private prevStatusBySession: Map<string, NativeSessionStatus> = new Map();
  private prevAttentionKeyBySession: Map<string, string> = new Map();
  private sessionMetaById: Map<string, TrackedSessionMeta> = new Map();
  private workingSessionIds: Set<string> = new Set();
  private pauseAfterIdleTimerId: number = -1;

  static getInstance(): HostSessionManager {
    if (!HostSessionManager.instance) {
      HostSessionManager.instance = new HostSessionManager();
    }
    return HostSessionManager.instance;
  }

  initProxyIntegration(): void {
    if (this.proxyListener) {
      return;
    }
    this.proxyListener = (prev: NetworkProxyConfig, next: NetworkProxyConfig) => {
      this.handleProxyConfigChanged(prev, next);
    };
    ProxyRoutingPolicy.getInstance().addConfigListener(this.proxyListener);
  }

  getLastConnectErrorCode(hostId: string): ProxyErrorCode | undefined {
    return this.lastErrorCodeByHost.get(hostId);
  }

  clearLastConnectErrorCode(hostId: string): void {
    this.lastErrorCodeByHost.delete(hostId);
  }

  /**
   * Section 4.8 lifecycle matrix on proxy configuration change:
   * - Cancels any in-flight RPC dial immediately (disconnect + clear inFlightPromise + bump generation)
   * - Preserves healthy private LAN connections when enabling smart proxy
   * - Reconnects active connections when proxy changed/disabled while viaProxy, or switched to always-relay on public direct
   * - Tears down LocalProxyBridge and syncs ArkWeb ProxyController
   */
  private handleProxyConfigChanged(_prev: NetworkProxyConfig, next: NetworkProxyConfig): void {
    ArkWebProxyManager.getInstance().syncFromPolicy().catch(() => {});

    // Always cancel any in-flight dial so stale proxy attempts cannot win after config changed
    const cancelledInFlightHostId = this.inFlightHostId;
    if (this.inFlightRpc) {
      const stale = this.inFlightRpc;
      this.inFlightRpc = null;
      this.inFlightPromise = null;
      this.inFlightHostId = '';
      this.connectionGeneration += 1;
      stale.disconnect();
    }

    const active = this.activeRpc;
    const hostId = this.activeHostId;
    if (!active || hostId.length === 0) {
      LocalProxyBridge.getInstance().stop().catch(() => {});
      if (cancelledInFlightHostId.length > 0) {
        this.prewarmHost(cancelledInFlightHostId);
      }
      return;
    }

    const snap = active.getSnapshot();
    const isConnectedPrivateLan =
      snap.state === 'connected' &&
      snap.activePath !== 'relay' &&
      snap.endpointScope === 'private' &&
      !snap.viaProxy;

    if (isConnectedPrivateLan) {
      // LAN direct stays undisturbed; stop old bridge if unused
      LocalProxyBridge.getInstance().stop().catch(() => {});
      return;
    }

    const mustReconnect =
      snap.viaProxy ||
      (next.enabled && next.routingMode === 'always-relay' && snap.endpointScope === 'public' && !snap.viaProxy) ||
      snap.state !== 'connected';

    if (mustReconnect) {
      this.disconnectActive();
      LocalProxyBridge.getInstance().stop()
        .catch(() => {})
        .finally(() => {
          this.prewarmHost(hostId);
        });
    } else {
      LocalProxyBridge.getInstance().stop().catch(() => {});
    }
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

  hasActiveWorkingSessions(): boolean {
    return this.workingSessionIds.size > 0;
  }

  /**
   * Called by NativeHostPage / NativeChatPage to cache rich session metadata so notification taps
   * can jump straight into the exact NativeChatPage with full worktree context.
   */
  rememberSessionMetas(sessions: NativeSessionSummary[]): void {
    for (let i = 0; i < sessions.length; i++) {
      const s = sessions[i];
      const meta: TrackedSessionMeta = {
        kind: s.kind,
        sessionId: s.sessionId,
        terminalHandle: s.terminalHandle,
        tabId: s.tabId,
        paneKey: s.paneKey,
        title: s.title,
        agent: s.agent,
        worktreeId: s.worktreeId,
        worktreeSelector: s.worktreeSelector,
        worktreeName: s.worktreeName,
        worktreePath: s.worktreePath,
        repoName: s.repoName
      };
      if (s.sessionId.length > 0) {
        this.sessionMetaById.set(s.sessionId, meta);
        if (s.status === 'working') {
          this.workingSessionIds.add(s.sessionId);
        }
      }
      if (s.paneKey.length > 0) {
        this.sessionMetaById.set(`pane:${s.paneKey}`, meta);
      }
      if (s.tabId.length > 0) {
        this.sessionMetaById.set(`tab:${s.tabId}`, meta);
      }
      if (s.terminalHandle.length > 0) {
        this.sessionMetaById.set(`term:${s.terminalHandle}`, meta);
      }
    }
  }

  private resolveTrackedMeta(evt: OrcaRemoteNotificationEvent): TrackedSessionMeta | undefined {
    if (evt.sessionId.length > 0) {
      const bySid = this.sessionMetaById.get(evt.sessionId);
      if (bySid) {
        return bySid;
      }
    }
    if (evt.paneKey.length > 0) {
      const byPane = this.sessionMetaById.get(`pane:${evt.paneKey}`);
      if (byPane) {
        return byPane;
      }
    }
    if (evt.tabId.length > 0) {
      const byTab = this.sessionMetaById.get(`tab:${evt.tabId}`);
      if (byTab) {
        return byTab;
      }
    }
    if (evt.terminalHandle.length > 0) {
      const byTerm = this.sessionMetaById.get(`term:${evt.terminalHandle}`);
      if (byTerm) {
        return byTerm;
      }
    }
    // Last-resort lookup by worktreeId + title if desktop notification omitted explicit sessionId
    const cleanTitle = evt.title.trim().toLowerCase();
    if (cleanTitle.length > 0) {
      let matched: TrackedSessionMeta | undefined = undefined;
      this.sessionMetaById.forEach((m: TrackedSessionMeta, key: string) => {
        if (matched || key.includes(':')) {
          return;
        }
        const mTitle = m.title.trim().toLowerCase();
        if (mTitle.length === 0) {
          return;
        }
        const titleMatches = cleanTitle === mTitle || cleanTitle.includes(mTitle);
        const wtMatches = evt.worktreeId.length === 0 || m.worktreeId === evt.worktreeId;
        if (titleMatches && wtMatches) {
          matched = m;
        }
      });
      if (matched) {
        return matched;
      }
    }
    return undefined;
  }

  markSessionWorking(sessionId: string): void {
    if (sessionId.length > 0) {
      this.workingSessionIds.add(sessionId);
      this.prevStatusBySession.set(sessionId, 'working');
    }
  }

  private clearPauseAfterIdleTimer(): void {
    if (this.pauseAfterIdleTimerId >= 0) {
      clearTimeout(this.pauseAfterIdleTimerId);
      this.pauseAfterIdleTimerId = -1;
    }
  }

  onAppBackground(): void {
    this.isAppBackgrounded = true;
    this.clearPauseAfterIdleTimer();
    const shouldKeepAlive =
      this.activeRpc !== null &&
      this.hasActiveWorkingSessions() &&
      HostStore.getInstance().getNotificationsEnabled() &&
      HostStore.getInstance().getBackgroundKeepAliveEnabled();

    if (shouldKeepAlive && this.activeRpc !== null) {
      const rpcRef = this.activeRpc;
      rpcRef.setAppBackgrounded(true, true);
      LocalNotificationService.getInstance().startBackgroundKeepAlive()
        .then((started: boolean) => {
          if (!started && this.isAppBackgrounded && this.activeRpc === rpcRef) {
            rpcRef.setAppBackgrounded(true, false);
          }
        })
        .catch(() => {});
    } else if (this.activeRpc !== null) {
      this.activeRpc.setAppBackgrounded(true, false);
    }
  }

  onAppForeground(): void {
    this.isAppBackgrounded = false;
    this.clearPauseAfterIdleTimer();
    LocalNotificationService.getInstance().stopBackgroundKeepAlive().catch(() => {});
    if (this.activeRpc !== null) {
      this.activeRpc.setAppBackgrounded(false, false);
    }
  }

  private detachMonitorConnListener(): void {
    if (this.activeRpc !== null && this.monitorConnListener !== null) {
      this.activeRpc.removeListener(this.monitorConnListener);
    }
    this.monitorConnListener = null;
    this.lastMonitorGeneration = -1;
  }

  private attachMonitorConnListener(rpc: OrcaRpcClient, hostId: string): void {
    this.detachMonitorConnListener();
    this.lastMonitorGeneration = rpc.getSnapshot().generation;
    const listener: ConnectionListener = {
      onStateChange: (snap: RpcConnectionSnapshot) => {
        if (this.activeRpc !== rpc) {
          return;
        }
        if (snap.state === 'connected' && snap.generation !== this.lastMonitorGeneration) {
          this.lastMonitorGeneration = snap.generation;
          this.startGlobalNotificationMonitor(rpc, hostId);
        }
      }
    };
    this.monitorConnListener = listener;
    rpc.addListener(listener);
  }

  private stopGlobalNotificationMonitor(): void {
    this.clearPauseAfterIdleTimer();
    if (this.activeRpc !== null) {
      if (this.monitorStatusSubId.length > 0) {
        this.activeRpc.unsubscribe(this.monitorStatusSubId);
      }
      if (this.monitorNotifySubId.length > 0) {
        this.activeRpc.unsubscribe(this.monitorNotifySubId);
      }
    }
    this.monitorStatusSubId = '';
    this.monitorNotifySubId = '';
    this.prevStatusBySession.clear();
    this.prevAttentionKeyBySession.clear();
    this.workingSessionIds.clear();
  }

  private startGlobalNotificationMonitor(rpc: OrcaRpcClient, hostId: string): void {
    this.stopGlobalNotificationMonitor();

    // Gently prompt notification permission once when connected if notifications are enabled
    if (HostStore.getInstance().getNotificationsEnabled()) {
      LocalNotificationService.getInstance().requestNotificationPermission(false).catch(() => {});
    }

    this.monitorStatusSubId = OrcaNativeService.subscribeAgentSessionStatus(rpc, {
      onSnapshot: (updates: AgentStatusUpdate[]) => {
        if (this.activeRpc !== rpc) {
          return;
        }
        this.prevStatusBySession.clear();
        this.prevAttentionKeyBySession.clear();
        this.workingSessionIds.clear();
        for (let i = 0; i < updates.length; i++) {
          const u = updates[i];
          this.prevStatusBySession.set(u.sessionId, u.status);
          if (u.attentionKey && u.attentionKey.length > 0) {
            this.prevAttentionKeyBySession.set(u.sessionId, u.attentionKey);
          }
          if (u.status === 'working') {
            this.workingSessionIds.add(u.sessionId);
          }
          this.upsertMetaFromStatus(u);
        }
      },
      onStatus: (update: AgentStatusUpdate) => {
        if (this.activeRpc !== rpc) {
          return;
        }
        this.handleLiveStatusForNotification(hostId, update);
      },
      onRemoved: (sessionIds: string[]) => {
        for (let i = 0; i < sessionIds.length; i++) {
          this.prevStatusBySession.delete(sessionIds[i]);
          this.prevAttentionKeyBySession.delete(sessionIds[i]);
          this.workingSessionIds.delete(sessionIds[i]);
        }
      },
      onConversationNames: (namesBySessionId: Map<string, string>) => {
        namesBySessionId.forEach((name: string, sid: string) => {
          const existing = this.sessionMetaById.get(sid);
          if (existing) {
            existing.title = name;
          } else {
            this.sessionMetaById.set(sid, {
              kind: 'agent-chat',
              sessionId: sid,
              terminalHandle: '',
              tabId: `agent-session:${sid}`,
              paneKey: `agent-session:${sid}`,
              title: name,
              agent: 'Agent',
              worktreeId: '',
              worktreeSelector: '',
              worktreeName: '',
              worktreePath: '',
              repoName: ''
            });
          }
        });
      }
    });

    this.monitorNotifySubId = OrcaNativeService.subscribeNotifications(rpc, (evt: OrcaRemoteNotificationEvent) => {
      if (this.activeRpc !== rpc) {
        return;
      }
      this.handleRemoteNotificationEvent(hostId, evt);
    });
  }

  private upsertMetaFromStatus(u: AgentStatusUpdate): void {
    const existing = this.sessionMetaById.get(u.sessionId);
    if (existing) {
      if (u.title.length > 0) {
        existing.title = u.title;
      }
      if (u.agent.length > 0) {
        existing.agent = u.agent;
      }
      if (u.workspaceId.length > 0 && existing.worktreeId.length === 0) {
        existing.worktreeId = u.workspaceId;
      }
      return;
    }
    this.sessionMetaById.set(u.sessionId, {
      kind: 'agent-chat',
      sessionId: u.sessionId,
      terminalHandle: '',
      tabId: `agent-session:${u.sessionId}`,
      paneKey: `agent-session:${u.sessionId}`,
      title: u.title.length > 0 ? u.title : `${u.agent} 对话`,
      agent: u.agent,
      worktreeId: u.workspaceId,
      worktreeSelector: u.workspaceId.length > 0 ? `id:${u.workspaceId}` : '',
      worktreeName: '',
      worktreePath: '',
      repoName: ''
    });
  }

  private handleLiveStatusForNotification(hostId: string, u: AgentStatusUpdate): void {
    const prevStatus = this.prevStatusBySession.get(u.sessionId);
    const prevAttnKey = this.prevAttentionKeyBySession.get(u.sessionId) ?? '';
    const nextAttnKey = u.attentionKey ?? '';

    this.upsertMetaFromStatus(u);
    this.prevStatusBySession.set(u.sessionId, u.status);
    if (nextAttnKey.length > 0) {
      this.prevAttentionKeyBySession.set(u.sessionId, nextAttnKey);
    } else if (u.status !== 'attention') {
      this.prevAttentionKeyBySession.delete(u.sessionId);
    }

    if (u.status === 'working') {
      this.workingSessionIds.add(u.sessionId);
      this.clearPauseAfterIdleTimer();
      return;
    }
    this.workingSessionIds.delete(u.sessionId);

    const meta = this.sessionMetaById.get(u.sessionId);
    const sessionTitle = (meta && meta.title.length > 0) ? meta.title : (u.title || `${u.agent} 对话`);
    const notifySvc = LocalNotificationService.getInstance();

    // 1. Attention needed (Approval or Ask-Question)
    const isNewAttention = u.status === 'attention' &&
      (prevStatus !== 'attention' || (nextAttnKey.length > 0 && nextAttnKey !== prevAttnKey));
    if (isNewAttention) {
      const body = (u.attentionReason && u.attentionReason.length > 0)
        ? u.attentionReason
        : (u.preview.length > 0 ? u.preview : 'Agent 正在等待你的手动确认');
      notifySvc.publishAgentNotification({
        eventKind: 'attention',
        dedupeKey: `attn:${u.sessionId}:${nextAttnKey || 'prompt'}`,
        title: `需要确认 · ${sessionTitle}`,
        body,
        hostId,
        sessionId: u.sessionId,
        sessionTitle,
        agent: meta ? meta.agent : u.agent,
        worktreeId: meta ? meta.worktreeId : u.workspaceId,
        worktreeSelector: meta ? meta.worktreeSelector : '',
        worktreeName: meta ? meta.worktreeName : '',
        worktreePath: meta ? meta.worktreePath : '',
        repoName: meta ? meta.repoName : ''
      }).catch(() => {});
    } else if (prevStatus === 'working' && u.status === 'idle' && u.turnOutcome !== 'cancelled') {
      // 2. Task completed (working -> idle)
      const body = u.preview.length > 0 ? u.preview : 'Agent 已完成任务，点击查看回复';
      notifySvc.publishAgentNotification({
        eventKind: 'completed',
        dedupeKey: `done:${u.sessionId}`,
        title: `任务已完成 · ${sessionTitle}`,
        body,
        hostId,
        sessionId: u.sessionId,
        sessionTitle,
        agent: meta ? meta.agent : u.agent,
        worktreeId: meta ? meta.worktreeId : u.workspaceId,
        worktreeSelector: meta ? meta.worktreeSelector : '',
        worktreeName: meta ? meta.worktreeName : '',
        worktreePath: meta ? meta.worktreePath : '',
        repoName: meta ? meta.repoName : ''
      }).catch(() => {});
    } else if (prevStatus === 'working' && u.status === 'error') {
      // 3. Task failed / error
      const body = u.preview.length > 0 ? u.preview : '任务执行出现异常，点击查看详情';
      notifySvc.publishAgentNotification({
        eventKind: 'error',
        dedupeKey: `err:${u.sessionId}`,
        title: `任务异常 · ${sessionTitle}`,
        body,
        hostId,
        sessionId: u.sessionId,
        sessionTitle,
        agent: meta ? meta.agent : u.agent,
        worktreeId: meta ? meta.worktreeId : u.workspaceId,
        worktreeSelector: meta ? meta.worktreeSelector : '',
        worktreeName: meta ? meta.worktreeName : '',
        worktreePath: meta ? meta.worktreePath : '',
        repoName: meta ? meta.repoName : ''
      }).catch(() => {});
    }

    // If app is in background and all working tasks finished, release continuous task after a short grace window
    if (this.isAppBackgrounded && !this.hasActiveWorkingSessions() && notifySvc.isBackgroundKeepAliveActive()) {
      notifySvc.scheduleStopBackgroundKeepAlive(4000);
      this.clearPauseAfterIdleTimer();
      this.pauseAfterIdleTimerId = setTimeout(() => {
        this.pauseAfterIdleTimerId = -1;
        if (this.isAppBackgrounded && !this.hasActiveWorkingSessions() && this.activeRpc !== null) {
          this.activeRpc.setAppBackgrounded(true, false);
        }
      }, 4500);
    }
  }

  private handleRemoteNotificationEvent(hostId: string, evt: OrcaRemoteNotificationEvent): void {
    // Only act on completion / needs-input / attention / bell events
    const state = evt.agentState.toLowerCase();
    const isAttention = state === 'attention' || state === 'waiting' || state === 'permission' ||
      state === 'approval' || state === 'question' || state === 'needs-input';
    const isCompleted = state === 'done' || state === 'completed' || state === 'idle' ||
      evt.source === 'agent-task-complete' || evt.source === 'terminal-bell';
    if (!isAttention && !isCompleted) {
      return;
    }
    const meta = this.resolveTrackedMeta(evt);
    const resolvedSessionId = evt.sessionId.length > 0 ? evt.sessionId : (meta ? meta.sessionId : '');
    const resolvedTerminalHandle = evt.terminalHandle.length > 0 ? evt.terminalHandle : (meta ? meta.terminalHandle : '');
    const resolvedTabId = evt.tabId.length > 0 ? evt.tabId : (meta ? meta.tabId : '');
    if (resolvedTerminalHandle.length > 0) {
      this.workingSessionIds.delete(`term:${resolvedTerminalHandle}`);
    }
    if (resolvedSessionId.length > 0) {
      this.workingSessionIds.delete(resolvedSessionId);
    }
    const sessionTitle = (meta && meta.title.length > 0) ? meta.title : evt.title;
    const dedupeKey = resolvedSessionId.length > 0
      ? (isAttention ? `attn:${resolvedSessionId}:prompt` : `done:${resolvedSessionId}`)
      : `remote:${evt.notificationId}:${evt.title}`;

    const notifySvc = LocalNotificationService.getInstance();
    notifySvc.publishAgentNotification({
      eventKind: isAttention ? 'attention' : 'completed',
      dedupeKey,
      title: evt.title.length > 0 ? evt.title : (isAttention ? `需要确认 · ${sessionTitle}` : `任务已完成 · ${sessionTitle}`),
      body: evt.body.length > 0 ? evt.body : (isAttention ? 'Agent 正在等待你的确认' : 'Agent 已完成任务'),
      hostId,
      sessionId: resolvedSessionId,
      terminalHandle: resolvedTerminalHandle,
      tabId: resolvedTabId,
      kind: resolvedSessionId.length === 0 && resolvedTerminalHandle.length > 0 ? 'terminal' : 'agent-chat',
      sessionTitle,
      agent: meta ? meta.agent : 'Agent',
      worktreeId: meta ? meta.worktreeId : evt.worktreeId,
      worktreeSelector: meta ? meta.worktreeSelector : '',
      worktreeName: meta ? meta.worktreeName : '',
      worktreePath: meta ? meta.worktreePath : '',
      repoName: meta ? meta.repoName : ''
    }).catch(() => {});

    if (this.isAppBackgrounded && !this.hasActiveWorkingSessions() && notifySvc.isBackgroundKeepAliveActive()) {
      notifySvc.scheduleStopBackgroundKeepAlive(4000);
      this.clearPauseAfterIdleTimer();
      this.pauseAfterIdleTimerId = setTimeout(() => {
        this.pauseAfterIdleTimerId = -1;
        if (this.isAppBackgrounded && !this.hasActiveWorkingSessions() && this.activeRpc !== null) {
          this.activeRpc.setAppBackgrounded(true, false);
        }
      }, 4500);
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
      this.detachMonitorConnListener();
      this.stopGlobalNotificationMonitor();
      this.activeRpc.disconnect();
      this.activeRpc = null;
    }

    const generation = ++this.connectionGeneration;
    const connectTask = this.performConnect(host, generation, onStage, onLog)
      .finally(() => {
        if (this.connectionGeneration === generation) {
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
    generation: number,
    onStage?: (stage: string) => void,
    onLog?: (line: string) => void
  ): Promise<HostConnectionBundle> {
    if (onStage) {
      onStage(`正在建立 E2EE v2 连接...`);
    }

    const rpc = new OrcaRpcClient(host);
    this.inFlightRpc = rpc;
    rpc.setAutoReconnect(true);
    if (this.isAppBackgrounded) {
      rpc.setAppBackgrounded(true, LocalNotificationService.getInstance().isBackgroundKeepAliveActive());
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
      if (this.connectionGeneration !== generation) {
        throw new Error('主机连接已切换');
      }
      if (this.inFlightRpc === rpc) {
        this.inFlightRpc = null;
      }
      this.lastErrorCodeByHost.delete(host.id);
      this.activeHostId = host.id;
      this.activeRpc = rpc;
      this.activeHostRecord = host;

      // Start global notification & background keep-alive monitor (and re-attach on auto-reconnect)
      this.startGlobalNotificationMonitor(rpc, host.id);
      this.attachMonitorConnListener(rpc, host.id);

      // Run status.get + relay refresh + lastConnected persistence in background so workspace list loads immediately
      this.refreshHostMetadataInBackground(rpc, host);

      return {
        host,
        rpc,
        hostStatus: this.activeHostStatus,
        capabilities: this.activeCapabilities
      };
    } catch (e) {
      if (this.inFlightRpc === rpc) {
        this.inFlightRpc = null;
      }
      const errCode = e instanceof ProxyError ? e.code : rpc.getLastErrorCode();
      if (errCode) {
        this.lastErrorCodeByHost.set(host.id, errCode);
      }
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
        if (relay && this.activeRpc === rpc) {
          host.relay = relay;
          HostStore.getInstance().upsertHost(host).catch(() => {});
        }
      })
      .catch(() => {});
  }

  disconnectHostIfActive(hostId: string): void {
    if (this.activeHostId === hostId || this.inFlightHostId === hostId) {
      this.disconnectActive();
    }
  }

  disconnectActive(): void {
    this.connectionGeneration += 1;
    this.detachMonitorConnListener();
    this.stopGlobalNotificationMonitor();
    LocalNotificationService.getInstance().stopBackgroundKeepAlive().catch(() => {});
    if (this.inFlightRpc !== null) {
      this.inFlightRpc.disconnect();
      this.inFlightRpc = null;
    }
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
