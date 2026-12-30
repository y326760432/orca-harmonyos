export type ProxyProtocol = 'http' | 'https' | 'socks5';
export type ProxyRoutingMode = 'smart' | 'always-relay';
export type EndpointScope = 'private' | 'public';

export type ProxyErrorCode =
  | 'proxy_unreachable'
  | 'proxy_auth_failed'
  | 'proxy_protocol_error'
  | 'target_unreachable_via_proxy'
  | 'credential_rejected'
  | 'direct_network_unreachable';

export interface NetworkProxyConfig {
  enabled: boolean;
  protocol: ProxyProtocol;
  host: string;
  port: number;
  username: string;
  hasPassword: boolean;
  credentialVersion: number;
  routingMode: ProxyRoutingMode;
  bypassHosts: string[];
}

export interface ResolvedProxyConfig {
  enabled: boolean;
  protocol: ProxyProtocol;
  host: string;
  port: number;
  username: string;
  password: string;
  credentialVersion: number;
  routingMode: ProxyRoutingMode;
  bypassHosts: string[];
}

export interface ParsedProxyUri {
  protocol?: ProxyProtocol;
  host: string;
  port?: number;
  username: string;
  password: string;
}

export interface ProxyUriParseResult {
  status: 'not-uri' | 'ok' | 'invalid';
  parsed?: ParsedProxyUri;
  error?: string;
}

export class ProxyError extends Error {
  readonly code: ProxyErrorCode;

  constructor(code: ProxyErrorCode, message: string) {
    super(message);
    this.name = 'ProxyError';
    this.code = code;
  }
}

export function defaultNetworkProxyConfig(): NetworkProxyConfig {
  return {
    enabled: false,
    protocol: 'socks5',
    host: '',
    port: 0,
    username: '',
    hasPassword: false,
    credentialVersion: 0,
    routingMode: 'smart',
    bypassHosts: []
  };
}

export function parseIpv4Bytes(host: string): Uint8Array | null {
  const parts = host.trim().split('.');
  if (parts.length !== 4) {
    return null;
  }
  const out = new Uint8Array(4);
  for (let i = 0; i < 4; i++) {
    if (!/^\d+$/.test(parts[i])) {
      return null;
    }
    const n = parseInt(parts[i], 10);
    if (n < 0 || n > 255) {
      return null;
    }
    out[i] = n;
  }
  return out;
}

export function parseIpv6Bytes(hostRaw: string): Uint8Array | null {
  let host = hostRaw.trim().toLowerCase().replace(/^\[/, '').replace(/\]$/, '');
  const zoneIdx = host.indexOf('%');
  if (zoneIdx >= 0) {
    const zone = host.slice(zoneIdx + 1);
    if (zone.length === 0 || !/^[a-zA-Z0-9._-]+$/.test(zone)) {
      return null;
    }
    host = host.slice(0, zoneIdx);
  }
  if (!host.includes(':')) {
    return null;
  }

  // Handle IPv4-embedded IPv6 tail such as ::ffff:172.16.2.3
  let ipv4Tail: Uint8Array | null = null;
  if (host.includes('.')) {
    const lastColon = host.lastIndexOf(':');
    if (lastColon < 0) {
      return null;
    }
    ipv4Tail = parseIpv4Bytes(host.slice(lastColon + 1));
    if (!ipv4Tail) {
      return null;
    }
    const hiHex = ((ipv4Tail[0] << 8) | ipv4Tail[1]).toString(16);
    const loHex = ((ipv4Tail[2] << 8) | ipv4Tail[3]).toString(16);
    host = `${host.slice(0, lastColon)}:${hiHex}:${loHex}`;
  }

  const halves = host.split('::');
  if (halves.length > 2) {
    return null;
  }
  const left = halves[0].length > 0 ? halves[0].split(':') : [];
  const right = halves.length === 2 && halves[1].length > 0 ? halves[1].split(':') : [];
  const missing = 8 - (left.length + right.length);
  // Per RFC 4291, '::' must compress at least one 16-bit zero group (missing >= 1)
  if ((halves.length === 1 && missing !== 0) || (halves.length === 2 && missing <= 0)) {
    return null;
  }
  const groups: number[] = [];
  for (let i = 0; i < left.length; i++) {
    if (!/^[0-9a-f]{1,4}$/.test(left[i])) {
      return null;
    }
    groups.push(parseInt(left[i], 16));
  }
  for (let i = 0; i < missing; i++) {
    groups.push(0);
  }
  for (let i = 0; i < right.length; i++) {
    if (!/^[0-9a-f]{1,4}$/.test(right[i])) {
      return null;
    }
    groups.push(parseInt(right[i], 16));
  }
  if (groups.length !== 8) {
    return null;
  }
  const out = new Uint8Array(16);
  for (let i = 0; i < 8; i++) {
    out[i * 2] = (groups[i] >> 8) & 0xff;
    out[i * 2 + 1] = groups[i] & 0xff;
  }
  return out;
}

export function normalizeProxyHost(hostRaw: string): string {
  const trimmed = hostRaw.trim();
  if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
    const inner = trimmed.slice(1, trimmed.length - 1).trim();
    if (parseIpv6Bytes(inner) !== null) {
      return inner;
    }
  }
  return trimmed;
}

export function sanitizeNetworkProxyConfig(raw: Object | null | undefined): NetworkProxyConfig {
  const base = defaultNetworkProxyConfig();
  if (!raw || typeof raw !== 'object') {
    return base;
  }
  const obj = raw as Record<string, Object>;
  const proto = String(obj['protocol'] ?? '').toLowerCase();
  if (proto === 'http' || proto === 'https' || proto === 'socks5') {
    base.protocol = proto;
  }
  base.enabled = obj['enabled'] === true;
  if (typeof obj['host'] === 'string') {
    const normalized = normalizeProxyHost(obj['host'] as string);
    base.host = isValidProxyHost(normalized) ? normalized : '';
  }
  if (typeof obj['port'] === 'number' && Number.isInteger(obj['port'] as number)) {
    const p = obj['port'] as number;
    if (p >= 0 && p <= 65535) {
      base.port = p;
    }
  }
  if (typeof obj['username'] === 'string') {
    base.username = (obj['username'] as string).trim();
  }
  base.hasPassword = obj['hasPassword'] === true;
  if (typeof obj['credentialVersion'] === 'number' && Number.isFinite(obj['credentialVersion'] as number)) {
    base.credentialVersion = Math.max(0, Math.floor(obj['credentialVersion'] as number));
  }
  const mode = String(obj['routingMode'] ?? '');
  if (mode === 'smart' || mode === 'always-relay') {
    base.routingMode = mode;
  }
  if (Array.isArray(obj['bypassHosts'])) {
    const list: string[] = [];
    const arr = obj['bypassHosts'] as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (typeof arr[i] === 'string') {
        const cleaned = (arr[i] as string).trim().toLowerCase();
        if (cleaned.length > 0) {
          list.push(cleaned);
        }
      }
    }
    base.bypassHosts = list;
  }
  return base;
}

export function formatProxySummary(cfg: NetworkProxyConfig): string {
  if (!cfg.enabled || cfg.host.trim().length === 0 || cfg.port <= 0) {
    return '未开启';
  }
  const proto = cfg.protocol.toUpperCase();
  return cfg.routingMode === 'smart' ? `智能 · ${proto}` : `始终走代理 · ${proto}`;
}

export function proxyHostKey(protocol: ProxyProtocol, host: string, port: number | string): string {
  return `${protocol}|${normalizeProxyHost(host).toLowerCase()}|${String(port).trim()}`;
}

export function looksLikeProxyUri(raw: string): boolean {
  const trimmed = raw.trim();
  if (trimmed.length === 0) {
    return false;
  }
  if (trimmed.includes('://') || trimmed.includes('@') || trimmed.includes('/')) {
    return true;
  }
  if (/^\[[^\]]+\]:.*$/.test(trimmed)) {
    return true;
  }
  const firstColon = trimmed.indexOf(':');
  if (firstColon > 0 && trimmed.lastIndexOf(':') === firstColon) {
    return true;
  }
  return false;
}

export function isValidProxyHost(hostRaw: string): boolean {
  const trimmed = hostRaw.trim();
  if (trimmed.length === 0) {
    return false;
  }
  if (/[\s\u0000-\u001f]/.test(trimmed)) {
    return false;
  }
  // Never allow URI schemes, credentials, paths, queries, or fragments in persisted host
  if (trimmed.includes('://') || /[@/?#\\]/.test(trimmed)) {
    return false;
  }
  const hadBrackets = trimmed.startsWith('[') && trimmed.endsWith(']');
  const unwrapped = hadBrackets ? trimmed.slice(1, trimmed.length - 1).trim() : trimmed;
  if (unwrapped.length === 0 || unwrapped.includes('[') || unwrapped.includes(']')) {
    return false;
  }
  if (hadBrackets) {
    return parseIpv6Bytes(unwrapped) !== null;
  }
  if (unwrapped.includes(':')) {
    // Must be a strictly valid IPv6 literal (rejects '1:2:3', '2001:::', 'b.test:8080', etc.)
    return parseIpv6Bytes(unwrapped) !== null;
  }
  if (unwrapped.includes('..')) {
    return false;
  }
  return /^[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?\.?$/.test(unwrapped);
}

export function utf8ByteLength(text: string): number {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code <= 0x7f) {
      bytes += 1;
    } else if (code <= 0x7ff) {
      bytes += 2;
    } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        bytes += 4;
        i += 1;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

export function validateProxyInput(
  enabled: boolean,
  host: string,
  portText: string,
  username: string,
  password: string,
  protocol?: ProxyProtocol
): string {
  const cleanHost = host.trim();
  if (!enabled) {
    if (cleanHost.length > 0 && !isValidProxyHost(cleanHost)) {
      return '代理服务器地址格式无效，不能包含协议前缀、账号密码或路径。';
    }
    return '';
  }
  if (cleanHost.length === 0) {
    return '请输入代理服务器地址（域名或 IP）。';
  }
  if (/[\s\u0000-\u001f]/.test(cleanHost)) {
    return '代理服务器地址不能包含空格或控制字符。';
  }
  if (looksLikeProxyUri(cleanHost)) {
    const uriRes = parseProxyUriDetailed(cleanHost);
    if (uriRes.status === 'invalid') {
      return uriRes.error || '代理链接格式无效，请检查协议、地址与端口（1–65535）。';
    }
    return '代理服务器地址请填写纯域名或 IP，或点击粘贴完整代理链接。';
  }
  if (!isValidProxyHost(cleanHost)) {
    return '代理服务器地址格式无效，请输入有效的域名、IPv4 或 IPv6 地址。';
  }
  const cleanPort = portText.trim();
  if (!/^\d+$/.test(cleanPort)) {
    return '请输入 1–65535 之间的有效端口。';
  }
  const portNum = parseInt(cleanPort, 10);
  if (!Number.isFinite(portNum) || portNum < 1 || portNum > 65535) {
    return '端口范围需在 1–65535 之间。';
  }
  const hasUser = username.trim().length > 0;
  const hasPass = password.length > 0;
  if (hasUser !== hasPass) {
    return '用户名与密码需同时填写，或同时留空。';
  }
  if (hasUser && protocol === 'socks5') {
    if (utf8ByteLength(username.trim()) > 255) {
      return 'SOCKS5 用户名过长（UTF-8 编码不能超过 255 字节）。';
    }
    if (utf8ByteLength(password) > 255) {
      return 'SOCKS5 密码过长（UTF-8 编码不能超过 255 字节）。';
    }
  }
  return '';
}

function safeDecode(text: string): string {
  try {
    return decodeURIComponent(text);
  } catch {
    return text;
  }
}

export function parseProxyUriDetailed(raw: string): ProxyUriParseResult {
  const trimmed = raw.trim();
  if (trimmed.length === 0) {
    return { status: 'not-uri' };
  }

  let protocol: ProxyProtocol | undefined = undefined;
  let body = trimmed;
  let isComposite = false;

  const anySchemeMatch = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/(.*)$/.exec(trimmed);
  if (anySchemeMatch) {
    isComposite = true;
    const rawProto = anySchemeMatch[1].toLowerCase();
    if (rawProto === 'http' || rawProto === 'https' || rawProto === 'socks5' || rawProto === 'socks5h') {
      protocol = rawProto === 'socks5h' ? 'socks5' : (rawProto as ProxyProtocol);
    } else {
      return { status: 'invalid', error: '不支持的代理协议，仅支持 HTTP、HTTPS 或 SOCKS5。' };
    }
    const rest = anySchemeMatch[2];
    const slashIdx = rest.indexOf('/');
    body = slashIdx >= 0 ? rest.slice(0, slashIdx) : rest;
  } else if (looksLikeProxyUri(trimmed)) {
    isComposite = true;
    const slashIdx = trimmed.indexOf('/');
    body = slashIdx >= 0 ? trimmed.slice(0, slashIdx) : trimmed;
  } else {
    return { status: 'not-uri' };
  }

  if (body.length === 0) {
    return { status: 'invalid', error: '代理链接缺少服务器地址。' };
  }

  let username = '';
  let password = '';
  let hostPort = body;
  const atIdx = body.lastIndexOf('@');
  if (atIdx >= 0) {
    const cred = body.slice(0, atIdx);
    hostPort = body.slice(atIdx + 1);
    const colonIdx = cred.indexOf(':');
    if (colonIdx >= 0) {
      username = safeDecode(cred.slice(0, colonIdx));
      password = safeDecode(cred.slice(colonIdx + 1));
    } else {
      username = safeDecode(cred);
    }
  }

  if (hostPort.length === 0) {
    return { status: 'invalid', error: '代理链接缺少服务器地址。' };
  }

  let host = '';
  let port: number | undefined = undefined;
  if (hostPort.startsWith('[')) {
    const ipv6Match = /^\[([^\]]+)\](?::(.*))?$/.exec(hostPort);
    if (!ipv6Match) {
      return { status: 'invalid', error: '代理链接中的 IPv6 地址格式无效。' };
    }
    host = ipv6Match[1].trim();
    if (ipv6Match[2] !== undefined) {
      const portStr = ipv6Match[2].trim();
      if (!/^\d+$/.test(portStr)) {
        return { status: 'invalid', error: '代理链接中的端口格式无效，需为 1–65535 的数字。' };
      }
      const p = parseInt(portStr, 10);
      if (p < 1 || p > 65535) {
        return { status: 'invalid', error: '代理链接中的端口超出有效范围（1–65535）。' };
      }
      port = p;
    }
  } else {
    const firstColon = hostPort.indexOf(':');
    const lastColon = hostPort.lastIndexOf(':');
    if (firstColon >= 0 && firstColon === lastColon) {
      host = hostPort.slice(0, lastColon).trim();
      const portStr = hostPort.slice(lastColon + 1).trim();
      if (!/^\d+$/.test(portStr)) {
        return { status: 'invalid', error: '代理链接中的端口格式无效，需为 1–65535 的数字。' };
      }
      const p = parseInt(portStr, 10);
      if (p < 1 || p > 65535) {
        return { status: 'invalid', error: '代理链接中的端口超出有效范围（1–65535）。' };
      }
      port = p;
    } else {
      host = hostPort.trim();
    }
  }

  if (!isValidProxyHost(host)) {
    return {
      status: isComposite ? 'invalid' : 'not-uri',
      error: '代理链接中的服务器地址格式无效。'
    };
  }

  return {
    status: 'ok',
    parsed: {
      protocol,
      host,
      port,
      username,
      password
    }
  };
}

export function parseProxyUri(raw: string): ParsedProxyUri | null {
  const res = parseProxyUriDetailed(raw);
  return res.status === 'ok' && res.parsed ? res.parsed : null;
}

export function isProxyConfigUsable(cfg: NetworkProxyConfig | ResolvedProxyConfig): boolean {
  return cfg.enabled && isValidProxyHost(cfg.host) && cfg.port >= 1 && cfg.port <= 65535;
}

/**
 * Tracks one-time Relay pairing invite tokens already submitted over the network so neither
 * QR recovery nor repeated clicks on manual "Connect Host" re-submit a consumed invite token.
 */
export class PairingInviteGuard {
  private readonly submittedTokens: Set<string> = new Set();

  markSubmitted(inviteToken: string | undefined): void {
    const clean = (inviteToken ?? '').trim();
    if (clean.length > 0) {
      this.submittedTokens.add(clean);
    }
  }

  isSubmitted(inviteToken: string | undefined): boolean {
    const clean = (inviteToken ?? '').trim();
    if (clean.length === 0) {
      return false;
    }
    return this.submittedTokens.has(clean);
  }

  clear(): void {
    this.submittedTokens.clear();
  }
}

export interface ProxySettingsFormDraft {
  enabledProxy: boolean;
  protocol: ProxyProtocol;
  hostInput: string;
  portInput: string;
  usernameInput: string;
  passwordInput: string;
  routingMode: ProxyRoutingMode;
  savedBypassHosts: string[];
  hasSavedConfig: boolean;
  savedHostKey: string;
  passwordBoundHostKey: string;
  passwordClearedByHostChange: boolean;
  validationError: string;
}

export interface ProxyClipboardApplyResult {
  outcome: 'empty' | 'ok' | 'not-uri' | 'invalid';
  next: ProxySettingsFormDraft;
  invalidateTestResult: boolean;
}

export interface ProxyClearFailureRecoveryResult {
  next: ProxySettingsFormDraft;
  invalidateTestResult: boolean;
}

function applyPasswordGuardOnDraft(draft: ProxySettingsFormDraft): void {
  const ownerKey = draft.passwordBoundHostKey.length > 0 ? draft.passwordBoundHostKey : draft.savedHostKey;
  if (
    ownerKey.length > 0 &&
    draft.passwordInput.length > 0 &&
    proxyHostKey(draft.protocol, draft.hostInput, draft.portInput) !== ownerKey
  ) {
    draft.passwordInput = '';
    draft.passwordBoundHostKey = '';
    draft.passwordClearedByHostChange = true;
  }
}

export function applyClipboardProxyText(
  current: ProxySettingsFormDraft,
  rawText: string
): ProxyClipboardApplyResult {
  const text = rawText.trim();
  const next: ProxySettingsFormDraft = {
    enabledProxy: current.enabledProxy,
    protocol: current.protocol,
    hostInput: current.hostInput,
    portInput: current.portInput,
    usernameInput: current.usernameInput,
    passwordInput: current.passwordInput,
    routingMode: current.routingMode,
    savedBypassHosts: current.savedBypassHosts.slice(),
    hasSavedConfig: current.hasSavedConfig,
    savedHostKey: current.savedHostKey,
    passwordBoundHostKey: current.passwordBoundHostKey,
    passwordClearedByHostChange: current.passwordClearedByHostChange,
    validationError: current.validationError
  };
  if (text.length === 0) {
    return { outcome: 'empty', next, invalidateTestResult: false };
  }
  const res = parseProxyUriDetailed(text);
  if (res.status === 'not-uri') {
    next.hostInput = text;
    applyPasswordGuardOnDraft(next);
    next.validationError = '';
    return { outcome: 'not-uri', next, invalidateTestResult: true };
  }
  if (res.status === 'invalid' || !res.parsed) {
    next.validationError = res.error || '代理链接格式无效，请检查协议、地址与端口（1–65535）。';
    return { outcome: 'invalid', next, invalidateTestResult: true };
  }
  const parsed = res.parsed;
  const prevKey = proxyHostKey(next.protocol, next.hostInput, next.portInput);
  const prevHostLower = next.hostInput.trim().toLowerCase();
  const hasExplicitCred = parsed.username.length > 0 || parsed.password.length > 0;
  if (parsed.protocol) {
    next.protocol = parsed.protocol;
  }
  next.hostInput = parsed.host;
  if (parsed.port !== undefined) {
    next.portInput = String(parsed.port);
  } else if (parsed.host.trim().toLowerCase() !== prevHostLower) {
    next.portInput = '';
  }
  if (hasExplicitCred) {
    next.usernameInput = parsed.username;
    next.passwordInput = parsed.password;
    next.passwordBoundHostKey = parsed.password.length > 0
      ? proxyHostKey(next.protocol, next.hostInput, next.portInput)
      : '';
    next.passwordClearedByHostChange = false;
  } else {
    const nextKey = proxyHostKey(next.protocol, next.hostInput, next.portInput);
    if (next.passwordInput.length > 0 && (nextKey !== prevKey || (next.savedHostKey.length > 0 && nextKey !== next.savedHostKey))) {
      next.passwordInput = '';
      next.passwordBoundHostKey = '';
      next.passwordClearedByHostChange = true;
    } else {
      applyPasswordGuardOnDraft(next);
    }
  }
  next.validationError = '';
  return { outcome: 'ok', next, invalidateTestResult: true };
}

export function buildRecoveredProxyFormAfterClearFailure(
  committed: ResolvedProxyConfig,
  pendingLeft: boolean,
  errorMessage: string
): ProxyClearFailureRecoveryResult {
  const portInput = committed.port > 0 ? String(committed.port) : '';
  const hasCommittedHostOrEnabled = committed.host.length > 0 || committed.enabled;
  const savedHostKey = hasCommittedHostOrEnabled
    ? proxyHostKey(committed.protocol, committed.host, portInput)
    : '';
  const validationError = (!committed.enabled && committed.host.length === 0 && pendingLeft)
    ? (errorMessage || '已关闭代理配置，但安全凭据删除未完成，请重试清除。')
    : '清除代理配置失败，当前代理配置未变更，请重试。';
  return {
    invalidateTestResult: true,
    next: {
      enabledProxy: committed.enabled,
      protocol: committed.protocol,
      hostInput: committed.host,
      portInput,
      usernameInput: committed.username,
      passwordInput: committed.password,
      routingMode: committed.routingMode,
      savedBypassHosts: committed.bypassHosts.slice(),
      hasSavedConfig: hasCommittedHostOrEnabled || pendingLeft,
      savedHostKey,
      passwordBoundHostKey: committed.password.length > 0 ? savedHostKey : '',
      passwordClearedByHostChange: false,
      validationError
    }
  };
}

export type ProxyPageLoadPhase = 'loading' | 'ready' | 'cred-error' | 'config-error';

export interface ProxyPageCapabilities {
  canToggleSwitch: boolean;
  canEditForm: boolean;
  canRunTest: boolean;
  canSave: boolean;
  canClear: boolean;
  allowAutoTest: boolean;
}

export function evaluateProxyPageLoadPhase(
  cfg: NetworkProxyConfig | null,
  loadedPassword: string | null,
  loadError: boolean
): ProxyPageLoadPhase {
  if (!cfg) {
    return 'config-error';
  }
  if (cfg.hasPassword) {
    if (loadError || loadedPassword === null || loadedPassword.length === 0) {
      return 'cred-error';
    }
  } else if (loadError) {
    return 'config-error';
  }
  return 'ready';
}

export function computeProxyPageCapabilities(
  loadPhase: ProxyPageLoadPhase,
  committedWasEnabled: boolean,
  enabledProxy: boolean,
  hasSavedConfig: boolean,
  busy: boolean
): ProxyPageCapabilities {
  if (busy || loadPhase === 'loading' || loadPhase === 'config-error') {
    return {
      canToggleSwitch: false,
      canEditForm: false,
      canRunTest: false,
      canSave: false,
      canClear: false,
      allowAutoTest: false
    };
  }
  if (loadPhase === 'cred-error') {
    return {
      canToggleSwitch: committedWasEnabled,
      canEditForm: false,
      canRunTest: false,
      canSave: committedWasEnabled && !enabledProxy,
      canClear: hasSavedConfig,
      allowAutoTest: false
    };
  }
  return {
    canToggleSwitch: true,
    canEditForm: enabledProxy,
    canRunTest: enabledProxy,
    canSave: true,
    canClear: hasSavedConfig,
    allowAutoTest: enabledProxy
  };
}

export function describeProxyError(code: ProxyErrorCode): string {
  if (code === 'proxy_unreachable') {
    return '无法连接到代理服务器，请检查地址、端口或当前网络。';
  }
  if (code === 'proxy_auth_failed') {
    return '代理身份验证失败，请检查用户名与密码。';
  }
  if (code === 'proxy_protocol_error') {
    return '代理协议握手失败，请确认协议类型（HTTP / HTTPS / SOCKS5）是否正确。';
  }
  if (code === 'target_unreachable_via_proxy') {
    return '代理服务器已连通，但目标中继仍不可达或超时。';
  }
  if (code === 'credential_rejected') {
    return '主机或中继拒绝了当前凭据，请重新扫码配对。';
  }
  return '无法连接到主机，请检查网络或配置网络代理。';
}
