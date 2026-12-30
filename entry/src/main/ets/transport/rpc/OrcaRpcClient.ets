import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  E2EEv2ClientSession,
  E2EEReadyMessage,
  generateEd25519DeviceKeyPair,
  signDeviceProof,
  tryUnpackCompressedFrame
} from '../crypto/E2EEv2Session';
import { randomBytes, sha256, toBase64, toHex, utf8Decode, utf8Encode } from '../crypto/CryptoPrimitives';
import { PairedHostRecord, PairedHostRelayRecord } from '../../storage/HostStore';
import {
  EndpointScope,
  isProxyConfigUsable,
  ProxyError,
  ProxyErrorCode,
  ProxyProtocol,
  ResolvedProxyConfig
} from '../proxy/ProxyConfig';
import { classifyEndpointScope, extractEndpointTarget, ProxyRoutingPolicy } from '../proxy/ProxyRoutingPolicy';
import { BridgeLeaseHandle, LocalProxyBridge } from '../proxy/LocalProxyBridge';
import { ArkWebProxyManager } from '../proxy/ArkWebProxyManager';

export type ConnectionState =
  | 'disconnected'
  | 'connecting'
  | 'handshaking'
  | 'connected'
  | 'reconnecting'
  | 'auth-failed';

export interface RpcErrorPayload {
  code: string;
  message: string;
  data?: Object;
}

export interface RpcResponse {
  id: string;
  ok: boolean;
  result?: Object;
  error?: RpcErrorPayload;
  streaming?: boolean;
  _meta?: Object;
}

export interface RpcConnectionSnapshot {
  state: ConnectionState;
  reconnectAttempt: number;
  lastConnectedAt: number | null;
  lastInboundAt: number | null;
  generation: number;
  activePath: 'lan' | 'tailscale' | 'relay';
  endpointScope: EndpointScope;
  viaProxy: boolean;
  proxyProtocol?: ProxyProtocol;
  lastErrorCode?: ProxyErrorCode;
}

export interface StreamHandlers {
  onEvent: (payload: Object) => void;
  onBinary?: (bytes: Uint8Array) => void;
  onEnd: (reason: string) => void;
  onError: (err: RpcErrorPayload) => void;
}

interface PendingRequestEntry {
  resolve: (resp: RpcResponse) => void;
  reject: (err: Error) => void;
  timerId: number;
}

interface ActiveStreamEntry {
  id: string;
  method: string;
  subscriptionId?: string;
  streamId?: number;
  handlers: StreamHandlers;
}

interface TerminalSnapshotBuffer {
  streamId: number;
  meta: Record<string, Object>;
  chunks: string[];
}

export interface ConnectionListener {
  onStateChange?: (snapshot: RpcConnectionSnapshot) => void;
  onLog?: (line: string) => void;
}

const CONNECT_TIMEOUT_MS = 12000;
const DIRECT_WITH_RELAY_TIMEOUT_MS = 3500;
const DIRECT_RACE_HEADSTART_MS = 350;
const PROXY_FALLBACK_TRIGGER_MS = 1500;
const DEFAULT_RPC_TIMEOUT_MS = 30000;
const MAX_CONSECUTIVE_DECRYPT_FAILURES = 5;
const LIVENESS_IDLE_MS = 20000;
const RECONNECT_DELAYS_MS: number[] = [1000, 2000, 4000, 8000, 15000];

interface RaceAttempt {
  mode: 'direct' | 'relay';
  viaProxy: boolean;
  proxyProtocol?: ProxyProtocol;
  scope: EndpointScope;
  dialUrl: string;
  targetHost: string;
  targetPort: number;
  ws: webSocket.WebSocket;
  e2ee: E2EEv2ClientSession;
  relayOuterReady: boolean;
  relayAuthSent: boolean;
  authenticatedDeviceToken: string;
  settled: boolean;
  timerId: number;
  lease?: BridgeLeaseHandle;
}

interface PreparedWsDial {
  options: webSocket.WebSocketRequestOptions;
  lease?: BridgeLeaseHandle;
  targetHost: string;
  targetPort: number;
}

function isExplicitCredentialRejection(code: string): boolean {
  const lower = code.trim().toLowerCase();
  return (
    lower === 'invalid_credential' ||
    lower === 'expired' ||
    lower === 'unauthorized' ||
    lower === 'forbidden' ||
    lower === 'auth_failed' ||
    lower === 'auth-failed' ||
    lower === 'invalid_token' ||
    lower === 'token_expired' ||
    lower === 'token_invalid' ||
    lower === 'invalid_invite' ||
    lower === 'revoked'
  );
}

const CLIENT_CAPABILITIES: string[] = [
  'transport.compressed-frames.v1',
  'agent-session.structured.v1',
  'agent-session.structured.claude.v1',
  'agent-session.structured.registered-agents.v1',
  'agent-session.structured.pi-dialogs.v1',
  'agent-session.structured.client-launch-mode.v1',
  'agent-session.attachments.v1',
  'agent-session.attachments.phone.v1',
  'agent-session.coherent-model-catalog.v1',
  'agent-session.pending-send-result.v1',
  'agent-session.accepted-send.v1'
];

type CandidateState =
  | 'disabled'
  | 'idle'
  | 'connecting'
  | 'authenticating'
  | 'cancelled'
  | 'failed'
  | 'connected';

export class OrcaRpcClient {
  private static testCaPath: string = '';
  private static testProxyFallbackTriggerMs: number = PROXY_FALLBACK_TRIGGER_MS;
  private static testDirectRelayProxyPort: number = 0;

  static configureForTest(
    caPath: string,
    proxyFallbackTriggerMs: number = PROXY_FALLBACK_TRIGGER_MS,
    directRelayProxyPort: number = 0
  ): void {
    OrcaRpcClient.testCaPath = caPath;
    OrcaRpcClient.testProxyFallbackTriggerMs = Math.max(50, proxyFallbackTriggerMs);
    OrcaRpcClient.testDirectRelayProxyPort = Math.max(0, directRelayProxyPort);
  }

  private host: PairedHostRecord;
  private ws: webSocket.WebSocket | null = null;
  private e2ee: E2EEv2ClientSession | null = null;
  private state: ConnectionState = 'disconnected';
  private generation: number = 0;
  private reconnectAttempt: number = 0;
  private lastConnectedAt: number | null = null;
  private lastInboundAt: number | null = null;
  private consecutiveDecryptFailures: number = 0;
  // Keep the token used to authenticate this socket while a newly paired credential is saved.
  private authenticatedDeviceToken: string = '';
  private handshakeTimerId: number = -1;
  private reconnectTimerId: number = -1;
  private livenessTimerId: number = -1;
  private autoReconnect: boolean = false;
  private manuallyDisconnected: boolean = false;
  private appBackgrounded: boolean = false;
  private probeInFlight: boolean = false;
  private activeTransport: 'direct' | 'relay' = 'direct';
  private activeViaProxy: boolean = false;
  private activeProxyProtocol: ProxyProtocol | undefined = undefined;
  private activeEndpointScope: EndpointScope = 'private';
  private activeLease: BridgeLeaseHandle | null = null;
  private lastErrorCode: ProxyErrorCode | undefined = undefined;
  private inviteAuthSubmitted: boolean = false;
  private readonly isFirstTimePairingClient: boolean;
  private relayOuterReady: boolean = false;
  private activeRaceAttempts: RaceAttempt[] = [];
  private raceHeadstartTimerId: number = -1;
  private relayProxyTriggerTimerId: number = -1;
  private directProxyTriggerTimerId: number = -1;

  private reqSeq: number = 0;
  private pendingRequests: Map<string, PendingRequestEntry> = new Map();
  private activeStreams: Map<string, ActiveStreamEntry> = new Map();
  private terminalSnapshots: Map<number, TerminalSnapshotBuffer> = new Map();
  private sendQueue: string[] = [];
  private isSending: boolean = false;
  private listeners: Set<ConnectionListener> = new Set();

  private connectPromiseResolve: (() => void) | null = null;
  private connectPromiseReject: ((err: Error) => void) | null = null;

  constructor(host: PairedHostRecord, isFirstTimePairing?: boolean) {
    this.host = host;
    this.isFirstTimePairingClient = isFirstTimePairing !== undefined
      ? isFirstTimePairing
      : Boolean(host.relay?.resumeToken && !host.deviceSecretKeyB64);
  }

  getHost(): PairedHostRecord {
    return this.host;
  }

  updateHost(host: PairedHostRecord): void {
    this.host = host;
  }

  getTranscriptHash(): Uint8Array | null {
    return this.e2ee && this.e2ee.isEstablished() ? this.e2ee.getTranscriptHash() : null;
  }

  wasInviteAuthSubmitted(): boolean {
    return this.inviteAuthSubmitted;
  }

  getLastErrorCode(): ProxyErrorCode | undefined {
    return this.lastErrorCode;
  }

  getSnapshot(): RpcConnectionSnapshot {
    let activePath: 'lan' | 'tailscale' | 'relay' = 'lan';
    if (this.activeTransport === 'relay') {
      activePath = 'relay';
    } else if (this.host.endpoint.includes('100.') || this.host.endpoint.toLowerCase().includes('.ts.net')) {
      activePath = 'tailscale';
    }
    return {
      state: this.state,
      reconnectAttempt: this.reconnectAttempt,
      lastConnectedAt: this.lastConnectedAt,
      lastInboundAt: this.lastInboundAt,
      generation: this.generation,
      activePath,
      endpointScope: this.activeEndpointScope,
      viaProxy: this.activeViaProxy,
      proxyProtocol: this.activeProxyProtocol,
      lastErrorCode: this.lastErrorCode
    };
  }

  addListener(listener: ConnectionListener): void {
    this.listeners.add(listener);
  }

  removeListener(listener: ConnectionListener): void {
    this.listeners.delete(listener);
  }

  setAutoReconnect(enabled: boolean): void {
    this.autoReconnect = enabled;
    if (!enabled) {
      this.clearReconnectTimer();
    }
  }

  setAppBackgrounded(backgrounded: boolean, keepAliveInBackground: boolean = false): void {
    const shouldPauseTimers = backgrounded && !keepAliveInBackground;
    if (this.appBackgrounded === shouldPauseTimers) {
      return;
    }
    this.appBackgrounded = shouldPauseTimers;
    if (shouldPauseTimers) {
      this.log('App backgrounded; pausing liveness & reconnect timers');
      this.clearLivenessTimer();
      this.clearReconnectTimer();
      return;
    }
    this.log(backgrounded ? 'App backgrounded with keep-alive active' : 'App foregrounded; checking connection liveness');
    if (this.manuallyDisconnected) {
      return;
    }
    if (this.state === 'connected') {
      this.resetLivenessTimer();
      this.probeOrReconnect();
    } else if (this.autoReconnect && (this.state === 'disconnected' || this.state === 'reconnecting')) {
      this.forceReconnectNow();
    }
  }

  probeOrReconnect(): void {
    if (this.manuallyDisconnected || this.appBackgrounded) {
      return;
    }
    if (this.state === 'connected') {
      if (this.probeInFlight) {
        return;
      }
      this.probeInFlight = true;
      const probeGen = this.generation;
      this.sendRequest('status.get', { 'probe': true } as Record<string, Object>, 5000)
        .then(() => {
          this.probeInFlight = false;
        })
        .catch(() => {
          this.probeInFlight = false;
          if (this.manuallyDisconnected || this.appBackgrounded || this.generation !== probeGen) {
            return;
          }
          if (this.state === 'connected' || this.state === 'disconnected' || this.state === 'reconnecting') {
            this.log('Liveness probe failed; forcing reconnect');
            this.forceReconnectNow();
          }
        });
      return;
    }
    if (this.state === 'disconnected' || this.state === 'reconnecting') {
      this.forceReconnectNow();
    }
  }

  private forceReconnectNow(): void {
    if (this.appBackgrounded || this.manuallyDisconnected) {
      return;
    }
    this.clearReconnectTimer();
    this.probeInFlight = false;
    this.closeSocketOnly();
    this.rejectAllPending(new Error('Reconnecting'));
    this.endAllStreams('reconnecting');
    if (this.state !== 'disconnected') {
      this.setState('disconnected');
    }
    this.reconnectAttempt = 0;
    this.connect().catch(() => {
      this.scheduleReconnect();
    });
  }

  private log(msg: string): void {
    hilog.info(0xFF00, 'OrcaRpc', '%{public}s', msg);
    const line = `[${new Date().toISOString().slice(11, 23)}] ${msg}`;
    this.listeners.forEach((l: ConnectionListener) => {
      if (l.onLog) {
        l.onLog(line);
      }
    });
  }

  private setState(next: ConnectionState): void {
    this.state = next;
    const snap = this.getSnapshot();
    this.listeners.forEach((l: ConnectionListener) => {
      if (l.onStateChange) {
        l.onStateChange(snap);
      }
    });
  }

  private buildRelayWsUrl(relay: PairedHostRelayRecord): string {
    let base = relay.cellUrl.trim();
    if (base.startsWith('https://')) {
      base = 'wss://' + base.slice('https://'.length);
    } else if (base.startsWith('http://')) {
      base = 'ws://' + base.slice('http://'.length);
    }
    if (base.endsWith('/')) {
      base = base.slice(0, base.length - 1);
    }
    return `${base}/v1/connect/${encodeURIComponent(relay.relayHostId)}`;
  }

  private async prepareWsDial(
    dialUrl: string,
    mode: 'direct' | 'relay',
    scope: EndpointScope,
    useCustomProxy: boolean,
    proxyCfg: ResolvedProxyConfig
  ): Promise<PreparedWsDial> {
    const parsed = extractEndpointTarget(dialUrl);
    const targetHost = parsed ? parsed.host : '';
    const targetPort = parsed ? parsed.port : (dialUrl.startsWith('wss://') ? 443 : 80);

    // Highest priority: private/LAN/Tailscale targets ALWAYS bypass proxy explicitly.
    if (scope === 'private') {
      const opts: webSocket.WebSocketRequestOptions = { proxy: 'no-proxy' };
      if (OrcaRpcClient.testCaPath.length > 0 && dialUrl.startsWith('wss://')) {
        opts.caPath = OrcaRpcClient.testCaPath;
      }
      return {
        options: opts,
        targetHost,
        targetPort
      };
    }

    if (!useCustomProxy || !isProxyConfigUsable(proxyCfg)) {
      const opts: webSocket.WebSocketRequestOptions = {};
      if (OrcaRpcClient.testCaPath.length > 0 && dialUrl.startsWith('wss://')) {
        opts.caPath = OrcaRpcClient.testCaPath;
      }
      if (mode === 'relay' && OrcaRpcClient.testDirectRelayProxyPort > 0) {
        opts.proxy = {
          host: '10.0.2.2',
          port: OrcaRpcClient.testDirectRelayProxyPort,
          exclusionList: []
        };
      }
      return {
        options: opts,
        targetHost,
        targetPort
      };
    }

    // Security policy: Relay routed through an external proxy MUST use wss://
    if (mode === 'relay' && !dialUrl.toLowerCase().startsWith('wss://')) {
      throw new ProxyError('proxy_protocol_error', '经公网代理连接中继时必须使用 wss:// 加密协议');
    }

    // Unauthenticated HTTP proxy uses native HarmonyOS WebSocketRequestOptions.proxy directly
    if (proxyCfg.protocol === 'http' && proxyCfg.username.trim().length === 0) {
      const opts: webSocket.WebSocketRequestOptions = {
        proxy: {
          host: proxyCfg.host.trim(),
          port: proxyCfg.port,
          exclusionList: []
        }
      };
      if (OrcaRpcClient.testCaPath.length > 0 && dialUrl.startsWith('wss://')) {
        opts.caPath = OrcaRpcClient.testCaPath;
      }
      return {
        options: opts,
        targetHost,
        targetPort
      };
    }

    // Authenticated HTTP, HTTPS (TLS-in-TLS), and SOCKS5 (remote DNS) use LocalProxyBridge with exact host:port lease
    const lease = await LocalProxyBridge.getInstance().acquireTargetLease(
      proxyCfg,
      targetHost,
      targetPort,
      false
    );
    const bridgeOpts: webSocket.WebSocketRequestOptions = {
      proxy: {
        host: '127.0.0.1',
        port: lease.port,
        exclusionList: []
      }
    };
    if (OrcaRpcClient.testCaPath.length > 0 && dialUrl.startsWith('wss://')) {
      bridgeOpts.caPath = OrcaRpcClient.testCaPath;
    }
    return {
      options: bridgeOpts,
      lease,
      targetHost,
      targetPort
    };
  }

  async connect(): Promise<void> {
    this.manuallyDisconnected = false;
    if (this.state === 'connected') {
      return;
    }
    this.closeSocketOnly();
    this.clearReconnectTimer();
    this.generation += 1;
    const myGen = this.generation;
    this.consecutiveDecryptFailures = 0;
    this.lastErrorCode = undefined;
    this.inviteAuthSubmitted = false;
    this.setState(this.reconnectAttempt > 0 ? 'reconnecting' : 'connecting');

    const proxyCfg = await ProxyRoutingPolicy.getInstance().resolveActiveConfig();
    if (this.manuallyDisconnected || this.generation !== myGen) {
      throw new Error('连接已取消');
    }
    await this.connectWithRouting(proxyCfg, myGen);
  }

  async connectWithProxyOverrideForTest(proxyCfg: ResolvedProxyConfig): Promise<void> {
    this.manuallyDisconnected = false;
    if (this.state === 'connected') {
      return;
    }
    this.closeSocketOnly();
    this.clearReconnectTimer();
    this.generation += 1;
    const myGen = this.generation;
    this.consecutiveDecryptFailures = 0;
    this.lastErrorCode = undefined;
    this.inviteAuthSubmitted = false;
    this.setState(this.reconnectAttempt > 0 ? 'reconnecting' : 'connecting');
    await this.connectWithRouting(proxyCfg, myGen);
  }

  /**
   * Unified 4-quadrant Happy Eyeballs connection engine:
   * - Classifies host.endpoint and relay.cellUrl independently before dialing.
   * - Private endpoints always dial directly with proxy='no-proxy'.
   * - Public endpoints & Relay respect Custom Proxy OFF / smart / always-relay modes.
   * - First-time pairing enforces one-shot inviteToken protection; already-paired devices
   *   serialize relay-auth in-flight and allow proxy fallback if direct relay drops mid-auth.
   */
  private connectWithRouting(proxyCfg: ResolvedProxyConfig, myGen: number): Promise<void> {
    if (this.manuallyDisconnected || this.generation !== myGen) {
      return Promise.reject(new Error('连接已取消'));
    }
    const policy = ProxyRoutingPolicy.getInstance();
    const proxyEnabled = isProxyConfigUsable(proxyCfg);
    const alwaysProxy = proxyEnabled && proxyCfg.routingMode === 'always-relay';
    const smartProxy = proxyEnabled && proxyCfg.routingMode === 'smart';
    const hasRelay = Boolean(this.host.relay && this.host.relay.resumeToken);
    const isFirstTimePairing = this.isFirstTimePairingClient;

    const directScope: EndpointScope = classifyEndpointScope(this.host.endpoint, proxyCfg.bypassHosts);
    const relayUrl = hasRelay && this.host.relay ? this.buildRelayWsUrl(this.host.relay) : '';
    const relayScope: EndpointScope = hasRelay ? classifyEndpointScope(relayUrl, proxyCfg.bypassHosts) : 'public';

    const directTargetKey = `direct:${this.host.id}`;
    const relayTargetKey = `relay:${this.host.relay?.relayHostId ?? this.host.id}`;
    let preferProxyDirect = false;
    let preferProxyRelay = false;
    try {
      preferProxyDirect = smartProxy && directScope === 'public' && policy.isProxyPreferredForTarget(directTargetKey);
      preferProxyRelay = smartProxy && hasRelay && relayScope === 'public' && policy.isProxyPreferredForTarget(relayTargetKey);
    } catch {
      // HostStore may not be initialized in isolated unit tests
    }

    // Determine which candidates are planned in this dial round
    const wantDirectPlain = directScope === 'private' || !alwaysProxy;
    const wantDirectProxy = directScope === 'public' && proxyEnabled;
    const wantRelayPlain = hasRelay && (relayScope === 'private' || !alwaysProxy);
    const wantRelayProxy = hasRelay && relayScope === 'public' && proxyEnabled;

    return new Promise<void>((resolve, reject) => {
      this.connectPromiseReject = reject;
      let raceDone = false;
      let relayAuthInFlight = false;
      let inviteAuthConsumed = false;
      let proxyErrorSeen = false;

      let directPlainState: CandidateState = wantDirectPlain ? 'idle' : 'disabled';
      let directProxyState: CandidateState = wantDirectProxy ? 'idle' : 'disabled';
      let relayPlainState: CandidateState = wantRelayPlain ? 'idle' : 'disabled';
      let relayProxyState: CandidateState = wantRelayProxy ? 'idle' : 'disabled';
      let relayPlainRestarts = 0;
      let relayProxyRestarts = 0;

      let lastError: Error = new Error('Connection failed');
      let lastClassifiedCode: ProxyErrorCode | undefined = undefined;

      const isTerminalState = (st: CandidateState): boolean => {
        return st === 'disabled' || st === 'failed' || st === 'cancelled';
      };

      const allExhausted = (): boolean => {
        return (
          isTerminalState(directPlainState) &&
          isTerminalState(directProxyState) &&
          isTerminalState(relayPlainState) &&
          isTerminalState(relayProxyState)
        );
      };

      const finishWin = (winner: RaceAttempt): void => {
        if (raceDone || this.generation !== myGen) {
          this.disposeRaceAttempt(winner);
          return;
        }
        raceDone = true;
        if (winner.mode === 'direct' && !winner.viaProxy) {
          directPlainState = 'connected';
        } else if (winner.mode === 'direct' && winner.viaProxy) {
          directProxyState = 'connected';
        } else if (winner.mode === 'relay' && !winner.viaProxy) {
          relayPlainState = 'connected';
        } else {
          relayProxyState = 'connected';
        }
        this.connectPromiseReject = null;
        this.clearRaceTimers();
        for (let i = 0; i < this.activeRaceAttempts.length; i++) {
          const att = this.activeRaceAttempts[i];
          if (att !== winner) {
            this.disposeRaceAttempt(att);
          }
        }
        this.activeRaceAttempts = [];
        if (winner.timerId >= 0) {
          clearTimeout(winner.timerId);
          winner.timerId = -1;
        }
        winner.settled = true;

        this.ws = winner.ws;
        this.e2ee = winner.e2ee;
        this.activeTransport = winner.mode;
        this.activeViaProxy = winner.viaProxy;
        this.activeProxyProtocol = winner.viaProxy ? winner.proxyProtocol : undefined;
        this.activeEndpointScope = winner.scope;
        // Temporary dial lease is revoked immediately once the WebSocket tunnel is established;
        // the live tunnel keeps LocalProxyBridge alive independently via activeTunnels.
        if (winner.lease) {
          const establishedLease = winner.lease;
          winner.lease = undefined;
          try {
            establishedLease.release();
          } catch {
            // ignore
          }
        }
        this.activeLease = null;
        this.lastErrorCode = undefined;
        this.relayOuterReady = true;
        this.authenticatedDeviceToken = winner.authenticatedDeviceToken;
        this.lastConnectedAt = Date.now();
        this.lastInboundAt = Date.now();
        this.reconnectAttempt = 0;

        if (winner.scope === 'public') {
          try {
            policy.recordTargetOutcome(winner.mode === 'relay' ? relayTargetKey : directTargetKey, winner.viaProxy);
            if (smartProxy && !winner.viaProxy && proxyErrorSeen) {
              policy.setHealthNotice('上次代理探测异常，当前网络已恢复直连，会话不受影响。');
            } else if (winner.viaProxy) {
              policy.setHealthNotice('');
            }
            ArkWebProxyManager.getInstance().syncFromPolicy().catch(() => {});
          } catch {
            // HostStore may not be initialized in isolated unit tests
          }
        }

        this.log(
          `E2EE v2 authenticated via ${winner.mode}${winner.viaProxy ? ` (${winner.proxyProtocol ?? 'proxy'})` : ''}! Session ready.`
        );
        this.setState('connected');
        this.resetLivenessTimer();
        resolve();
      };

      const finishAllFailed = (err: Error, isAuthFail: boolean, code?: ProxyErrorCode): void => {
        if (raceDone || this.generation !== myGen) {
          return;
        }
        raceDone = true;
        this.connectPromiseReject = null;
        this.cancelAllRaceAttempts();
        const finalCode: ProxyErrorCode = code ?? lastClassifiedCode ?? (
          isAuthFail ? 'credential_rejected' : (alwaysProxy ? 'proxy_unreachable' : 'direct_network_unreachable')
        );
        this.lastErrorCode = finalCode;
        if (isAuthFail) {
          this.setState('auth-failed');
          this.disconnect();
        } else {
          this.setState('disconnected');
        }
        reject(new ProxyError(finalCode, err.message));
      };

      const maybeStartRelayProxy = (allowRestartCancelled: boolean = false): void => {
        if (raceDone || this.generation !== myGen || !wantRelayProxy) {
          return;
        }
        const canLaunch =
          relayProxyState === 'idle' ||
          (allowRestartCancelled && !isFirstTimePairing && relayProxyState === 'cancelled' && relayProxyRestarts < 1);
        if (!canLaunch) {
          return;
        }
        if (isFirstTimePairing && inviteAuthConsumed) {
          // Do not double-submit a one-time inviteToken whose first submission result is unknown
          relayProxyState = 'failed';
          if (allExhausted()) {
            finishAllFailed(lastError, false, lastClassifiedCode);
          }
          return;
        }
        if (relayProxyState === 'cancelled') {
          relayProxyRestarts += 1;
          this.log('Restarting previously cancelled Relay proxy candidate after direct relay drop');
        }
        // In first-time pairing, cancel un-opened relay-plain attempt before dialing relay-proxy
        if (isFirstTimePairing && !relayAuthInFlight) {
          for (let i = 0; i < this.activeRaceAttempts.length; i++) {
            const existing = this.activeRaceAttempts[i];
            if (existing.mode === 'relay' && !existing.viaProxy && !existing.settled && !existing.relayAuthSent) {
              this.disposeRaceAttempt(existing);
              relayPlainState = 'failed';
            }
          }
        }
        startAttempt('relay', true);
      };

      const maybeStartRelayPhase = (): void => {
        if (raceDone || this.generation !== myGen || !hasRelay) {
          return;
        }
        if (wantRelayPlain && relayPlainState === 'idle') {
          startAttempt('relay', false);
        }
        if (wantRelayProxy && relayProxyState === 'idle') {
          if (alwaysProxy || preferProxyRelay || !wantRelayPlain) {
            maybeStartRelayProxy(false);
          } else if (this.relayProxyTriggerTimerId < 0) {
            this.relayProxyTriggerTimerId = setTimeout(() => {
              this.relayProxyTriggerTimerId = -1;
              maybeStartRelayProxy(false);
            }, OrcaRpcClient.testProxyFallbackTriggerMs);
          }
        }
      };

      const onAttemptFailed = (
        att: RaceAttempt,
        err: Error,
        isAuthFail: boolean,
        errCode?: ProxyErrorCode,
        isSuperseded: boolean = false
      ): void => {
        if (att.settled || raceDone || this.generation !== myGen) {
          return;
        }
        let resolvedCode = errCode;
        if (att.viaProxy && !isSuperseded && !resolvedCode) {
          const bridgeErr = LocalProxyBridge.getInstance().getLastTargetError(att.targetHost, att.targetPort);
          if (bridgeErr) {
            resolvedCode = bridgeErr.code;
          } else {
            resolvedCode = 'proxy_unreachable';
          }
        }
        if (att.viaProxy && !isSuperseded) {
          proxyErrorSeen = true;
        }
        if (att.mode === 'relay' && att.relayAuthSent) {
          relayAuthInFlight = false;
        }

        this.disposeRaceAttempt(att);
        if (!isSuperseded) {
          lastError = err;
          if (resolvedCode) {
            lastClassifiedCode = resolvedCode;
          }
        }

        if (isAuthFail) {
          this.log(`E2EE v2 / Relay credential rejected via ${att.mode}`);
          finishAllFailed(err, true, 'credential_rejected');
          return;
        }

        if (att.mode === 'direct' && !att.viaProxy) {
          directPlainState = 'failed';
          this.log(`Direct attempt failed (${err.message})`);
          if (wantDirectProxy && directProxyState === 'idle') {
            this.clearDirectProxyTriggerTimer();
            startAttempt('direct', true);
          }
          if (hasRelay && relayPlainState === 'idle' && relayProxyState === 'idle') {
            this.clearRaceHeadstartTimer();
            maybeStartRelayPhase();
          }
        } else if (att.mode === 'direct' && att.viaProxy) {
          directProxyState = 'failed';
          this.log(`Direct-via-proxy attempt failed (${err.message})`);
          if (hasRelay && relayPlainState === 'idle' && relayProxyState === 'idle') {
            this.clearRaceHeadstartTimer();
            maybeStartRelayPhase();
          }
        } else if (att.mode === 'relay' && !att.viaProxy) {
          relayPlainState = (isSuperseded && !isFirstTimePairing) ? 'cancelled' : 'failed';
          this.log(`Relay direct attempt ${isSuperseded ? 'deferred' : 'failed'} (${err.message})`);
          if (!isSuperseded && wantRelayProxy) {
            this.clearRelayProxyTriggerTimer();
            maybeStartRelayProxy(true);
          }
        } else {
          relayProxyState = (isSuperseded && !isFirstTimePairing) ? 'cancelled' : 'failed';
          this.log(`Relay-via-proxy attempt ${isSuperseded ? 'deferred' : 'failed'} (${err.message})`);
          if (!isSuperseded && !isFirstTimePairing && wantRelayPlain && relayPlainState === 'cancelled' && relayPlainRestarts < 1) {
            relayPlainRestarts += 1;
            this.log('Restarting previously cancelled Relay direct candidate after proxy relay drop');
            startAttempt('relay', false);
          }
        }

        if (allExhausted()) {
          finishAllFailed(lastError, false, lastClassifiedCode);
        }
      };

      const buildAuthJson = (att: RaceAttempt): string => {
        const transcriptHash = att.e2ee.getTranscriptHash();
        const transcriptHashB64 = att.e2ee.getTranscriptHashB64();
        let authPayload: Record<string, Object>;
        if (this.host.deviceId && this.host.deviceSecretKeyB64) {
          const proofB64 = signDeviceProof('auth', transcriptHash, this.host.deviceSecretKeyB64);
          authPayload = {
            'type': 'e2ee_auth',
            'v': 2,
            'transcriptHashB64': transcriptHashB64,
            'deviceId': this.host.deviceId,
            'deviceProofB64': proofB64,
            'clientCapabilities': CLIENT_CAPABILITIES
          };
        } else {
          att.authenticatedDeviceToken = this.host.deviceToken;
          authPayload = {
            'type': 'e2ee_auth',
            'v': 2,
            'transcriptHashB64': transcriptHashB64,
            'deviceToken': att.authenticatedDeviceToken
          };
          if (att.mode === 'direct') {
            authPayload['clientCapabilities'] = CLIENT_CAPABILITIES;
          }
        }
        return att.e2ee.sealText(JSON.stringify(authPayload));
      };

      const startAttempt = (mode: 'direct' | 'relay', viaProxy: boolean): void => {
        if (raceDone || this.generation !== myGen) {
          return;
        }
        if (mode === 'direct' && !viaProxy) {
          directPlainState = 'connecting';
        } else if (mode === 'direct' && viaProxy) {
          directProxyState = 'connecting';
        } else if (mode === 'relay' && !viaProxy) {
          relayPlainState = 'connecting';
        } else {
          relayProxyState = 'connecting';
        }

        const dialUrl = mode === 'relay' ? relayUrl : this.host.endpoint;
        const scope = mode === 'relay' ? relayScope : directScope;
        const timeoutMs =
          mode === 'direct' && !viaProxy && (hasRelay || wantDirectProxy)
            ? DIRECT_WITH_RELAY_TIMEOUT_MS
            : CONNECT_TIMEOUT_MS;
        this.log(
          `Connecting (${mode}${viaProxy ? `/${proxyCfg.protocol}` : ''}) to ${dialUrl} (attempt=${this.reconnectAttempt})`
        );

        const sock = webSocket.createWebSocket();
        const e2ee = mode === 'relay' && this.host.relay
          ? new E2EEv2ClientSession('relay', this.host.relay.relayHostId)
          : new E2EEv2ClientSession('direct');
        const att: RaceAttempt = {
          mode,
          viaProxy,
          proxyProtocol: viaProxy ? proxyCfg.protocol : undefined,
          scope,
          dialUrl,
          targetHost: '',
          targetPort: 0,
          ws: sock,
          e2ee,
          relayOuterReady: mode === 'direct',
          relayAuthSent: false,
          authenticatedDeviceToken: '',
          settled: false,
          timerId: -1
        };
        this.activeRaceAttempts.push(att);

        att.timerId = setTimeout(() => {
          onAttemptFailed(att, new Error(`${mode}${viaProxy ? '-proxy' : ''} timed out after ${timeoutMs}ms`), false);
        }, timeoutMs);

        sock.on('open', () => {
          if (att.settled || raceDone) {
            return;
          }
          // Revoke temporary allowlist lease immediately once the bridge tunnel has been established
          if (att.lease) {
            const dialLease = att.lease;
            att.lease = undefined;
            try {
              dialLease.release();
            } catch {
              // ignore
            }
          }
          if (this.state === 'connecting' || this.state === 'reconnecting') {
            this.setState('handshaking');
          }
          if (mode === 'relay' && this.host.relay && this.host.relay.resumeToken) {
            // Single-flight relay-auth gate:
            // - Only one Relay socket may authenticate in-flight at a time.
            // - For first-time pairing, one-time inviteToken is never re-submitted once sent.
            // - For already-paired devices, a cancelled sibling may restart once if the active
            //   relay attempt drops with a retryable network error before completing auth.
            if (relayAuthInFlight || (isFirstTimePairing && inviteAuthConsumed)) {
              this.log(`Relay (${viaProxy ? 'proxy' : 'direct'}) opened second; deferring to active auth attempt`);
              onAttemptFailed(att, new Error('Superseded by sibling relay attempt'), false, undefined, true);
              return;
            }
            relayAuthInFlight = true;
            att.relayAuthSent = true;
            if (viaProxy) {
              relayProxyState = 'authenticating';
            } else {
              relayPlainState = 'authenticating';
            }
            if (isFirstTimePairing) {
              inviteAuthConsumed = true;
              this.inviteAuthSubmitted = true;
            }
            // Cancel any in-flight sibling relay socket to prevent concurrent relay-auth.
            // For already-paired devices, mark it 'cancelled' (restartable if this auth drops);
            // for first-time pairing, mark it 'failed' (inviteToken is one-shot).
            for (let i = 0; i < this.activeRaceAttempts.length; i++) {
              const other = this.activeRaceAttempts[i];
              if (other !== att && other.mode === 'relay' && !other.settled) {
                this.disposeRaceAttempt(other);
                const siblingNext: CandidateState = isFirstTimePairing ? 'failed' : 'cancelled';
                if (other.viaProxy) {
                  relayProxyState = siblingNext;
                } else {
                  relayPlainState = siblingNext;
                }
              }
            }
            this.clearRelayProxyTriggerTimer();
            this.log(`Relay WebSocket open (${viaProxy ? 'proxy' : 'direct'}); sending relay-auth`);
            const relayAuth = JSON.stringify({
              'type': 'relay-auth',
              'v': 1,
              'mode': 'connect',
              'credential': this.host.relay.resumeToken
            });
            sock.send(relayAuth, (err: BusinessError) => {
              if (err) {
                onAttemptFailed(att, new Error(err.message), false);
              }
            });
            return;
          }
          if (viaProxy) {
            directProxyState = 'authenticating';
          } else {
            directPlainState = 'authenticating';
          }
          this.log(`Direct WebSocket open (${viaProxy ? 'proxy' : 'direct'}); sending e2ee_hello`);
          sock.send(att.e2ee.getHelloJson(), (err: BusinessError) => {
            if (err) {
              onAttemptFailed(att, new Error(err.message), false);
            }
          });
        });

        sock.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
          if (this.ws === sock) {
            if (err) {
              this.log(`WebSocket message error: ${err.message}`);
              return;
            }
            this.lastInboundAt = Date.now();
            this.resetLivenessTimer();
            this.handleRawMessage(value);
            return;
          }
          if (att.settled || raceDone) {
            return;
          }
          if (err) {
            onAttemptFailed(att, new Error(err.message), false);
            return;
          }
          if (!att.relayOuterReady) {
            if (typeof value !== 'string') {
              return;
            }
            try {
              const hello = JSON.parse(value) as Record<string, Object>;
              if (hello['ok'] === true) {
                att.relayOuterReady = true;
                this.log('Relay outer hello accepted; sending e2ee_hello');
                sock.send(att.e2ee.getHelloJson());
              } else {
                const code = String(hello['code'] ?? 'relay_rejected');
                const explicitAuthFail = isExplicitCredentialRejection(code);
                onAttemptFailed(
                  att,
                  new Error(`Relay refused: ${code}`),
                  explicitAuthFail,
                  explicitAuthFail ? 'credential_rejected' : 'target_unreachable_via_proxy'
                );
              }
            } catch (e) {
              onAttemptFailed(att, new Error(`Invalid relay-hello: ${(e as Error).message}`), false);
            }
            return;
          }
          if (!att.e2ee.isEstablished()) {
            if (typeof value !== 'string') {
              return;
            }
            try {
              const ready = JSON.parse(value) as E2EEReadyMessage;
              att.e2ee.processReady(ready, this.host.publicKeyB64);
              this.log(`e2ee_ready verified (${mode}); sending encrypted e2ee_auth`);
              const sealedAuth = buildAuthJson(att);
              sock.send(sealedAuth, (sendErr: BusinessError) => {
                if (sendErr) {
                  onAttemptFailed(att, new Error(sendErr.message), false);
                }
              });
            } catch (e) {
              onAttemptFailed(att, e as Error, true, 'credential_rejected');
            }
            return;
          }
          if (typeof value !== 'string') {
            return;
          }
          try {
            const plain = att.e2ee.openText(value);
            const msg = JSON.parse(plain) as Record<string, Object>;
            if (
              msg['type'] === 'e2ee_authenticated' &&
              msg['v'] === 2 &&
              msg['transcriptHashB64'] === att.e2ee.getTranscriptHashB64()
            ) {
              finishWin(att);
              return;
            }
            const errObj = msg['error'] as Record<string, Object> | undefined;
            const errMsg = errObj && typeof errObj['message'] === 'string'
              ? (errObj['message'] as string)
              : `Authentication rejected (${String(msg['type'] ?? 'unknown')})`;
            onAttemptFailed(att, new Error(errMsg), true, 'credential_rejected');
          } catch (e) {
            onAttemptFailed(att, e as Error, false);
          }
        });

        sock.on('close', (_err: BusinessError, value: webSocket.CloseResult) => {
          if (this.ws === sock) {
            this.log(`WebSocket closed: code=${value.code} reason=${value.reason}`);
            this.ws = null;
            this.e2ee = null;
            this.releaseActiveLease();
            this.clearHandshakeTimer();
            this.clearLivenessTimer();
            if (this.state !== 'auth-failed') {
              this.setState('disconnected');
            }
            this.rejectAllPending(new Error(`Socket closed (${value.code})`));
            this.endAllStreams('closed');
            if (this.state !== 'auth-failed') {
              this.scheduleReconnect();
            }
            return;
          }
          if (!att.settled && !raceDone) {
            onAttemptFailed(att, new Error(`Socket closed (${value.code}): ${value.reason}`), false);
          }
        });

        sock.on('error', (err: BusinessError) => {
          if (this.ws === sock) {
            this.log(`WebSocket error: ${err.code} ${err.message}`);
            return;
          }
          if (!att.settled && !raceDone) {
            onAttemptFailed(att, new Error(`WebSocket error: ${err.code} ${err.message}`), false);
          }
        });

        this.prepareWsDial(dialUrl, mode, scope, viaProxy, proxyCfg)
          .then((prepared: PreparedWsDial) => {
            if (att.settled || raceDone || this.generation !== myGen) {
              if (prepared.lease) {
                prepared.lease.release();
              }
              return;
            }
            att.lease = prepared.lease;
            att.targetHost = prepared.targetHost;
            att.targetPort = prepared.targetPort;
            sock.connect(dialUrl, prepared.options, (err: BusinessError) => {
              if (err && !att.settled && !raceDone) {
                onAttemptFailed(att, new Error(`Connect failed: ${err.code} ${err.message}`), false);
              }
            });
          })
          .catch((e: Error) => {
            if (!att.settled && !raceDone) {
              const pCode = e instanceof ProxyError ? e.code : (viaProxy ? 'proxy_unreachable' : undefined);
              onAttemptFailed(att, e, false, pCode);
            }
          });
      };

      // Kick off direct candidate(s)
      if (wantDirectPlain) {
        startAttempt('direct', false);
      }
      if (wantDirectProxy) {
        if (alwaysProxy || preferProxyDirect || !wantDirectPlain) {
          startAttempt('direct', true);
        } else {
          this.directProxyTriggerTimerId = setTimeout(() => {
            this.directProxyTriggerTimerId = -1;
            if (!raceDone && directProxyState === 'idle' && this.generation === myGen) {
              startAttempt('direct', true);
            }
          }, OrcaRpcClient.testProxyFallbackTriggerMs);
        }
      }

      // Kick off Relay candidate(s)
      if (hasRelay) {
        if (directScope === 'private') {
          // Give LAN/Tailscale 350ms headstart before dialing Relay
          this.raceHeadstartTimerId = setTimeout(() => {
            this.raceHeadstartTimerId = -1;
            maybeStartRelayPhase();
          }, DIRECT_RACE_HEADSTART_MS);
        } else {
          // Public endpoint + Relay: start Relay immediately alongside public endpoint
          maybeStartRelayPhase();
        }
      }
    });
  }

  private releaseActiveLease(): void {
    if (this.activeLease) {
      const lease = this.activeLease;
      this.activeLease = null;
      try {
        lease.release();
      } catch {
        // ignore
      }
    }
  }

  private disposeRaceAttempt(att: RaceAttempt): void {
    att.settled = true;
    if (att.timerId >= 0) {
      clearTimeout(att.timerId);
      att.timerId = -1;
    }
    if (att.lease) {
      const lease = att.lease;
      att.lease = undefined;
      try {
        lease.release();
      } catch {
        // ignore
      }
    }
    try {
      att.ws.close();
    } catch {
      // ignore
    }
  }

  private clearRaceHeadstartTimer(): void {
    if (this.raceHeadstartTimerId >= 0) {
      clearTimeout(this.raceHeadstartTimerId);
      this.raceHeadstartTimerId = -1;
    }
  }

  private clearRelayProxyTriggerTimer(): void {
    if (this.relayProxyTriggerTimerId >= 0) {
      clearTimeout(this.relayProxyTriggerTimerId);
      this.relayProxyTriggerTimerId = -1;
    }
  }

  private clearDirectProxyTriggerTimer(): void {
    if (this.directProxyTriggerTimerId >= 0) {
      clearTimeout(this.directProxyTriggerTimerId);
      this.directProxyTriggerTimerId = -1;
    }
  }

  private clearRaceTimers(): void {
    this.clearRaceHeadstartTimer();
    this.clearRelayProxyTriggerTimer();
    this.clearDirectProxyTriggerTimer();
  }

  private cancelAllRaceAttempts(): void {
    this.clearRaceTimers();
    for (let i = 0; i < this.activeRaceAttempts.length; i++) {
      this.disposeRaceAttempt(this.activeRaceAttempts[i]);
    }
    this.activeRaceAttempts = [];
  }

  disconnect(): void {
    this.manuallyDisconnected = true;
    this.autoReconnect = false;
    this.clearReconnectTimer();
    this.closeSocketOnly();
    this.rejectAllPending(new Error('Disconnected'));
    this.endAllStreams('closed');
    if (this.state !== 'disconnected') {
      this.setState('disconnected');
    }
  }

  private closeSocketOnly(): void {
    this.cancelAllRaceAttempts();
    this.releaseActiveLease();
    this.failConnect(new Error('Disconnected'));
    this.clearLivenessTimer();
    this.authenticatedDeviceToken = '';
    this.sendQueue = [];
    this.isSending = false;
    if (this.ws) {
      const old = this.ws;
      this.ws = null;
      try {
        old.close();
      } catch {
        // ignore
      }
    }
    this.e2ee = null;
  }

  private scheduleReconnect(): void {
    if (!this.autoReconnect || this.manuallyDisconnected || this.appBackgrounded || this.reconnectTimerId >= 0) {
      return;
    }
    const idx = Math.min(this.reconnectAttempt, RECONNECT_DELAYS_MS.length - 1);
    const delay = RECONNECT_DELAYS_MS[idx];
    this.reconnectAttempt += 1;
    this.setState('reconnecting');
    this.log(`Scheduling reconnect #${this.reconnectAttempt} in ${delay}ms`);
    this.reconnectTimerId = setTimeout(() => {
      this.reconnectTimerId = -1;
      if (!this.autoReconnect || this.manuallyDisconnected) {
        return;
      }
      this.connect().catch(() => {
        this.scheduleReconnect();
      });
    }, delay);
  }

  private clearReconnectTimer(): void {
    if (this.reconnectTimerId >= 0) {
      clearTimeout(this.reconnectTimerId);
      this.reconnectTimerId = -1;
    }
  }

  private resetLivenessTimer(): void {
    this.clearLivenessTimer();
    if (this.state !== 'connected' || this.appBackgrounded) {
      return;
    }
    this.livenessTimerId = setTimeout(() => {
      this.livenessTimerId = -1;
      if (this.state !== 'connected') {
        return;
      }
      this.sendRequest('status.get', { 'probe': true } as Record<string, Object>, 6000)
        .then(() => {
          this.resetLivenessTimer();
        })
        .catch(() => {
          this.log('Idle liveness probe timed out; reconnecting');
          this.closeSocketOnly();
          this.setState('disconnected');
          this.scheduleReconnect();
        });
    }, LIVENESS_IDLE_MS);
  }

  private clearLivenessTimer(): void {
    if (this.livenessTimerId >= 0) {
      clearTimeout(this.livenessTimerId);
      this.livenessTimerId = -1;
    }
  }

  private clearHandshakeTimer(): void {
    if (this.handshakeTimerId >= 0) {
      clearTimeout(this.handshakeTimerId);
      this.handshakeTimerId = -1;
    }
  }

  private resolveConnect(): void {
    this.clearHandshakeTimer();
    if (this.connectPromiseResolve) {
      const fn = this.connectPromiseResolve;
      this.connectPromiseResolve = null;
      this.connectPromiseReject = null;
      fn();
    }
  }

  private failConnect(err: Error): void {
    this.clearHandshakeTimer();
    if (this.connectPromiseReject) {
      const fn = this.connectPromiseReject;
      this.connectPromiseResolve = null;
      this.connectPromiseReject = null;
      fn(err);
    }
  }

  private handleRawMessage(value: string | ArrayBuffer): void {
    if (!this.e2ee) {
      return;
    }

    // Phase 0 (Cloud Relay only): Waiting for outer relay-hello before E2EE
    if (!this.relayOuterReady) {
      if (typeof value !== 'string') {
        return;
      }
      try {
        const hello = JSON.parse(value) as Record<string, Object>;
        if (hello['ok'] === true) {
          this.relayOuterReady = true;
          this.log('Relay outer hello accepted; sending e2ee_hello');
          if (this.ws && this.e2ee) {
            this.ws.send(this.e2ee.getHelloJson());
          }
        } else {
          const code = String(hello['code'] ?? 'relay_rejected');
          this.log(`Relay outer hello refused: ${code}`);
          this.failConnect(new Error(`Relay refused: ${code}`));
          this.closeSocketOnly();
        }
      } catch (e) {
        this.log(`Invalid relay-hello frame: ${(e as Error).message}`);
      }
      return;
    }

    // Phase 1: Waiting for plaintext e2ee_ready
    if (!this.e2ee.isEstablished()) {
      if (typeof value !== 'string') {
        this.log('Expected plaintext JSON e2ee_ready text frame');
        return;
      }
      try {
        const ready = JSON.parse(value) as E2EEReadyMessage;
        this.e2ee.processReady(ready, this.host.publicKeyB64);
        this.log('e2ee_ready verified; sending encrypted e2ee_auth');
        this.sendEncryptedAuth();
      } catch (e) {
        const err = e as Error;
        this.log(`e2ee_ready verification failed: ${err.message}`);
        if (err.stack) {
          this.log(`stack: ${err.stack.split('\n').slice(0, 4).join(' | ')}`);
        }
        this.setState('auth-failed');
        this.failConnect(err);
        this.disconnect();
      }
      return;
    }

    // Phase 2+: Encrypted frames
    try {
      if (typeof value === 'string') {
        const text = this.e2ee.openText(value);
        this.consecutiveDecryptFailures = 0;
        this.handleDecryptedText(text);
      } else {
        const rawBytes = new Uint8Array(value);
        const decrypted = this.e2ee.openBinary(rawBytes);
        this.consecutiveDecryptFailures = 0;
        this.handleDecryptedBinary(decrypted);
      }
    } catch (e) {
      this.consecutiveDecryptFailures += 1;
      this.log(`Decrypt failed (${this.consecutiveDecryptFailures}): ${(e as Error).message}`);
      if (this.consecutiveDecryptFailures >= MAX_CONSECUTIVE_DECRYPT_FAILURES) {
        this.disconnect();
      }
    }
  }

  private sendEncryptedAuth(): void {
    if (!this.e2ee || !this.ws) {
      return;
    }
    const transcriptHash = this.e2ee.getTranscriptHash();
    const transcriptHashB64 = this.e2ee.getTranscriptHashB64();
    let authPayload: Record<string, Object>;

    if (this.host.deviceId && this.host.deviceSecretKeyB64) {
      this.authenticatedDeviceToken = '';
      const proofB64 = signDeviceProof('auth', transcriptHash, this.host.deviceSecretKeyB64);
      authPayload = {
        'type': 'e2ee_auth',
        'v': 2,
        'transcriptHashB64': transcriptHashB64,
        'deviceId': this.host.deviceId,
        'deviceProofB64': proofB64,
        'clientCapabilities': CLIENT_CAPABILITIES
      };
    } else {
      this.authenticatedDeviceToken = this.host.deviceToken;
      authPayload = {
        'type': 'e2ee_auth',
        'v': 2,
        'transcriptHashB64': transcriptHashB64,
        'deviceToken': this.authenticatedDeviceToken
      };
      if (this.activeTransport === 'direct') {
        authPayload['clientCapabilities'] = CLIENT_CAPABILITIES;
      }
    }

    const sealed = this.e2ee.sealText(JSON.stringify(authPayload));
    const currentSock = this.ws;
    this.isSending = true;
    currentSock.send(sealed, (err: BusinessError) => {
      if (this.ws !== currentSock) {
        return;
      }
      this.isSending = false;
      if (err) {
        this.log(`Failed to send e2ee_auth: ${err.message}`);
      } else {
        this.drainSendQueue();
      }
    });
  }

  private handleDecryptedText(text: string): void {
    let msg: Record<string, Object>;
    try {
      msg = JSON.parse(text) as Record<string, Object>;
    } catch {
      this.log('Invalid JSON in decrypted text frame');
      return;
    }

    // Waiting for e2ee_authenticated
    if (this.state === 'handshaking') {
      if (
        msg['type'] === 'e2ee_authenticated' &&
        msg['v'] === 2 &&
        msg['transcriptHashB64'] === this.e2ee?.getTranscriptHashB64()
      ) {
        this.log('E2EE v2 authenticated! Session ready.');
        this.lastConnectedAt = Date.now();
        this.reconnectAttempt = 0;
        this.setState('connected');
        this.resetLivenessTimer();
        this.resolveConnect();
        return;
      }
      const errObj = msg['error'] as Record<string, Object> | undefined;
      const errMsg = errObj && typeof errObj['message'] === 'string'
        ? (errObj['message'] as string)
        : `Authentication rejected (${String(msg['type'] ?? 'unknown')})`;
      this.log(`Auth failed: ${errMsg}`);
      this.setState('auth-failed');
      this.failConnect(new Error(errMsg));
      this.disconnect();
      return;
    }

    // Standard RPC response or streaming event
    const id = msg['id'] as string | undefined;
    if (typeof id !== 'string') {
      return;
    }

    const resp: RpcResponse = {
      id,
      ok: Boolean(msg['ok']),
      result: msg['result'] as Object | undefined,
      error: msg['error'] as RpcErrorPayload | undefined,
      streaming: msg['streaming'] === true,
      _meta: msg['_meta'] as Object | undefined
    };

    // Streaming message?
    const stream = this.activeStreams.get(id);
    if (stream) {
      if (!resp.ok) {
        this.activeStreams.delete(id);
        stream.handlers.onError(resp.error ?? { code: 'stream_error', message: 'Stream failed' });
        return;
      }
      if (resp.result && typeof resp.result === 'object') {
        const r = resp.result as Record<string, Object>;
        if (typeof r['subscriptionId'] === 'string' && (r['subscriptionId'] as string).length > 0) {
          stream.subscriptionId = r['subscriptionId'] as string;
        }
        if (typeof r['streamId'] === 'number') {
          stream.streamId = r['streamId'] as number;
        }
        if (stream.method === 'terminal.subscribe') {
          hilog.info(
            0xFF00,
            'OrcaTerm',
            'term sub event type=%{public}s streamId=%{public}s keys=%{public}s',
            String(r['type'] ?? ''),
            String(r['streamId'] ?? ''),
            Object.keys(r).join(',')
          );
        }
        if (r['type'] === 'end') {
          this.activeStreams.delete(id);
          stream.handlers.onEnd('unsubscribed');
          return;
        }
        stream.handlers.onEvent(resp.result);
      }
      return;
    }

    // Unary RPC reply
    const pending = this.pendingRequests.get(id);
    if (pending) {
      this.pendingRequests.delete(id);
      clearTimeout(pending.timerId);
      pending.resolve(resp);
    }
  }

  private handleDecryptedBinary(bytes: Uint8Array): void {
    try {
      const unpacked = tryUnpackCompressedFrame(bytes);
      if (unpacked) {
        if (unpacked.kind === 'text') {
          this.handleDecryptedText(utf8Decode(unpacked.bytes));
        } else {
          this.dispatchBinaryStreamFrame(unpacked.bytes);
        }
        return;
      }
    } catch (e) {
      this.log(`Compressed frame inflate error: ${(e as Error).message}`);
      return;
    }
    this.dispatchBinaryStreamFrame(bytes);
  }

  private findStreamByStreamId(streamId: number): ActiveStreamEntry | null {
    let found: ActiveStreamEntry | null = null;
    this.activeStreams.forEach((s: ActiveStreamEntry) => {
      if (s.streamId === streamId) {
        found = s;
      }
    });
    return found;
  }

  private dispatchBinaryStreamFrame(bytes: Uint8Array): void {
    // 1. Decode Orca Terminal Stream binary frame (0x74 v1, 16-byte header)
    if (bytes.byteLength >= 16 && bytes[0] === 0x74 && bytes[1] === 1) {
      const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
      const opcode = view.getUint8(2);
      const streamId = view.getUint32(4, true);
      const payload = bytes.subarray(16);
      let stream = this.findStreamByStreamId(streamId);
      if (!stream) {
        let singleTermStream: ActiveStreamEntry | null = null;
        let termCount = 0;
        this.activeStreams.forEach((s: ActiveStreamEntry) => {
          if (s.method === 'terminal.subscribe') {
            termCount += 1;
            singleTermStream = s;
          }
        });
        if (termCount === 1 && singleTermStream !== null) {
          (singleTermStream as ActiveStreamEntry).streamId = streamId;
          stream = singleTermStream;
          hilog.info(
            0xFF00,
            'OrcaTerm',
            'binary fallback bound streamId=%{public}d opcode=%{public}d len=%{public}d',
            streamId,
            opcode,
            payload.byteLength
          );
        } else {
          hilog.warn(
            0xFF00,
            'OrcaTerm',
            'binary unmatched streamId=%{public}d opcode=%{public}d len=%{public}d activeTerms=%{public}d',
            streamId,
            opcode,
            payload.byteLength,
            termCount
          );
          return;
        }
      } else {
        hilog.info(
          0xFF00,
          'OrcaTerm',
          'binary frame streamId=%{public}d opcode=%{public}d len=%{public}d',
          streamId,
          opcode,
          payload.byteLength
        );
      }
      if (opcode === 1) {
        // Output
        stream.handlers.onEvent({
          'type': 'data',
          'streamId': streamId,
          'chunk': utf8Decode(payload)
        } as Record<string, Object>);
        return;
      }
      if (opcode === 15) {
        // OutputSpan
        try {
          const span = JSON.parse(utf8Decode(payload)) as Record<string, Object>;
          if (typeof span['data'] === 'string') {
            stream.handlers.onEvent({
              'type': 'data',
              'streamId': streamId,
              'chunk': span['data']
            } as Record<string, Object>);
          }
        } catch {
          // ignore malformed span
        }
        return;
      }
      if (opcode === 2) {
        // SnapshotStart
        try {
          const meta = JSON.parse(utf8Decode(payload)) as Record<string, Object>;
          this.terminalSnapshots.set(streamId, { streamId, meta, chunks: [] });
        } catch {
          // ignore
        }
        return;
      }
      if (opcode === 3) {
        // SnapshotChunk
        const snap = this.terminalSnapshots.get(streamId);
        if (snap) {
          snap.chunks.push(utf8Decode(payload));
        }
        return;
      }
      if (opcode === 4) {
        // SnapshotEnd
        const snap = this.terminalSnapshots.get(streamId);
        if (snap) {
          this.terminalSnapshots.delete(streamId);
          const out: Record<string, Object> = {};
          const keys = Object.keys(snap.meta);
          for (let i = 0; i < keys.length; i++) {
            out[keys[i]] = snap.meta[keys[i]];
          }
          out['type'] = snap.meta['kind'] === 'resized' ? 'resized' : 'scrollback';
          out['streamId'] = streamId;
          out['serialized'] = snap.chunks.join('');
          stream.handlers.onEvent(out);
        }
        return;
      }
      if (opcode === 5) {
        // Resized
        try {
          const meta = JSON.parse(utf8Decode(payload)) as Record<string, Object>;
          meta['type'] = 'resized';
          meta['streamId'] = streamId;
          stream.handlers.onEvent(meta);
        } catch {
          // ignore
        }
        return;
      }
      if (opcode === 12) {
        // Metadata
        try {
          const meta = JSON.parse(utf8Decode(payload)) as Record<string, Object>;
          meta['type'] = 'metadata';
          meta['streamId'] = streamId;
          stream.handlers.onEvent(meta);
        } catch {
          // ignore
        }
        return;
      }
      if (opcode === 6) {
        // Error
        stream.handlers.onEvent({
          'type': 'error',
          'streamId': streamId,
          'message': utf8Decode(payload)
        } as Record<string, Object>);
        return;
      }
      return;
    }

    // 2. Other binary frames (e.g. browser screencast)
    this.activeStreams.forEach((stream: ActiveStreamEntry) => {
      if (stream.handlers.onBinary) {
        stream.handlers.onBinary(bytes);
      }
    });
  }

  private nextRequestId(): string {
    this.reqSeq += 1;
    return `hm_${Date.now().toString(36)}_${this.reqSeq}`;
  }

  private sendEncryptedJson(payload: Record<string, Object>): void {
    if (!this.ws || !this.e2ee || this.state !== 'connected') {
      throw new Error('Not connected');
    }
    this.sendQueue.push(JSON.stringify(payload));
    this.drainSendQueue();
  }

  private drainSendQueue(): void {
    if (this.isSending || this.sendQueue.length === 0) {
      return;
    }
    if (!this.ws || !this.e2ee || !this.e2ee.isEstablished()) {
      return;
    }
    const nextPlaintext = this.sendQueue.shift();
    if (nextPlaintext === undefined) {
      return;
    }
    const currentSock = this.ws;
    this.isSending = true;
    let sealed: string;
    try {
      sealed = this.e2ee.sealText(nextPlaintext);
    } catch (e) {
      this.isSending = false;
      this.log(`sealText failed: ${(e as Error).message}`);
      this.drainSendQueue();
      return;
    }
    currentSock.send(sealed, (err: BusinessError) => {
      if (this.ws !== currentSock) {
        return;
      }
      this.isSending = false;
      if (err) {
        this.log(`ws.send failed: ${err.code} ${err.message}`);
      }
      this.drainSendQueue();
    });
  }

  sendRequest(
    method: string,
    params?: Object | null,
    timeoutMs: number = DEFAULT_RPC_TIMEOUT_MS,
    envelope?: Record<string, Object>
  ): Promise<RpcResponse> {
    if (this.state !== 'connected') {
      return Promise.reject(new Error(`Cannot send RPC '${method}': state is ${this.state}`));
    }
    const id = this.nextRequestId();
    const body: Record<string, Object> = {};
    if (envelope) {
      const keys = Object.keys(envelope);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        if (k !== 'id' && k !== 'deviceToken' && k !== 'method' && k !== 'params') {
          body[k] = envelope[k];
        }
      }
    }
    body['id'] = id;
    if (this.authenticatedDeviceToken.length > 0) {
      body['deviceToken'] = this.authenticatedDeviceToken;
    }
    body['method'] = method;
    if (params !== undefined && params !== null) {
      body['params'] = params;
    }

    return new Promise<RpcResponse>((resolve, reject) => {
      const timerId = setTimeout(() => {
        this.pendingRequests.delete(id);
        reject(new Error(`RPC '${method}' timed out after ${timeoutMs}ms`));
      }, timeoutMs);

      this.pendingRequests.set(id, { resolve, reject, timerId });
      try {
        this.sendEncryptedJson(body);
      } catch (e) {
        this.pendingRequests.delete(id);
        clearTimeout(timerId);
        reject(e as Error);
      }
    });
  }

  subscribe(
    id: string,
    method: string,
    params: Object | undefined,
    handlers: StreamHandlers,
    envelope?: Record<string, Object>
  ): void {
    if (this.state !== 'connected') {
      handlers.onError({ code: 'disconnected', message: 'Not connected' });
      return;
    }
    this.activeStreams.set(id, { id, method, handlers });
    const body: Record<string, Object> = {};
    if (envelope) {
      const keys = Object.keys(envelope);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        if (k !== 'id' && k !== 'deviceToken' && k !== 'method' && k !== 'params') {
          body[k] = envelope[k];
        }
      }
    }
    body['id'] = id;
    if (this.authenticatedDeviceToken.length > 0) {
      body['deviceToken'] = this.authenticatedDeviceToken;
    }
    body['method'] = method;
    if (params !== undefined) {
      body['params'] = params;
    }
    try {
      this.sendEncryptedJson(body);
    } catch (e) {
      this.activeStreams.delete(id);
      handlers.onError({ code: 'send_failed', message: (e as Error).message });
    }
  }

  unsubscribe(id: string): void {
    const stream = this.activeStreams.get(id);
    if (!stream) {
      return;
    }
    this.activeStreams.delete(id);
    if (stream.subscriptionId && this.state === 'connected') {
      this.sendRequest(`${stream.method}.unsubscribe`, {
        'subscriptionId': stream.subscriptionId
      } as Record<string, Object>).catch(() => {
        // best-effort unsubscribe
      });
    }
  }

  async finalizePairingCredential(statusResult: Record<string, Object>): Promise<PairedHostRecord> {
    const capabilities = Array.isArray(statusResult['capabilities'])
      ? (statusResult['capabilities'] as string[])
      : [];
    const transcriptHash = this.getTranscriptHash();

    // 1. Preferred: Ed25519 Device Key Registration
    if (capabilities.includes('pairing.device-key.v1') && transcriptHash) {
      try {
        const kp = generateEd25519DeviceKeyPair();
        const proofB64 = signDeviceProof('register', transcriptHash, kp.secretKeyB64);
        const regResp = await this.sendRequest('pairing.registerDeviceKey', {
          'devicePublicKeyB64': kp.publicKeyB64,
          'deviceProofB64': proofB64,
          'deviceLabel': 'HarmonyOS'
        } as Record<string, Object>);
        if (regResp.ok && regResp.result) {
          const res = regResp.result as Record<string, Object>;
          if (typeof res['deviceId'] === 'string') {
            const updated: PairedHostRecord = {
              id: this.host.id,
              name: this.host.name,
              endpoint: this.host.endpoint,
              publicKeyB64: this.host.publicKeyB64,
              deviceToken: `migrated:${res['deviceId'] as string}`,
              deviceId: res['deviceId'] as string,
              devicePublicKeyB64: kp.publicKeyB64,
              deviceSecretKeyB64: kp.secretKeyB64,
              lastKnownMachineName: this.host.lastKnownMachineName,
              lastKnownHostPlatform: this.host.lastKnownHostPlatform,
              lastConnected: Date.now(),
              relay: this.host.relay
            };
            this.host = updated;
            this.log(`Registered Ed25519 device key: deviceId=${updated.deviceId}`);
            await this.tryProvisionRelayResume();
            return this.host;
          }
        }
      } catch (e) {
        this.log(`Device key registration failed, falling back: ${(e as Error).message}`);
      }
    }

    // 2. Fallback: Ticket Exchange
    if (capabilities.includes('pairing.ticket-exchange.v1')) {
      try {
        const newToken = toHex(randomBytes(24));
        const exResp = await this.sendRequest('pairing.exchangeTicket', {
          'deviceToken': newToken
        } as Record<string, Object>);
        if (exResp.ok && exResp.result) {
          const res = exResp.result as Record<string, Object>;
          const updated: PairedHostRecord = {
            id: this.host.id,
            name: this.host.name,
            endpoint: this.host.endpoint,
            publicKeyB64: this.host.publicKeyB64,
            deviceToken: newToken,
            deviceId: typeof res['deviceId'] === 'string' ? (res['deviceId'] as string) : this.host.deviceId,
            lastKnownMachineName: this.host.lastKnownMachineName,
            lastKnownHostPlatform: this.host.lastKnownHostPlatform,
            lastConnected: Date.now()
          };
          this.host = updated;
          this.log('Exchanged pairing ticket successfully');
          return updated;
        }
      } catch (e) {
        this.log(`Ticket exchange failed, keeping original token: ${(e as Error).message}`);
      }
    }

    await this.tryProvisionRelayResume();
    return this.host;
  }

  async ensureRelayProvisioned(): Promise<PairedHostRelayRecord | null> {
    if (this.host.relay && this.host.relay.resumeToken && !this.host.relay.resumeExpiresAt) {
      return this.host.relay;
    }
    await this.tryProvisionRelayResume();
    return this.host.relay ?? null;
  }

  private async tryProvisionRelayResume(): Promise<void> {
    try {
      const tokenBytes = randomBytes(32);
      const tokenB64Url = toBase64(tokenBytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
      // Upstream hashRelayCredential: base64url(sha256(utf8(tokenString)))
      const hashB64Url = toBase64(sha256(utf8Encode(tokenB64Url)))
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/, '');
      const reqId = `hm_rel_${Date.now().toString(36)}`;
      const provResp = await this.sendRequest('pairing.provisionRelay', {
        'reqId': reqId,
        'newResumeTokenHash': hashB64Url
      } as Record<string, Object>, 10000);
      if (!provResp.ok) {
        this.log(`pairing.provisionRelay refused: ${provResp.error?.code ?? 'unknown'} ${provResp.error?.message ?? ''}`);
        return;
      }
      const epResp = await this.sendRequest('pairing.getEndpoints', {
        'installReqId': reqId
      } as Record<string, Object>, 10000);
      if (epResp.ok && epResp.result) {
        const res = epResp.result as Record<string, Object>;
        const relayObj = res['relay'] as Record<string, Object> | undefined;
        if (
          relayObj &&
          typeof relayObj['directorUrl'] === 'string' &&
          typeof relayObj['cellUrl'] === 'string' &&
          typeof relayObj['relayHostId'] === 'string'
        ) {
          this.host.relay = {
            directorUrl: relayObj['directorUrl'] as string,
            cellUrl: relayObj['cellUrl'] as string,
            relayHostId: relayObj['relayHostId'] as string,
            assignmentEpoch: typeof relayObj['assignmentEpoch'] === 'number'
              ? (relayObj['assignmentEpoch'] as number)
              : 0,
            resumeToken: tokenB64Url
          };
          this.log(`Provisioned Cloud Relay resume token for host ${this.host.relay.relayHostId}`);
        }
      }
    } catch (e) {
      this.log(`Relay provisioning skipped: ${(e as Error).message}`);
    }
  }

  private rejectAllPending(err: Error): void {
    this.pendingRequests.forEach((entry: PendingRequestEntry) => {
      clearTimeout(entry.timerId);
      entry.reject(err);
    });
    this.pendingRequests.clear();
  }

  private endAllStreams(reason: string): void {
    this.activeStreams.forEach((stream: ActiveStreamEntry) => {
      stream.handlers.onEnd(reason);
    });
    this.activeStreams.clear();
  }
}
