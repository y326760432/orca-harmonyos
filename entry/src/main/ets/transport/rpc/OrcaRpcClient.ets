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
const DEFAULT_RPC_TIMEOUT_MS = 30000;
const MAX_CONSECUTIVE_DECRYPT_FAILURES = 5;
const LIVENESS_IDLE_MS = 20000;
const RECONNECT_DELAYS_MS: number[] = [1000, 2000, 4000, 8000, 15000];

interface RaceAttempt {
  mode: 'direct' | 'relay';
  ws: webSocket.WebSocket;
  e2ee: E2EEv2ClientSession;
  relayOuterReady: boolean;
  authenticatedDeviceToken: string;
  settled: boolean;
  timerId: number;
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

export class OrcaRpcClient {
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
  private relayOuterReady: boolean = false;
  private activeRaceAttempts: RaceAttempt[] = [];
  private raceHeadstartTimerId: number = -1;

  private reqSeq: number = 0;
  private pendingRequests: Map<string, PendingRequestEntry> = new Map();
  private activeStreams: Map<string, ActiveStreamEntry> = new Map();
  private terminalSnapshots: Map<number, TerminalSnapshotBuffer> = new Map();
  private sendQueue: string[] = [];
  private isSending: boolean = false;
  private listeners: Set<ConnectionListener> = new Set();

  private connectPromiseResolve: (() => void) | null = null;
  private connectPromiseReject: ((err: Error) => void) | null = null;

  constructor(host: PairedHostRecord) {
    this.host = host;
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

  getSnapshot(): RpcConnectionSnapshot {
    let activePath: 'lan' | 'tailscale' | 'relay' = 'lan';
    if (this.activeTransport === 'relay') {
      activePath = 'relay';
    } else if (this.host.endpoint.includes('100.')) {
      activePath = 'tailscale';
    }
    return {
      state: this.state,
      reconnectAttempt: this.reconnectAttempt,
      lastConnectedAt: this.lastConnectedAt,
      lastInboundAt: this.lastInboundAt,
      generation: this.generation,
      activePath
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

  async connect(): Promise<void> {
    this.manuallyDisconnected = false;
    if (this.state === 'connected') {
      return;
    }
    if (this.host.relay && this.host.relay.resumeToken) {
      await this.connectParallelRace();
      return;
    }
    await this.connectInternal('direct');
  }

  /**
   * Happy Eyeballs parallel race: dials direct endpoint first; if direct does not finish within
   * DIRECT_RACE_HEADSTART_MS (350ms) or fails early, dials Cloud Relay in parallel.
   * Whichever transport completes E2EE v2 authentication first wins and immediately cancels the other.
   */
  private connectParallelRace(): Promise<void> {
    this.closeSocketOnly();
    this.clearReconnectTimer();
    this.generation += 1;
    this.consecutiveDecryptFailures = 0;
    this.setState(this.reconnectAttempt > 0 ? 'reconnecting' : 'connecting');

    const myGen = this.generation;
    return new Promise<void>((resolve, reject) => {
      this.connectPromiseReject = reject;
      let raceDone = false;
      let directStarted = false;
      let relayStarted = false;
      let directFailed = false;
      let relayFailed = false;
      let lastError: Error = new Error('Connection failed');

      const finishWin = (winner: RaceAttempt): void => {
        if (raceDone || this.generation !== myGen) {
          this.disposeRaceAttempt(winner);
          return;
        }
        raceDone = true;
        this.connectPromiseReject = null;
        this.clearRaceHeadstartTimer();
        // Close all losing attempts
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

        // Promote winning socket + established E2EE session
        this.ws = winner.ws;
        this.e2ee = winner.e2ee;
        this.activeTransport = winner.mode;
        this.relayOuterReady = true;
        this.authenticatedDeviceToken = winner.authenticatedDeviceToken;
        this.lastConnectedAt = Date.now();
        this.lastInboundAt = Date.now();
        this.reconnectAttempt = 0;
        this.log(`E2EE v2 authenticated via ${winner.mode}! Session ready.`);
        this.setState('connected');
        this.resetLivenessTimer();
        resolve();
      };

      const finishAllFailed = (err: Error, isAuthFail: boolean): void => {
        if (raceDone || this.generation !== myGen) {
          return;
        }
        raceDone = true;
        this.connectPromiseReject = null;
        this.cancelAllRaceAttempts();
        if (isAuthFail) {
          this.setState('auth-failed');
          this.disconnect();
        } else {
          this.setState('disconnected');
        }
        reject(err);
      };

      const onAttemptFailed = (att: RaceAttempt, err: Error, isAuthFail: boolean): void => {
        if (att.settled || raceDone || this.generation !== myGen) {
          return;
        }
        this.disposeRaceAttempt(att);
        lastError = err;
        if (isAuthFail) {
          this.log(`E2EE v2 authentication failed via ${att.mode}`);
          finishAllFailed(err, true);
          return;
        }
        if (att.mode === 'direct') {
          directFailed = true;
          this.log(`Direct race attempt failed (${err.message}); ensuring Relay is active`);
          if (!relayStarted) {
            this.clearRaceHeadstartTimer();
            startAttempt('relay');
          } else if (relayFailed) {
            finishAllFailed(lastError, false);
          }
        } else {
          relayFailed = true;
          this.log(`Relay race attempt failed (${err.message})`);
          if (directFailed || !directStarted) {
            finishAllFailed(lastError, false);
          }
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
          // Relay accepts capability negotiation for device keys, but not mobile pairing tickets.
          if (att.mode === 'direct') {
            authPayload['clientCapabilities'] = CLIENT_CAPABILITIES;
          }
        }
        return att.e2ee.sealText(JSON.stringify(authPayload));
      };

      const startAttempt = (mode: 'direct' | 'relay'): void => {
        if (raceDone || this.generation !== myGen) {
          return;
        }
        if (mode === 'direct') {
          directStarted = true;
        } else {
          relayStarted = true;
        }
        const dialUrl = mode === 'relay' && this.host.relay
          ? this.buildRelayWsUrl(this.host.relay)
          : this.host.endpoint;
        const timeoutMs = mode === 'direct' ? DIRECT_WITH_RELAY_TIMEOUT_MS : CONNECT_TIMEOUT_MS;
        this.log(`Connecting (${mode}-race) to ${dialUrl} (attempt=${this.reconnectAttempt})`);

        const sock = webSocket.createWebSocket();
        const e2ee = mode === 'relay' && this.host.relay
          ? new E2EEv2ClientSession('relay', this.host.relay.relayHostId)
          : new E2EEv2ClientSession('direct');
        const att: RaceAttempt = {
          mode,
          ws: sock,
          e2ee,
          relayOuterReady: mode === 'direct',
          authenticatedDeviceToken: '',
          settled: false,
          timerId: -1
        };
        this.activeRaceAttempts.push(att);

        att.timerId = setTimeout(() => {
          onAttemptFailed(att, new Error(`${mode} timed out after ${timeoutMs}ms`), false);
        }, timeoutMs);

        sock.on('open', () => {
          if (att.settled || raceDone) {
            return;
          }
          if (this.state === 'connecting' || this.state === 'reconnecting') {
            this.setState('handshaking');
          }
          if (mode === 'relay' && this.host.relay && this.host.relay.resumeToken) {
            this.log('Relay WebSocket open; sending relay-auth');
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
          this.log('Direct WebSocket open; sending e2ee_hello');
          sock.send(att.e2ee.getHelloJson(), (err: BusinessError) => {
            if (err) {
              onAttemptFailed(att, new Error(err.message), false);
            }
          });
        });

        sock.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
          // Once promoted to active session, route straight into standard session handler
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
          // Phase 0 (Relay outer hello)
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
                onAttemptFailed(att, new Error(`Relay refused: ${code}`), false);
              }
            } catch (e) {
              onAttemptFailed(att, new Error(`Invalid relay-hello: ${(e as Error).message}`), false);
            }
            return;
          }
          // Phase 1 (e2ee_ready)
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
              onAttemptFailed(att, e as Error, true);
            }
            return;
          }
          // Phase 2 (e2ee_authenticated)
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
            onAttemptFailed(att, new Error(errMsg), true);
          } catch (e) {
            onAttemptFailed(att, e as Error, false);
          }
        });

        sock.on('close', (_err: BusinessError, value: webSocket.CloseResult) => {
          if (this.ws === sock) {
            this.log(`WebSocket closed: code=${value.code} reason=${value.reason}`);
            this.ws = null;
            this.e2ee = null;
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
            onAttemptFailed(att, new Error(`WebSocket error: ${err.message}`), false);
          }
        });

        sock.connect(dialUrl, (err: BusinessError) => {
          if (err && !att.settled && !raceDone) {
            onAttemptFailed(att, new Error(`Connect failed: ${err.message}`), false);
          }
        });
      };

      // Kick off direct immediately; start Cloud Relay after 350ms headstart if direct hasn't won
      startAttempt('direct');
      this.raceHeadstartTimerId = setTimeout(() => {
        this.raceHeadstartTimerId = -1;
        if (!raceDone && !relayStarted && this.generation === myGen) {
          startAttempt('relay');
        }
      }, DIRECT_RACE_HEADSTART_MS);
    });
  }

  private disposeRaceAttempt(att: RaceAttempt): void {
    att.settled = true;
    if (att.timerId >= 0) {
      clearTimeout(att.timerId);
      att.timerId = -1;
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

  private cancelAllRaceAttempts(): void {
    this.clearRaceHeadstartTimer();
    for (let i = 0; i < this.activeRaceAttempts.length; i++) {
      this.disposeRaceAttempt(this.activeRaceAttempts[i]);
    }
    this.activeRaceAttempts = [];
  }

  private async connectInternal(mode: 'direct' | 'relay' = 'direct'): Promise<void> {
    if (this.state === 'connected') {
      return;
    }
    this.closeSocketOnly();
    this.clearReconnectTimer();
    this.activeTransport = mode;
    this.relayOuterReady = mode === 'direct';
    this.generation += 1;
    this.consecutiveDecryptFailures = 0;
    this.setState(this.reconnectAttempt > 0 ? 'reconnecting' : 'connecting');

    const dialUrl = mode === 'relay' && this.host.relay
      ? this.buildRelayWsUrl(this.host.relay)
      : this.host.endpoint;
    this.log(`Connecting (${mode}) to ${dialUrl} (attempt=${this.reconnectAttempt})`);

    return new Promise<void>((resolve, reject) => {
      this.connectPromiseResolve = resolve;
      this.connectPromiseReject = reject;

      const timeoutMs =
        mode === 'direct' && this.host.relay && this.host.relay.resumeToken
          ? DIRECT_WITH_RELAY_TIMEOUT_MS
          : CONNECT_TIMEOUT_MS;
      this.handshakeTimerId = setTimeout(() => {
        this.log(`Connect/handshake (${mode}) timed out after ${timeoutMs}ms`);
        const err = new Error('Connection timed out');
        this.failConnect(err);
        this.closeSocketOnly();
        this.setState('disconnected');
        if (mode === 'relay') {
          this.scheduleReconnect();
        }
      }, timeoutMs);

      const sock = webSocket.createWebSocket();
      this.ws = sock;
      this.e2ee = mode === 'relay' && this.host.relay
        ? new E2EEv2ClientSession('relay', this.host.relay.relayHostId)
        : new E2EEv2ClientSession('direct');

      sock.on('open', () => {
        if (this.ws !== sock) {
          return;
        }
        this.setState('handshaking');
        if (mode === 'relay' && this.host.relay && this.host.relay.resumeToken) {
          this.log('Relay WebSocket open; sending relay-auth');
          const relayAuth = JSON.stringify({
            'type': 'relay-auth',
            'v': 1,
            'mode': 'connect',
            'credential': this.host.relay.resumeToken
          });
          sock.send(relayAuth, (err: BusinessError) => {
            if (err) {
              this.log(`Failed to send relay-auth: ${err.message}`);
              this.failConnect(new Error(err.message));
            }
          });
          return;
        }
        this.log('WebSocket open; sending e2ee_hello');
        if (this.e2ee && this.ws) {
          const helloJson = this.e2ee.getHelloJson();
          this.ws.send(helloJson, (err: BusinessError) => {
            if (err) {
              this.log(`Failed to send e2ee_hello: ${err.message}`);
              this.failConnect(new Error(err.message));
            }
          });
        }
      });

      sock.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
        if (this.ws !== sock) {
          return;
        }
        if (err) {
          this.log(`WebSocket message error: ${err.message}`);
          return;
        }
        this.lastInboundAt = Date.now();
        this.resetLivenessTimer();
        this.handleRawMessage(value);
      });

      sock.on('close', (_err: BusinessError, value: webSocket.CloseResult) => {
        if (this.ws !== sock) {
          return;
        }
        this.log(`WebSocket closed: code=${value.code} reason=${value.reason}`);
        this.ws = null;
        this.e2ee = null;
        this.clearHandshakeTimer();
        this.clearLivenessTimer();
        if (this.state !== 'auth-failed') {
          this.setState('disconnected');
        }
        this.rejectAllPending(new Error(`Socket closed (${value.code})`));
        this.endAllStreams('closed');
        this.failConnect(new Error(`Socket closed (${value.code}): ${value.reason}`));
        if (this.state !== 'auth-failed') {
          this.scheduleReconnect();
        }
      });

      sock.on('error', (err: BusinessError) => {
        if (this.ws !== sock) {
          return;
        }
        this.log(`WebSocket error: ${err.code} ${err.message}`);
        this.clearHandshakeTimer();
        this.failConnect(new Error(`WebSocket error: ${err.message}`));
      });

      sock.connect(dialUrl, (err: BusinessError) => {
        if (this.ws !== sock) {
          return;
        }
        if (err) {
          this.log(`WebSocket connect() failed: ${err.code} ${err.message}`);
          this.clearHandshakeTimer();
          this.setState('disconnected');
          this.failConnect(new Error(`Connect failed: ${err.message}`));
          this.scheduleReconnect();
        }
      });
    });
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
