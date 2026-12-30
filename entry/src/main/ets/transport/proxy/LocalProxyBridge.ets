import { connection, socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { randomBytes, toHex } from '../crypto/CryptoPrimitives';
import { normalizeProxyHost, ProxyErrorCode, ProxyProtocol, ResolvedProxyConfig } from './ProxyConfig';
import { classifyHostScope, isIpv6Literal, parseIpv4Bytes, parseIpv6Bytes } from './ProxyRoutingPolicy';

const TAG = 'LocalProxyBridge';

export const MAX_TUNNEL_QUEUE_BYTES = 4 * 1024 * 1024;
export const MAX_GLOBAL_QUEUE_BYTES = 16 * 1024 * 1024;
export const MAX_PRE_HANDSHAKE_BYTES = 64 * 1024;
export const HEADER_READ_TIMEOUT_MS = 5000;
export const UPSTREAM_HANDSHAKE_TIMEOUT_MS = 8000;
export const MAX_CONCURRENT_TUNNELS = 12;
export const MAX_INFLIGHT_HANDSHAKES = 6;
export const IDLE_STOP_DELAY_MS = 30000;

export interface BridgeUpstreamSpec {
  protocol: ProxyProtocol;
  host: string;
  port: number;
  username: string;
  password: string;
  caPem?: string;
}

export interface BridgeLeaseHandle {
  port: number;
  localToken: string;
  release: () => void;
}

export interface BridgeTargetErrorRecord {
  code: ProxyErrorCode;
  message: string;
  at: number;
}

export interface BridgeMetrics {
  running: boolean;
  port: number;
  activeTunnels: number;
  activeUpstreamSockets: number;
  peakTunnels: number;
  inFlightHandshakes: number;
  globalQueuedBytes: number;
  peakGlobalQueuedBytes: number;
  rejectedUnregistered: number;
  rejectedPrivate: number;
  rejectedBackpressure: number;
  rejectedAuth: number;
  totalAccepted: number;
}

const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');
const base64Helper = new util.Base64Helper();

function encodeUtf8(str: string): Uint8Array {
  return textEncoder.encodeInto(str);
}

function decodeUtf8(bytes: Uint8Array): string {
  return textDecoder.decodeToString(bytes);
}

function encodeBase64(str: string): string {
  return base64Helper.encodeToStringSync(encodeUtf8(str));
}

function concatUint8(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.byteLength + b.byteLength);
  out.set(a, 0);
  out.set(b, a.byteLength);
  return out;
}

function sliceToArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const out = new ArrayBuffer(bytes.byteLength);
  new Uint8Array(out).set(bytes);
  return out;
}

/**
 * HarmonyOS 26 TLSSocket.on('message') can emit non-ArrayBuffer typed views.
 * Always normalize into a genuine ArrayBuffer before passing to TCPSocketConnection.send().
 */
export function toGenuineArrayBuffer(raw: ArrayBuffer): ArrayBuffer {
  if (raw instanceof ArrayBuffer) {
    return raw.slice(0);
  }
  const view = raw as Object as Uint8Array;
  const out = new ArrayBuffer(view.byteLength);
  new Uint8Array(out).set(view);
  return out;
}

function findHeaderEnd(buf: Uint8Array): number {
  for (let i = 0; i <= buf.byteLength - 4; i++) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

export interface ResolvedSocketEndpoint {
  address: string;
  family: number;
}

/**
 * TCP dials the resolved IP. TLS needs the proxy hostname for SNI and certificate
 * verification, so use DNS only to choose the address family for bind/connect.
 */
export async function resolveProxyHostForSocket(
  hostRaw: string,
  transport: 'tcp' | 'tls' = 'tcp'
): Promise<ResolvedSocketEndpoint> {
  const clean = normalizeProxyHost(hostRaw);
  if (parseIpv4Bytes(clean) !== null) {
    return { address: clean, family: 1 };
  }
  if (parseIpv6Bytes(clean) !== null) {
    return { address: clean, family: 2 };
  }
  const list = await connection.getAddressesByName(clean);
  if (!list || list.length === 0) {
    throw new Error(`DNS resolution returned no addresses for ${clean}`);
  }
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    if (item.address && parseIpv4Bytes(item.address) !== null) {
      return { address: transport === 'tls' ? clean : item.address, family: 1 };
    }
  }
  const first = list[0];
  const fam = first.family === 2 || isIpv6Literal(first.address) ? 2 : 1;
  return { address: transport === 'tls' ? clean : first.address, family: fam };
}

export function buildSocks5ConnectPacket(targetHost: string, targetPort: number): Uint8Array | null {
  const ipv4 = parseIpv4Bytes(targetHost);
  const ipv6 = ipv4 ? null : parseIpv6Bytes(targetHost);
  let req: Uint8Array;
  if (ipv4) {
    req = new Uint8Array(4 + 4 + 2);
    req[0] = 0x05;
    req[1] = 0x01;
    req[2] = 0x00;
    req[3] = 0x01;
    req.set(ipv4, 4);
    req[8] = (targetPort >> 8) & 0xff;
    req[9] = targetPort & 0xff;
  } else if (ipv6) {
    req = new Uint8Array(4 + 16 + 2);
    req[0] = 0x05;
    req[1] = 0x01;
    req[2] = 0x00;
    req[3] = 0x04;
    req.set(ipv6, 4);
    req[20] = (targetPort >> 8) & 0xff;
    req[21] = targetPort & 0xff;
  } else {
    const hostBytes = encodeUtf8(targetHost);
    if (hostBytes.byteLength > 255) {
      return null;
    }
    req = new Uint8Array(4 + 1 + hostBytes.byteLength + 2);
    req[0] = 0x05;
    req[1] = 0x01;
    req[2] = 0x00;
    req[3] = 0x03; // ATYP = DOMAINNAME (remote DNS resolution)
    req[4] = hostBytes.byteLength;
    req.set(hostBytes, 5);
    req[5 + hostBytes.byteLength] = (targetPort >> 8) & 0xff;
    req[5 + hostBytes.byteLength + 1] = targetPort & 0xff;
  }
  return req;
}

export function buildSocks5AuthPacket(username: string, password: string): Uint8Array | null {
  const uBytes = encodeUtf8(username);
  const pBytes = encodeUtf8(password);
  if (uBytes.byteLength === 0 || uBytes.byteLength > 255 || pBytes.byteLength === 0 || pBytes.byteLength > 255) {
    return null;
  }
  const auth = new Uint8Array(3 + uBytes.byteLength + pBytes.byteLength);
  auth[0] = 0x01;
  auth[1] = uBytes.byteLength;
  auth.set(uBytes, 2);
  auth[2 + uBytes.byteLength] = pBytes.byteLength;
  auth.set(pBytes, 3 + uBytes.byteLength);
  return auth;
}

export interface Socks5AuthReplyResult {
  status: 'incomplete' | 'ok' | 'auth_failed' | 'protocol_error';
  ver: number;
  code: number;
}

export function parseSocks5AuthReply(buf: Uint8Array): Socks5AuthReplyResult {
  if (buf.byteLength < 2) {
    return { status: 'incomplete', ver: 0, code: 0 };
  }
  const ver = buf[0];
  const code = buf[1];
  if (ver !== 0x01) {
    return { status: 'protocol_error', ver, code };
  }
  if (code !== 0x00) {
    return { status: 'auth_failed', ver, code };
  }
  return { status: 'ok', ver, code };
}

export interface Socks5ConnectReplyResult {
  status: 'incomplete' | 'ok' | 'rep_error' | 'protocol_error';
  rep: number;
  atyp: number;
  replyLen: number;
}

export function parseSocks5ConnectReply(buf: Uint8Array): Socks5ConnectReplyResult {
  if (buf.byteLength < 4) {
    return { status: 'incomplete', rep: 0, atyp: 0, replyLen: 0 };
  }
  const ver = buf[0];
  const rep = buf[1];
  const rsv = buf[2];
  const atyp = buf[3];
  if (ver !== 0x05 || rsv !== 0x00) {
    return { status: 'protocol_error', rep, atyp, replyLen: 0 };
  }
  if (rep !== 0x00) {
    return { status: 'rep_error', rep, atyp, replyLen: 0 };
  }
  let replyLen = 0;
  if (atyp === 0x01) {
    replyLen = 4 + 4 + 2;
  } else if (atyp === 0x04) {
    replyLen = 4 + 16 + 2;
  } else if (atyp === 0x03) {
    if (buf.byteLength < 5) {
      return { status: 'incomplete', rep, atyp, replyLen: 0 };
    }
    replyLen = 4 + 1 + buf[4] + 2;
  } else {
    return { status: 'protocol_error', rep, atyp, replyLen: 0 };
  }
  if (buf.byteLength < replyLen) {
    return { status: 'incomplete', rep, atyp, replyLen };
  }
  return { status: 'ok', rep, atyp, replyLen };
}

function normalizeTargetKey(host: string, port: number): string {
  const cleanHost = host.trim().toLowerCase().replace(/^\[/, '').replace(/\]$/, '');
  return `${cleanHost}:${port}`;
}

interface ParsedLocalProxyRequest {
  method: string;
  targetHost: string;
  targetPort: number;
  proxyAuth: string;
  rewrittenPlainRequest?: Uint8Array;
  rest: Uint8Array;
}

function parseLocalProxyRequest(buf: Uint8Array, headerEnd: number): ParsedLocalProxyRequest | null {
  const headerText = decodeUtf8(buf.subarray(0, headerEnd));
  const lines = headerText.split('\r\n');
  if (lines.length === 0) {
    return null;
  }
  const reqParts = lines[0].trim().split(' ');
  if (reqParts.length < 3) {
    return null;
  }
  const method = reqParts[0].toUpperCase();
  const rawTarget = reqParts[1];
  const httpVersion = reqParts[2];

  let proxyAuth = '';
  const forwardedHeaders: string[] = [];
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i];
    const sep = line.indexOf(':');
    if (sep > 0) {
      const key = line.slice(0, sep).trim().toLowerCase();
      if (key === 'proxy-authorization') {
        proxyAuth = line.slice(sep + 1).trim();
        continue;
      }
      if (key === 'proxy-connection') {
        continue;
      }
    }
    forwardedHeaders.push(line);
  }

  let targetHost = '';
  let targetPort = 443;
  let rewrittenPlainRequest: Uint8Array | undefined = undefined;

  if (method === 'CONNECT') {
    const ipv6Match = /^\[([^\]]+)\](?::(\d+))?$/.exec(rawTarget);
    if (ipv6Match) {
      targetHost = ipv6Match[1];
      targetPort = ipv6Match[2] ? parseInt(ipv6Match[2], 10) : 443;
    } else {
      const colonIdx = rawTarget.lastIndexOf(':');
      if (colonIdx > 0) {
        targetHost = rawTarget.slice(0, colonIdx);
        targetPort = parseInt(rawTarget.slice(colonIdx + 1), 10) || 443;
      } else {
        targetHost = rawTarget;
      }
    }
  } else {
    // Plain HTTP or ws:// request in proxy form: GET http://host:port/path HTTP/1.1
    const schemeIdx = rawTarget.indexOf('://');
    if (schemeIdx <= 0) {
      return null;
    }
    const scheme = rawTarget.slice(0, schemeIdx).toLowerCase();
    const afterScheme = rawTarget.slice(schemeIdx + 3);
    const slashIdx = afterScheme.indexOf('/');
    const authority = slashIdx >= 0 ? afterScheme.slice(0, slashIdx) : afterScheme;
    const originPath = slashIdx >= 0 ? afterScheme.slice(slashIdx) : '/';

    const ipv6Match = /^\[([^\]]+)\](?::(\d+))?$/.exec(authority);
    if (ipv6Match) {
      targetHost = ipv6Match[1];
      targetPort = ipv6Match[2] ? parseInt(ipv6Match[2], 10) : (scheme === 'https' ? 443 : 80);
    } else {
      const colonIdx = authority.lastIndexOf(':');
      if (colonIdx > 0) {
        targetHost = authority.slice(0, colonIdx);
        targetPort = parseInt(authority.slice(colonIdx + 1), 10) || (scheme === 'https' ? 443 : 80);
      } else {
        targetHost = authority;
        targetPort = scheme === 'https' ? 443 : 80;
      }
    }
    const rebuilt = `${method} ${originPath} ${httpVersion}\r\n${forwardedHeaders.join('\r\n')}\r\n\r\n`;
    rewrittenPlainRequest = encodeUtf8(rebuilt);
  }

  if (targetHost.length === 0 || targetPort <= 0 || targetPort > 65535) {
    return null;
  }

  return {
    method,
    targetHost,
    targetPort,
    proxyAuth,
    rewrittenPlainRequest,
    rest: buf.subarray(headerEnd + 4)
  };
}

class BoundedSerializedSender {
  private queue: ArrayBuffer[] = [];
  private queuedBytes: number = 0;
  private sending: boolean = false;
  private closed: boolean = false;
  private readonly maxQueueBytes: number;
  private readonly writeFn: (buf: ArrayBuffer) => Promise<void>;
  private readonly onOverflow: (reason: string) => void;
  private readonly onErr: (err: string) => void;
  private readonly onGlobalDelta: (delta: number) => boolean;

  constructor(
    maxQueueBytes: number,
    writeFn: (buf: ArrayBuffer) => Promise<void>,
    onGlobalDelta: (delta: number) => boolean,
    onOverflow: (reason: string) => void,
    onErr: (err: string) => void
  ) {
    this.maxQueueBytes = Math.max(1024, maxQueueBytes);
    this.writeFn = writeFn;
    this.onGlobalDelta = onGlobalDelta;
    this.onOverflow = onOverflow;
    this.onErr = onErr;
  }

  enqueue(data: ArrayBuffer): boolean {
    if (this.closed || data.byteLength === 0) {
      return false;
    }
    if (this.queuedBytes + data.byteLength > this.maxQueueBytes) {
      this.onOverflow(`tunnel_queue_exceeded(${this.queuedBytes + data.byteLength}>${this.maxQueueBytes})`);
      return false;
    }
    if (!this.onGlobalDelta(data.byteLength)) {
      this.onOverflow('global_queue_exceeded');
      return false;
    }
    this.queuedBytes += data.byteLength;
    this.queue.push(data);
    this.drain();
    return true;
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    if (this.queuedBytes > 0) {
      this.onGlobalDelta(-this.queuedBytes);
      this.queuedBytes = 0;
    }
    this.queue = [];
  }

  private drain(): void {
    if (this.sending || this.closed || this.queue.length === 0) {
      return;
    }
    const next = this.queue.shift();
    if (!next) {
      return;
    }
    this.sending = true;
    this.writeFn(next)
      .then(() => {
        if (!this.closed) {
          this.queuedBytes = Math.max(0, this.queuedBytes - next.byteLength);
          this.onGlobalDelta(-next.byteLength);
        }
        this.sending = false;
        this.drain();
      })
      .catch((err: BusinessError) => {
        if (!this.closed) {
          this.queuedBytes = Math.max(0, this.queuedBytes - next.byteLength);
          this.onGlobalDelta(-next.byteLength);
        }
        this.sending = false;
        if (!this.closed) {
          this.onErr(`send error: ${err?.code ?? ''} ${err?.message ?? String(err)}`);
        }
      });
  }
}

interface TargetLeaseEntry {
  authCount: number;
  openCount: number;
}

interface StartedBridgeInfo {
  port: number;
  generation: number;
  localToken: string;
}

/**
 * Production on-demand loopback proxy bridge bound strictly to 127.0.0.1:<ephemeral>.
 * Bridges HarmonyOS WebSocket/HTTP clients to authenticated HTTP, HTTPS (TLS-in-TLS),
 * and SOCKS5 (remote DNS + auth) proxies with bounded backpressure, timeouts, and
 * exact host:port target leases.
 */
export class LocalProxyBridge {
  private static instance: LocalProxyBridge | null = null;

  private server: socket.TCPSocketServer | null = null;
  private upstream: BridgeUpstreamSpec | null = null;
  private upstreamFingerprint: string = '';
  private port: number = 0;
  private localToken: string = '';
  private expectedLocalAuthHeader: string = '';
  private bridgeGeneration: number = 0;
  private stopEpoch: number = 0;
  private requestEpoch: number = 0;
  private startingPromise: Promise<number> | null = null;
  private startingGeneration: number = 0;
  private startingRequestEpoch: number = 0;
  private startingFingerprint: string = '';
  private startDelayMsForTest: number = 0;
  private closeDelayMsForTest: number = 0;
  private closedServersCountForTest: number = 0;
  private idleTimerId: number = -1;

  private targetLeases: Map<string, TargetLeaseEntry> = new Map();
  private targetErrors: Map<string, BridgeTargetErrorRecord> = new Map();
  private activeCleanups: Set<() => void> = new Set();

  private totalAccepted: number = 0;
  private activeTunnels: number = 0;
  private activeUpstreamSockets: number = 0;
  private peakTunnels: number = 0;
  private inFlightHandshakes: number = 0;
  private globalQueuedBytes: number = 0;
  private peakGlobalQueuedBytes: number = 0;
  private rejectedUnregistered: number = 0;
  private rejectedPrivate: number = 0;
  private rejectedBackpressure: number = 0;
  private rejectedAuth: number = 0;

  // Test hook overrides (defaults match production constants)
  private tunnelQueueLimitBytes: number = MAX_TUNNEL_QUEUE_BYTES;
  private globalQueueLimitBytes: number = MAX_GLOBAL_QUEUE_BYTES;
  private upstreamHandshakeTimeoutMs: number = UPSTREAM_HANDSHAKE_TIMEOUT_MS;
  private headerReadTimeoutMs: number = HEADER_READ_TIMEOUT_MS;
  private idleStopDelayMs: number = IDLE_STOP_DELAY_MS;
  private extraBypassHosts: string[] = [];

  static getInstance(): LocalProxyBridge {
    if (!LocalProxyBridge.instance) {
      LocalProxyBridge.instance = new LocalProxyBridge();
    }
    return LocalProxyBridge.instance;
  }

  configureLimitsForTest(
    tunnelQueueBytes: number,
    globalQueueBytes: number,
    handshakeTimeoutMs: number,
    headerTimeoutMs: number,
    idleStopMs: number
  ): void {
    this.tunnelQueueLimitBytes = tunnelQueueBytes;
    this.globalQueueLimitBytes = globalQueueBytes;
    this.upstreamHandshakeTimeoutMs = handshakeTimeoutMs;
    this.headerReadTimeoutMs = headerTimeoutMs;
    this.idleStopDelayMs = idleStopMs;
  }

  configureStartDelayForTest(delayMs: number): void {
    this.startDelayMsForTest = Math.max(0, delayMs);
  }

  configureCloseDelayForTest(delayMs: number): void {
    this.closeDelayMsForTest = Math.max(0, delayMs);
  }

  getClosedServersCountForTest(): number {
    return this.closedServersCountForTest;
  }

  getActiveLeaseCount(targetHost: string, targetPort: number): number {
    const entry = this.targetLeases.get(normalizeTargetKey(targetHost, targetPort));
    return entry ? entry.authCount + entry.openCount : 0;
  }

  getUpstreamForTest(): BridgeUpstreamSpec | null {
    return this.upstream;
  }

  getMetrics(): BridgeMetrics {
    return {
      running: this.server !== null && this.port > 0,
      port: this.port,
      activeTunnels: this.activeTunnels,
      activeUpstreamSockets: this.activeUpstreamSockets,
      peakTunnels: this.peakTunnels,
      inFlightHandshakes: this.inFlightHandshakes,
      globalQueuedBytes: this.globalQueuedBytes,
      peakGlobalQueuedBytes: this.peakGlobalQueuedBytes,
      rejectedUnregistered: this.rejectedUnregistered,
      rejectedPrivate: this.rejectedPrivate,
      rejectedBackpressure: this.rejectedBackpressure,
      rejectedAuth: this.rejectedAuth,
      totalAccepted: this.totalAccepted
    };
  }

  getLastTargetError(host: string, port: number): BridgeTargetErrorRecord | null {
    const key = normalizeTargetKey(host, port);
    const rec = this.targetErrors.get(key);
    if (!rec || Date.now() - rec.at > 30000) {
      return null;
    }
    return rec;
  }

  clearTargetError(host: string, port: number): void {
    this.targetErrors.delete(normalizeTargetKey(host, port));
  }

  private recordTargetError(host: string, port: number, code: ProxyErrorCode, message: string): void {
    this.targetErrors.set(normalizeTargetKey(host, port), {
      code,
      message,
      at: Date.now()
    });
  }

  private specFingerprint(spec: BridgeUpstreamSpec): string {
    return `${spec.protocol}|${spec.host.trim().toLowerCase()}|${spec.port}|${spec.username}|${spec.password.length}|${spec.caPem ? 'ca' : ''}`;
  }

  async acquireTargetLease(
    config: ResolvedProxyConfig,
    targetHost: string,
    targetPort: number,
    requireLocalAuth: boolean = false,
    caPem?: string
  ): Promise<BridgeLeaseHandle> {
    const spec: BridgeUpstreamSpec = {
      protocol: config.protocol,
      host: normalizeProxyHost(config.host),
      port: config.port,
      username: config.username.trim(),
      password: config.password,
      caPem
    };
    this.extraBypassHosts = config.bypassHosts.slice();
    return this.acquireTargetLeaseWithSpec(spec, targetHost, targetPort, requireLocalAuth);
  }

  async acquireTargetLeaseWithSpec(
    spec: BridgeUpstreamSpec,
    targetHost: string,
    targetPort: number,
    requireLocalAuth: boolean = false
  ): Promise<BridgeLeaseHandle> {
    const started = await this.ensureStarted(spec);
    const leaseGen = started.generation;
    if (this.bridgeGeneration !== leaseGen || !this.server) {
      throw new Error('Bridge invalidated before lease registration');
    }
    const key = normalizeTargetKey(targetHost, targetPort);
    const existing = this.targetLeases.get(key);
    if (existing) {
      if (requireLocalAuth) {
        existing.authCount += 1;
      } else {
        existing.openCount += 1;
      }
    } else {
      this.targetLeases.set(key, {
        authCount: requireLocalAuth ? 1 : 0,
        openCount: requireLocalAuth ? 0 : 1
      });
    }
    this.clearTargetError(targetHost, targetPort);
    this.clearIdleTimer();

    let released = false;
    return {
      port: started.port,
      localToken: started.localToken,
      release: () => {
        if (released) {
          return;
        }
        released = true;
        if (this.bridgeGeneration !== leaseGen) {
          return;
        }
        const entry = this.targetLeases.get(key);
        if (entry) {
          if (requireLocalAuth) {
            entry.authCount = Math.max(0, entry.authCount - 1);
          } else {
            entry.openCount = Math.max(0, entry.openCount - 1);
          }
          if (entry.authCount + entry.openCount <= 0) {
            this.targetLeases.delete(key);
          }
        }
        this.scheduleIdleStopIfEmpty();
      }
    };
  }

  private async ensureStarted(spec: BridgeUpstreamSpec): Promise<StartedBridgeInfo> {
    const nextFp = this.specFingerprint(spec);
    if (this.server && this.port > 0 && this.upstreamFingerprint === nextFp) {
      // Update credentials in place (e.g. same length but different secret)
      this.upstream = spec;
      this.clearIdleTimer();
      return { port: this.port, generation: this.bridgeGeneration, localToken: this.localToken };
    }

    if (this.startingPromise && this.startingFingerprint === nextFp) {
      const waitGen = this.startingGeneration;
      const waitReqEpoch = this.startingRequestEpoch;
      const waitStopEpoch = this.stopEpoch;
      const p = await this.startingPromise;
      if (
        this.requestEpoch !== waitReqEpoch ||
        this.stopEpoch !== waitStopEpoch ||
        this.bridgeGeneration !== waitGen ||
        !this.server ||
        p <= 0 ||
        this.upstreamFingerprint !== nextFp
      ) {
        throw new Error('Bridge start cancelled by stop or newer proxy configuration');
      }
      this.upstream = spec;
      return { port: p, generation: waitGen, localToken: this.localToken };
    }

    const myReqEpoch = ++this.requestEpoch;
    if (this.startingPromise || (this.server && this.upstreamFingerprint !== nextFp)) {
      await this.closeResourcesOnly();
      if (this.requestEpoch !== myReqEpoch) {
        throw new Error('Bridge start superseded while closing previous server');
      }
    }

    this.bridgeGeneration += 1;
    const myGen = this.bridgeGeneration;
    const myStopEpoch = this.stopEpoch;
    const token = toHex(randomBytes(16));
    const authHeader = 'Basic ' + encodeBase64(`bridge:${token}`);
    this.upstream = spec;
    this.upstreamFingerprint = nextFp;
    this.localToken = token;
    this.expectedLocalAuthHeader = authHeader;
    this.startingGeneration = myGen;
    this.startingRequestEpoch = myReqEpoch;
    this.startingFingerprint = nextFp;

    const closeAbortedServer = async (srv: socket.TCPSocketServer): Promise<void> => {
      try {
        await srv.close();
        this.closedServersCountForTest += 1;
      } catch {
        // ignore
      }
    };

    const startTask = (async (): Promise<number> => {
      const srv = socket.constructTCPSocketServerInstance();
      try {
        if (this.startDelayMsForTest > 0) {
          await new Promise<void>((r) => setTimeout(r, this.startDelayMsForTest));
        }
        if (this.requestEpoch !== myReqEpoch || this.bridgeGeneration !== myGen || this.stopEpoch !== myStopEpoch) {
          await closeAbortedServer(srv);
          throw new Error('Bridge start superseded before listen');
        }
        await srv.listen({ address: '127.0.0.1', port: 0, family: 1 });
        if (this.requestEpoch !== myReqEpoch || this.bridgeGeneration !== myGen || this.stopEpoch !== myStopEpoch) {
          await closeAbortedServer(srv);
          throw new Error('Bridge start superseded after listen');
        }
        const addr = await srv.getLocalAddress();
        if (this.requestEpoch !== myReqEpoch || this.bridgeGeneration !== myGen || this.stopEpoch !== myStopEpoch) {
          await closeAbortedServer(srv);
          throw new Error('Bridge start superseded after getLocalAddress');
        }
        const boundPort = addr.port ?? 0;
        if (this.server && this.server !== srv) {
          const orphan = this.server;
          this.server = null;
          closeAbortedServer(orphan).catch(() => {});
        }
        this.port = boundPort;
        this.server = srv;
        srv.on('connect', (client: socket.TCPSocketConnection) => {
          if (this.bridgeGeneration !== myGen) {
            try {
              client.close().catch(() => {});
            } catch {
              // ignore
            }
            return;
          }
          this.handleClient(client);
        });
        hilog.info(0xFF00, TAG, 'Started on 127.0.0.1:%{public}d -> %{public}s://%{public}s:%{public}d',
          this.port, spec.protocol, spec.host, spec.port);
        return boundPort;
      } catch (err) {
        if (this.bridgeGeneration === myGen) {
          this.port = 0;
          this.server = null;
          this.upstream = null;
          this.upstreamFingerprint = '';
        }
        throw err as Error;
      }
    })().finally(() => {
      if (this.startingGeneration === myGen) {
        this.startingPromise = null;
        this.startingGeneration = 0;
        this.startingRequestEpoch = 0;
        this.startingFingerprint = '';
      }
    });

    this.startingPromise = startTask;
    const boundPort = await startTask;
    if (
      this.requestEpoch !== myReqEpoch ||
      this.bridgeGeneration !== myGen ||
      this.stopEpoch !== myStopEpoch ||
      !this.server ||
      boundPort <= 0
    ) {
      throw new Error('Bridge start superseded before lease handoff');
    }
    return { port: boundPort, generation: myGen, localToken: token };
  }

  private async closeResourcesOnly(): Promise<void> {
    this.stopEpoch += 1;
    this.bridgeGeneration += 1;
    this.startingPromise = null;
    this.startingGeneration = 0;
    this.startingRequestEpoch = 0;
    this.startingFingerprint = '';
    this.clearIdleTimer();
    const cleanups: Array<() => void> = [];
    this.activeCleanups.forEach((fn: () => void) => cleanups.push(fn));
    for (let i = 0; i < cleanups.length; i++) {
      try {
        cleanups[i]();
      } catch {
        // ignore
      }
    }
    this.activeCleanups.clear();
    this.targetLeases.clear();
    this.globalQueuedBytes = 0;
    this.inFlightHandshakes = 0;
    this.port = 0;
    this.upstream = null;
    this.upstreamFingerprint = '';
    if (this.server) {
      const s = this.server;
      this.server = null;
      if (this.closeDelayMsForTest > 0) {
        await new Promise<void>((r) => setTimeout(r, this.closeDelayMsForTest));
      }
      try {
        await s.close();
        this.closedServersCountForTest += 1;
      } catch {
        // ignore
      }
    }
  }

  async stop(): Promise<void> {
    this.requestEpoch += 1;
    await this.closeResourcesOnly();
  }

  private clearIdleTimer(): void {
    if (this.idleTimerId >= 0) {
      clearTimeout(this.idleTimerId);
      this.idleTimerId = -1;
    }
  }

  private scheduleIdleStopIfEmpty(): void {
    if (this.activeTunnels > 0 || this.targetLeases.size > 0 || !this.server) {
      return;
    }
    this.clearIdleTimer();
    this.idleTimerId = setTimeout(() => {
      this.idleTimerId = -1;
      if (this.activeTunnels === 0 && this.targetLeases.size === 0 && this.server) {
        hilog.info(0xFF00, TAG, 'Idle timeout reached; stopping local bridge');
        this.stop().catch(() => {});
      }
    }, this.idleStopDelayMs);
  }

  private adjustGlobalQueuedBytes(delta: number): boolean {
    if (delta > 0 && this.globalQueuedBytes + delta > this.globalQueueLimitBytes) {
      return false;
    }
    this.globalQueuedBytes = Math.max(0, this.globalQueuedBytes + delta);
    if (this.globalQueuedBytes > this.peakGlobalQueuedBytes) {
      this.peakGlobalQueuedBytes = this.globalQueuedBytes;
    }
    return true;
  }

  private handleClient(client: socket.TCPSocketConnection): void {
    this.totalAccepted += 1;
    this.clearIdleTimer();

    if (this.activeTunnels >= MAX_CONCURRENT_TUNNELS || this.inFlightHandshakes >= MAX_INFLIGHT_HANDSHAKES) {
      this.rejectedBackpressure += 1;
      client.send({ data: sliceToArrayBuffer(encodeUtf8('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')) })
        .catch(() => {})
        .finally(() => {
          client.close().catch(() => {});
        });
      return;
    }

    this.activeTunnels += 1;
    this.inFlightHandshakes += 1;
    if (this.activeTunnels > this.peakTunnels) {
      this.peakTunnels = this.activeTunnels;
    }

    let stage: 'header' | 'connecting' | 'tunnel' | 'closed' = 'header';
    let handshakeCounted = true;
    let headerBuf = new Uint8Array(0);
    let pendingFromClient: ArrayBuffer[] = [];
    let pendingClientBytes = 0;

    let upTcp: socket.TCPSocket | null = null;
    let upTls: socket.TLSSocket | null = null;
    let upSender: BoundedSerializedSender | null = null;
    let cancelUpstreamDial: (() => void) | null = null;
    let upstreamSocketTracked: boolean = false;
    let headerTimerId: number = -1;
    let upstreamTimerId: number = -1;

    const releaseUpstreamSocketMetric = (): void => {
      if (upstreamSocketTracked) {
        upstreamSocketTracked = false;
        this.activeUpstreamSockets = Math.max(0, this.activeUpstreamSockets - 1);
      }
    };

    const releaseHandshakeSlot = (): void => {
      if (handshakeCounted) {
        handshakeCounted = false;
        this.inFlightHandshakes = Math.max(0, this.inFlightHandshakes - 1);
      }
    };

    const cleanup = (): void => {
      if (stage === 'closed') {
        return;
      }
      stage = 'closed';
      if (headerTimerId >= 0) {
        clearTimeout(headerTimerId);
        headerTimerId = -1;
      }
      if (upstreamTimerId >= 0) {
        clearTimeout(upstreamTimerId);
        upstreamTimerId = -1;
      }
      if (cancelUpstreamDial) {
        const cancel = cancelUpstreamDial;
        cancelUpstreamDial = null;
        try {
          cancel();
        } catch {
          // ignore
        }
      }
      releaseHandshakeSlot();
      this.activeCleanups.delete(cleanup);
      this.activeTunnels = Math.max(0, this.activeTunnels - 1);
      clientSender.close();
      if (upSender) {
        upSender.close();
      }
      pendingFromClient = [];
      pendingClientBytes = 0;
      try {
        client.off('message');
        client.off('close');
        client.off('error');
        client.close().catch(() => {});
      } catch {
        // ignore
      }
      if (upTcp) {
        const t = upTcp;
        upTcp = null;
        try {
          t.off('message');
          t.off('close');
          t.off('error');
          t.close().catch(() => {});
        } catch {
          // ignore
        }
        releaseUpstreamSocketMetric();
      }
      if (upTls) {
        const t = upTls;
        upTls = null;
        try {
          t.off('message');
          t.off('close');
          t.off('error');
          t.close().catch(() => {});
        } catch {
          // ignore
        }
        releaseUpstreamSocketMetric();
      }
      this.scheduleIdleStopIfEmpty();
    };

    const onBackpressureOverflow = (reason: string): void => {
      this.rejectedBackpressure += 1;
      hilog.warn(0xFF00, TAG, 'Closing tunnel on backpressure limit: %{public}s', reason);
      cleanup();
    };

    const clientSender = new BoundedSerializedSender(
      this.tunnelQueueLimitBytes,
      (buf: ArrayBuffer) => client.send({ data: buf }),
      (delta: number) => this.adjustGlobalQueuedBytes(delta),
      onBackpressureOverflow,
      () => cleanup()
    );

    this.activeCleanups.add(cleanup);

    headerTimerId = setTimeout(() => {
      headerTimerId = -1;
      if (stage === 'header') {
        cleanup();
      }
    }, this.headerReadTimeoutMs);

    client.on('close', () => cleanup());
    client.on('error', () => cleanup());

    client.on('message', (info: socket.SocketMessageInfo) => {
      if (stage === 'closed') {
        return;
      }
      const chunkBuf = toGenuineArrayBuffer(info.message);
      if (stage === 'tunnel') {
        if (upSender) {
          upSender.enqueue(chunkBuf);
        }
        return;
      }
      if (stage === 'connecting') {
        if (pendingClientBytes + chunkBuf.byteLength > MAX_PRE_HANDSHAKE_BYTES) {
          onBackpressureOverflow('pre_handshake_buffer_exceeded');
          return;
        }
        pendingClientBytes += chunkBuf.byteLength;
        pendingFromClient.push(chunkBuf);
        return;
      }

      if (headerBuf.byteLength + chunkBuf.byteLength > 16384) {
        cleanup();
        return;
      }
      headerBuf = concatUint8(headerBuf, new Uint8Array(chunkBuf));
      const headerEnd = findHeaderEnd(headerBuf);
      if (headerEnd < 0) {
        return;
      }
      if (headerTimerId >= 0) {
        clearTimeout(headerTimerId);
        headerTimerId = -1;
      }

      const parsed = parseLocalProxyRequest(headerBuf, headerEnd);
      if (!parsed) {
        clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')));
        setTimeout(() => cleanup(), 40);
        return;
      }

      // 1. Always reject private/loopback target forwarding to prevent SSRF / loopback reflection
      if (classifyHostScope(parsed.targetHost, this.extraBypassHosts) === 'private') {
        this.rejectedPrivate += 1;
        hilog.warn(0xFF00, TAG, 'Blocked private target %{public}s:%{public}d', parsed.targetHost, parsed.targetPort);
        clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')));
        setTimeout(() => cleanup(), 40);
        return;
      }

      // 2. Enforce exact host:port lease allowlist
      const targetKey = normalizeTargetKey(parsed.targetHost, parsed.targetPort);
      const lease = this.targetLeases.get(targetKey);
      if (!lease || (lease.authCount + lease.openCount) <= 0) {
        this.rejectedUnregistered += 1;
        hilog.warn(0xFF00, TAG, 'Blocked unregistered target %{public}s', targetKey);
        clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')));
        setTimeout(() => cleanup(), 40);
        return;
      }

      // 3. Enforce local Proxy-Authorization whenever all active leases for this target require auth
      //    (HTTP image downloads), or if a client sent a non-matching Proxy-Authorization header.
      const requireAuthForTarget = lease.openCount === 0 && lease.authCount > 0;
      if (requireAuthForTarget) {
        if (parsed.proxyAuth !== this.expectedLocalAuthHeader) {
          this.rejectedAuth += 1;
          clientSender.enqueue(sliceToArrayBuffer(encodeUtf8(
            'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="LocalBridge"\r\nConnection: close\r\nContent-Length: 0\r\n\r\n'
          )));
          setTimeout(() => cleanup(), 40);
          return;
        }
      } else if (parsed.proxyAuth.length > 0 && parsed.proxyAuth !== this.expectedLocalAuthHeader) {
        this.rejectedAuth += 1;
        clientSender.enqueue(sliceToArrayBuffer(encodeUtf8(
          'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="LocalBridge"\r\nConnection: close\r\nContent-Length: 0\r\n\r\n'
        )));
        setTimeout(() => cleanup(), 40);
        return;
      }

      const upstreamSpec = this.upstream;
      if (!upstreamSpec) {
        cleanup();
        return;
      }

      stage = 'connecting';
      if (parsed.rewrittenPlainRequest) {
        pendingFromClient.push(sliceToArrayBuffer(parsed.rewrittenPlainRequest));
        pendingClientBytes += parsed.rewrittenPlainRequest.byteLength;
      }
      if (parsed.rest.byteLength > 0) {
        if (pendingClientBytes + parsed.rest.byteLength > MAX_PRE_HANDSHAKE_BYTES) {
          onBackpressureOverflow('pre_handshake_rest_exceeded');
          return;
        }
        pendingFromClient.push(sliceToArrayBuffer(parsed.rest));
        pendingClientBytes += parsed.rest.byteLength;
      }

      const isConnect = parsed.method === 'CONNECT';

      upstreamTimerId = setTimeout(() => {
        upstreamTimerId = -1;
        if (stage === 'connecting') {
          if (cancelUpstreamDial) {
            const cancel = cancelUpstreamDial;
            cancelUpstreamDial = null;
            try {
              cancel();
            } catch {
              // ignore
            }
          }
          this.recordTargetError(parsed.targetHost, parsed.targetPort, 'proxy_unreachable', '代理握手超时');
          clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 504 Gateway Timeout\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')));
          setTimeout(() => cleanup(), 40);
        }
      }, this.upstreamHandshakeTimeoutMs);

      const onUpstreamTcpReady = (tcp: socket.TCPSocket, extra: Uint8Array): void => {
        cancelUpstreamDial = null;
        if (upstreamTimerId >= 0) {
          clearTimeout(upstreamTimerId);
          upstreamTimerId = -1;
        }
        releaseHandshakeSlot();
        if (stage === 'closed') {
          try {
            tcp.off('message');
            tcp.off('close');
            tcp.off('error');
            tcp.close().catch(() => {});
          } catch {
            // ignore
          }
          releaseUpstreamSocketMetric();
          return;
        }
        upTcp = tcp;
        upSender = new BoundedSerializedSender(
          this.tunnelQueueLimitBytes,
          (buf: ArrayBuffer) => tcp.send({ data: buf }),
          (delta: number) => this.adjustGlobalQueuedBytes(delta),
          onBackpressureOverflow,
          () => cleanup()
        );
        stage = 'tunnel';
        if (isConnect) {
          clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 200 Connection Established\r\n\r\n')));
        }
        if (extra.byteLength > 0) {
          clientSender.enqueue(sliceToArrayBuffer(extra));
        }
        for (let i = 0; i < pendingFromClient.length; i++) {
          upSender.enqueue(pendingFromClient[i]);
        }
        pendingFromClient = [];
        pendingClientBytes = 0;

        tcp.on('message', (upInfo: socket.SocketMessageInfo) => {
          if (stage === 'tunnel') {
            clientSender.enqueue(toGenuineArrayBuffer(upInfo.message));
          }
        });
        tcp.on('close', () => cleanup());
        tcp.on('error', () => cleanup());
      };

      const onUpstreamTlsReady = (tlsSock: socket.TLSSocket, extra: Uint8Array): void => {
        cancelUpstreamDial = null;
        if (upstreamTimerId >= 0) {
          clearTimeout(upstreamTimerId);
          upstreamTimerId = -1;
        }
        releaseHandshakeSlot();
        if (stage === 'closed') {
          try {
            tlsSock.off('message');
            tlsSock.off('close');
            tlsSock.off('error');
            tlsSock.close().catch(() => {});
          } catch {
            // ignore
          }
          releaseUpstreamSocketMetric();
          return;
        }
        upTls = tlsSock;
        upSender = new BoundedSerializedSender(
          this.tunnelQueueLimitBytes,
          (buf: ArrayBuffer) => tlsSock.send(buf),
          (delta: number) => this.adjustGlobalQueuedBytes(delta),
          onBackpressureOverflow,
          () => cleanup()
        );
        stage = 'tunnel';
        if (isConnect) {
          clientSender.enqueue(sliceToArrayBuffer(encodeUtf8('HTTP/1.1 200 Connection Established\r\n\r\n')));
        }
        if (extra.byteLength > 0) {
          clientSender.enqueue(sliceToArrayBuffer(extra));
        }
        for (let i = 0; i < pendingFromClient.length; i++) {
          upSender.enqueue(pendingFromClient[i]);
        }
        pendingFromClient = [];
        pendingClientBytes = 0;

        tlsSock.on('message', (upInfo: socket.SocketMessageInfo) => {
          if (stage === 'tunnel') {
            clientSender.enqueue(toGenuineArrayBuffer(upInfo.message));
          }
        });
        tlsSock.on('close', () => cleanup());
        tlsSock.on('error', () => cleanup());
      };

      const onUpstreamFailed = (code: ProxyErrorCode, msg: string): void => {
        cancelUpstreamDial = null;
        releaseUpstreamSocketMetric();
        if (upstreamTimerId >= 0) {
          clearTimeout(upstreamTimerId);
          upstreamTimerId = -1;
        }
        releaseHandshakeSlot();
        this.recordTargetError(parsed.targetHost, parsed.targetPort, code, msg);
        if (stage !== 'closed') {
          const statusLine = code === 'proxy_auth_failed'
            ? 'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="Upstream"\r\nConnection: close\r\nContent-Length: 0\r\n\r\n'
            : 'HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n';
          clientSender.enqueue(sliceToArrayBuffer(encodeUtf8(statusLine)));
          setTimeout(() => cleanup(), 40);
        }
      };

      const trackAndRegisterCancel = (cancelFn: () => void): void => {
        upstreamSocketTracked = true;
        this.activeUpstreamSockets += 1;
        cancelUpstreamDial = () => {
          cancelFn();
          releaseUpstreamSocketMetric();
        };
      };

      if (upstreamSpec.protocol === 'socks5') {
        trackAndRegisterCancel(
          this.dialUpstreamSocks5(upstreamSpec, parsed.targetHost, parsed.targetPort, onUpstreamTcpReady, onUpstreamFailed)
        );
      } else if (upstreamSpec.protocol === 'http') {
        trackAndRegisterCancel(
          this.dialUpstreamHttpProxy(upstreamSpec, parsed.targetHost, parsed.targetPort, onUpstreamTcpReady, onUpstreamFailed)
        );
      } else {
        trackAndRegisterCancel(
          this.dialUpstreamHttpsProxy(upstreamSpec, parsed.targetHost, parsed.targetPort, onUpstreamTlsReady, onUpstreamFailed)
        );
      }
    });
  }

  private dialUpstreamHttpProxy(
    spec: BridgeUpstreamSpec,
    targetHost: string,
    targetPort: number,
    onReady: (tcp: socket.TCPSocket, extra: Uint8Array) => void,
    onError: (code: ProxyErrorCode, msg: string) => void
  ): () => void {
    const tcp = socket.constructTCPSocketInstance();
    let settled = false;
    let rxBuf = new Uint8Array(0);
    const family = isIpv6Literal(spec.host) ? 2 : 1;
    const hostForConnect = isIpv6Literal(targetHost) ? `[${targetHost}]` : targetHost;

    const closeSocket = (): void => {
      try {
        tcp.off('message');
        tcp.off('close');
        tcp.off('error');
        tcp.close().catch(() => {});
      } catch {
        // ignore
      }
    };

    const fail = (code: ProxyErrorCode, msg: string): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
      onError(code, msg);
    };

    const cancel = (): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
    };

    tcp.on('message', (info: socket.SocketMessageInfo) => {
      if (settled) {
        return;
      }
      rxBuf = concatUint8(rxBuf, new Uint8Array(toGenuineArrayBuffer(info.message)));
      const headerEnd = findHeaderEnd(rxBuf);
      if (headerEnd < 0) {
        if (rxBuf.byteLength > 16384) {
          fail('proxy_protocol_error', 'HTTP 代理响应头过长');
        }
        return;
      }
      const firstLine = (decodeUtf8(rxBuf.subarray(0, headerEnd)).split('\r\n')[0] ?? '').trim();
      const statusMatch = /^HTTP\/\d\.\d\s+(\d{3})/.exec(firstLine);
      const statusCode = statusMatch ? parseInt(statusMatch[1], 10) : 0;
      if (statusCode === 200) {
        const extra = rxBuf.subarray(headerEnd + 4);
        settled = true;
        tcp.off('message');
        tcp.off('close');
        tcp.off('error');
        onReady(tcp, extra);
        return;
      }
      if (statusCode === 407) {
        fail('proxy_auth_failed', 'HTTP 代理身份验证失败 (407)');
        return;
      }
      if (statusCode === 502 || statusCode === 503 || statusCode === 504 || statusCode === 403) {
        fail('target_unreachable_via_proxy', `HTTP 代理拒绝或无法访问目标 (${statusCode})`);
        return;
      }
      fail('proxy_protocol_error', `HTTP 代理返回异常响应 (${firstLine})`);
    });
    tcp.on('close', () => {
      setTimeout(() => fail('proxy_unreachable', 'HTTP 代理在握手阶段断开'), 25);
    });
    tcp.on('error', (err: BusinessError) => fail('proxy_unreachable', `HTTP 代理连接失败 (${err?.code ?? ''})`));

    resolveProxyHostForSocket(spec.host).then((resolved: ResolvedSocketEndpoint) => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      return tcp.connect({
        address: { address: resolved.address, port: spec.port, family: resolved.family },
        timeout: this.upstreamHandshakeTimeoutMs
      });
    }).then(() => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      let req = `CONNECT ${hostForConnect}:${targetPort} HTTP/1.1\r\nHost: ${hostForConnect}:${targetPort}\r\n`;
      if (spec.username.length > 0) {
        const basic = encodeBase64(`${spec.username}:${spec.password}`);
        req += `Proxy-Authorization: Basic ${basic}\r\n`;
      }
      req += '\r\n';
      return tcp.send({ data: sliceToArrayBuffer(encodeUtf8(req)) });
    }).catch((err: BusinessError) => {
      fail('proxy_unreachable', `无法连接 HTTP 代理 (${err?.code ?? ''})`);
    });
    return cancel;
  }

  private dialUpstreamHttpsProxy(
    spec: BridgeUpstreamSpec,
    targetHost: string,
    targetPort: number,
    onReady: (tlsSock: socket.TLSSocket, extra: Uint8Array) => void,
    onError: (code: ProxyErrorCode, msg: string) => void
  ): () => void {
    const tlsSock = socket.constructTLSSocketInstance();
    let settled = false;
    let connectedTls = false;
    let rxBuf = new Uint8Array(0);
    const family = isIpv6Literal(spec.host) ? 2 : 1;
    const hostForConnect = isIpv6Literal(targetHost) ? `[${targetHost}]` : targetHost;

    const closeSocket = (): void => {
      try {
        tlsSock.off('message');
        tlsSock.off('close');
        tlsSock.off('error');
        tlsSock.close().catch(() => {});
      } catch {
        // ignore
      }
    };

    const fail = (code: ProxyErrorCode, msg: string): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
      onError(code, msg);
    };

    const cancel = (): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
    };

    let resolvedEndpoint: ResolvedSocketEndpoint = { address: spec.host, family };
    resolveProxyHostForSocket(spec.host, 'tls').then((ep: ResolvedSocketEndpoint) => {
      resolvedEndpoint = ep;
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      const bindAddr = ep.family === 2 ? '::' : '0.0.0.0';
      return tlsSock.bind({ address: bindAddr, port: 0, family: ep.family });
    }).then(() => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      tlsSock.on('message', (info: socket.SocketMessageInfo) => {
        if (settled) {
          return;
        }
        rxBuf = concatUint8(rxBuf, new Uint8Array(toGenuineArrayBuffer(info.message)));
        const headerEnd = findHeaderEnd(rxBuf);
        if (headerEnd < 0) {
          if (rxBuf.byteLength > 16384) {
            fail('proxy_protocol_error', 'HTTPS 代理响应头过长');
          }
          return;
        }
        const firstLine = (decodeUtf8(rxBuf.subarray(0, headerEnd)).split('\r\n')[0] ?? '').trim();
        const statusMatch = /^HTTP\/\d\.\d\s+(\d{3})/.exec(firstLine);
        const statusCode = statusMatch ? parseInt(statusMatch[1], 10) : 0;
        if (statusCode === 200) {
          const extra = rxBuf.subarray(headerEnd + 4);
          settled = true;
          tlsSock.off('message');
          tlsSock.off('close');
          tlsSock.off('error');
          onReady(tlsSock, extra);
          return;
        }
        if (statusCode === 407) {
          fail('proxy_auth_failed', 'HTTPS 代理身份验证失败 (407)');
          return;
        }
        if (statusCode === 502 || statusCode === 503 || statusCode === 504 || statusCode === 403) {
          fail('target_unreachable_via_proxy', `HTTPS 代理无法访问目标 (${statusCode})`);
          return;
        }
        fail('proxy_protocol_error', `HTTPS 代理返回异常响应 (${firstLine})`);
      });
      tlsSock.on('close', () => {
        setTimeout(() => fail('proxy_unreachable', 'HTTPS 代理在握手阶段断开'), 25);
      });
      tlsSock.on('error', (err: BusinessError) => {
        if (!connectedTls) {
          return;
        }
        const codeNum = err?.code ?? 0;
        const isTlsErr = (codeNum >= 2303500 && codeNum <= 2303599) || (codeNum >= 2303100 && codeNum <= 2303199);
        fail(isTlsErr ? 'proxy_protocol_error' : 'proxy_unreachable', `HTTPS 代理异常 (${codeNum})`);
      });

      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      const secureOptions: socket.TLSSecureOptions = spec.caPem ? { ca: [spec.caPem] } : {};
      return tlsSock.connect({
        address: { address: resolvedEndpoint.address, port: spec.port, family: resolvedEndpoint.family },
        secureOptions
      });
    }).then(() => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      connectedTls = true;
      let req = `CONNECT ${hostForConnect}:${targetPort} HTTP/1.1\r\nHost: ${hostForConnect}:${targetPort}\r\n`;
      if (spec.username.length > 0) {
        const basic = encodeBase64(`${spec.username}:${spec.password}`);
        req += `Proxy-Authorization: Basic ${basic}\r\n`;
      }
      req += '\r\n';
      return tlsSock.send(req);
    }).catch((err: BusinessError) => {
      const codeNum = err?.code ?? 0;
      const isTlsErr = (codeNum >= 2303500 && codeNum <= 2303599) || (codeNum >= 2303100 && codeNum <= 2303199);
      fail(isTlsErr ? 'proxy_protocol_error' : 'proxy_unreachable', `无法建立 HTTPS 代理连接 (${codeNum})`);
    });
    return cancel;
  }

  private dialUpstreamSocks5(
    spec: BridgeUpstreamSpec,
    targetHost: string,
    targetPort: number,
    onReady: (tcp: socket.TCPSocket, extra: Uint8Array) => void,
    onError: (code: ProxyErrorCode, msg: string) => void
  ): () => void {
    const tcp = socket.constructTCPSocketInstance();
    let settled = false;
    let step: 'method' | 'auth' | 'connect' = 'method';
    let rxBuf = new Uint8Array(0);
    const hasAuth = spec.username.length > 0;
    const family = isIpv6Literal(spec.host) ? 2 : 1;

    const closeSocket = (): void => {
      try {
        tcp.off('message');
        tcp.off('close');
        tcp.off('error');
        tcp.close().catch(() => {});
      } catch {
        // ignore
      }
    };

    const fail = (code: ProxyErrorCode, msg: string): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
      onError(code, msg);
    };

    const cancel = (): void => {
      if (settled) {
        return;
      }
      settled = true;
      closeSocket();
    };

    const sendConnectRequest = (): void => {
      const req = buildSocks5ConnectPacket(targetHost, targetPort);
      if (!req) {
        fail('proxy_protocol_error', '目标域名过长');
        return;
      }
      step = 'connect';
      tcp.send({ data: sliceToArrayBuffer(req) }).catch(() => {
        fail('proxy_unreachable', 'SOCKS5 发送连接请求失败');
      });
    };

    const processRx = (): void => {
      if (settled) {
        return;
      }
      if (step === 'method') {
        if (rxBuf.byteLength < 2) {
          return;
        }
        const ver = rxBuf[0];
        const method = rxBuf[1];
        rxBuf = rxBuf.subarray(2);
        if (ver !== 0x05) {
          fail('proxy_protocol_error', `SOCKS5 协议版本不匹配 (${ver})`);
          return;
        }
        if (method === 0xff) {
          fail('proxy_auth_failed', 'SOCKS5 代理需要身份验证或不支持当前认证方式');
          return;
        }
        if (method === 0x02) {
          const auth = buildSocks5AuthPacket(spec.username, spec.password);
          if (!auth) {
            fail('proxy_auth_failed', 'SOCKS5 用户名或密码长度超出协议限制（最多 255 字节）');
            return;
          }
          step = 'auth';
          tcp.send({ data: sliceToArrayBuffer(auth) }).catch(() => {
            fail('proxy_unreachable', 'SOCKS5 发送鉴权失败');
          });
          return;
        }
        if (method === 0x00) {
          sendConnectRequest();
          return;
        }
        fail('proxy_protocol_error', `SOCKS5 代理返回未知认证方式 (${method})`);
        return;
      }

      if (step === 'auth') {
        const authReply = parseSocks5AuthReply(rxBuf);
        if (authReply.status === 'incomplete') {
          return;
        }
        rxBuf = rxBuf.subarray(2);
        if (authReply.status === 'protocol_error') {
          fail('proxy_protocol_error', `SOCKS5 认证响应协议版本异常 (${authReply.ver})`);
          return;
        }
        if (authReply.status === 'auth_failed') {
          fail('proxy_auth_failed', 'SOCKS5 用户名或密码错误');
          return;
        }
        sendConnectRequest();
        return;
      }

      if (step === 'connect') {
        const parsed = parseSocks5ConnectReply(rxBuf);
        if (parsed.status === 'incomplete') {
          return;
        }
        if (parsed.status === 'rep_error') {
          fail('target_unreachable_via_proxy', `SOCKS5 连接目标失败 (rep=${parsed.rep})`);
          return;
        }
        if (parsed.status === 'protocol_error') {
          fail('proxy_protocol_error', `SOCKS5 响应协议或地址类型异常 (atyp=${parsed.atyp})`);
          return;
        }
        const extra = rxBuf.subarray(parsed.replyLen);
        settled = true;
        tcp.off('message');
        tcp.off('close');
        tcp.off('error');
        onReady(tcp, extra);
      }
    };

    tcp.on('message', (info: socket.SocketMessageInfo) => {
      rxBuf = concatUint8(rxBuf, new Uint8Array(toGenuineArrayBuffer(info.message)));
      processRx();
    });
    tcp.on('close', () => {
      setTimeout(() => fail('proxy_unreachable', 'SOCKS5 代理在握手阶段断开'), 25);
    });
    tcp.on('error', (err: BusinessError) => fail('proxy_unreachable', `SOCKS5 代理连接失败 (${err?.code ?? ''})`));

    resolveProxyHostForSocket(spec.host).then((resolved: ResolvedSocketEndpoint) => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      return tcp.connect({
        address: { address: resolved.address, port: spec.port, family: resolved.family },
        timeout: this.upstreamHandshakeTimeoutMs
      });
    }).then(() => {
      if (settled) {
        closeSocket();
        return Promise.resolve();
      }
      const greeting = hasAuth ? new Uint8Array([0x05, 0x02, 0x00, 0x02]) : new Uint8Array([0x05, 0x01, 0x00]);
      return tcp.send({ data: sliceToArrayBuffer(greeting) });
    }).catch((err: BusinessError) => {
      fail('proxy_unreachable', `无法连接 SOCKS5 代理 (${err?.code ?? ''})`);
    });
    return cancel;
  }
}
