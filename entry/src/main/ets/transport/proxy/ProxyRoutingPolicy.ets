import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HostStore, PersistedProxyState } from '../../storage/HostStore';
import {
  defaultNetworkProxyConfig,
  EndpointScope,
  isProxyConfigUsable,
  isValidProxyHost,
  NetworkProxyConfig,
  normalizeProxyHost,
  parseIpv4Bytes,
  parseIpv6Bytes,
  ResolvedProxyConfig
} from './ProxyConfig';
import { ProxyCredentialStore } from './ProxyCredentialStore';

export { parseIpv4Bytes, parseIpv6Bytes };

export interface ProxyPersistenceDriver {
  getConfig: () => NetworkProxyConfig;
  setConfig: (config: NetworkProxyConfig) => Promise<void>;
  clearConfig: () => Promise<void>;
  savePassword: (version: number, password: string) => Promise<void>;
  loadPassword: (version: number) => Promise<string>;
  removePasswordVersion: (version: number) => Promise<void>;
  clearPasswordCache: () => void;
  getPendingRemoveVersions?: () => number[];
  setPendingRemoveVersions?: (versions: number[]) => Promise<void>;
  getState?: () => PersistedProxyState;
  commitState?: (state: PersistedProxyState) => Promise<void>;
}

function createDefaultPersistenceDriver(): ProxyPersistenceDriver {
  return {
    getConfig: () => HostStore.getInstance().getNetworkProxyConfig(),
    setConfig: (config: NetworkProxyConfig) => HostStore.getInstance().setNetworkProxyConfig(config),
    clearConfig: () => HostStore.getInstance().clearNetworkProxyConfig(),
    savePassword: (version: number, password: string) => ProxyCredentialStore.getInstance().savePassword(version, password),
    loadPassword: (version: number) => ProxyCredentialStore.getInstance().loadPassword(version),
    removePasswordVersion: (version: number) => ProxyCredentialStore.getInstance().removeVersion(version),
    clearPasswordCache: () => ProxyCredentialStore.getInstance().clearMemoryCache(),
    getPendingRemoveVersions: () => HostStore.getInstance().getPendingProxyRemoveVersions(),
    setPendingRemoveVersions: (versions: number[]) => HostStore.getInstance().setPendingProxyRemoveVersions(versions),
    getState: () => HostStore.getInstance().getNetworkProxyState(),
    commitState: (state: PersistedProxyState) => HostStore.getInstance().commitNetworkProxyState(state)
  };
}

const TAG = 'ProxyRouting';
const PREFERENCE_TTL_MS = 30 * 60 * 1000;

export interface ParsedEndpointTarget {
  scheme: string;
  host: string;
  port: number;
}

interface NetworkPreferenceEntry {
  preferProxy: boolean;
  updatedAt: number;
}

export type ProxyConfigChangeListener = (prev: NetworkProxyConfig, next: NetworkProxyConfig) => void;
export type ProxyRoutingStateListener = (reason: string) => void;

export function isIpv6Literal(host: string): boolean {
  const clean = host.trim().replace(/^\[/, '').replace(/\]$/, '');
  return clean.includes(':');
}

export function extractEndpointTarget(rawUrl: string): ParsedEndpointTarget | null {
  const trimmed = rawUrl.trim();
  const match = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#]+)/.exec(trimmed);
  if (!match) {
    return null;
  }
  const scheme = match[1].toLowerCase();
  let authority = match[2];
  const atIdx = authority.lastIndexOf('@');
  if (atIdx >= 0) {
    authority = authority.slice(atIdx + 1);
  }
  let host = '';
  let port = 0;
  const ipv6Match = /^\[([^\]]+)\](?::(\d+))?$/.exec(authority);
  if (ipv6Match) {
    host = ipv6Match[1].trim();
    port = ipv6Match[2] ? parseInt(ipv6Match[2], 10) : 0;
  } else {
    const colonIdx = authority.lastIndexOf(':');
    if (colonIdx > 0 && authority.indexOf(':') === colonIdx) {
      host = authority.slice(0, colonIdx).trim();
      port = parseInt(authority.slice(colonIdx + 1), 10);
    } else {
      host = authority.trim();
    }
  }
  if (host.length === 0) {
    return null;
  }
  if (!Number.isFinite(port) || port <= 0) {
    if (scheme === 'https' || scheme === 'wss') {
      port = 443;
    } else if (scheme === 'http' || scheme === 'ws') {
      port = 80;
    }
  }
  return { scheme, host, port };
}

function isPrivateIpv4Octets(a: number, b: number): boolean {
  if (a === 127) {
    return true; // 127.0.0.0/8 loopback
  }
  if (a === 10) {
    return true; // 10.0.0.0/8 RFC1918
  }
  if (a === 172 && b >= 16 && b <= 31) {
    return true; // 172.16.0.0/12 RFC1918
  }
  if (a === 192 && b === 168) {
    return true; // 192.168.0.0/16 RFC1918
  }
  if (a === 100 && b >= 64 && b <= 127) {
    return true; // 100.64.0.0/10 Tailscale / CGNAT
  }
  if (a === 169 && b === 254) {
    return true; // 169.254.0.0/16 link-local
  }
  if (a === 0) {
    return true;
  }
  return false;
}

function isPrivateIpv4(host: string): boolean {
  const bytes = parseIpv4Bytes(host);
  if (!bytes) {
    return false;
  }
  return isPrivateIpv4Octets(bytes[0], bytes[1]);
}

function isPrivateIpv6(host: string): boolean {
  const bytes = parseIpv6Bytes(host);
  if (!bytes) {
    return false;
  }
  // Check :: (unspecified) and ::1 (loopback), including expanded forms like 0:0:0:0:0:0:0:1
  let first15Zero = true;
  for (let i = 0; i < 15; i++) {
    if (bytes[i] !== 0) {
      first15Zero = false;
      break;
    }
  }
  if (first15Zero && (bytes[15] === 0 || bytes[15] === 1)) {
    return true;
  }
  // Check IPv4-mapped IPv6 ::ffff:0:0/96 (both dotted ::ffff:172.16.2.3 and hex ::ffff:c0a8:101)
  let isV4Mapped = true;
  for (let i = 0; i < 10; i++) {
    if (bytes[i] !== 0) {
      isV4Mapped = false;
      break;
    }
  }
  if (isV4Mapped && bytes[10] === 0xff && bytes[11] === 0xff) {
    return isPrivateIpv4Octets(bytes[12], bytes[13]);
  }
  // ULA fc00::/7
  if ((bytes[0] & 0xfe) === 0xfc) {
    return true;
  }
  // Link-local fe80::/10
  if (bytes[0] === 0xfe && (bytes[1] & 0xc0) === 0x80) {
    return true;
  }
  return false;
}

function matchesBypassRule(host: string, rule: string): boolean {
  const cleanRule = rule.trim().toLowerCase().replace(/\.+$/, '');
  if (cleanRule.length === 0) {
    return false;
  }
  if (cleanRule.startsWith('*.')) {
    const suffix = cleanRule.slice(1); // '.example.com'
    return host === cleanRule.slice(2) || host.endsWith(suffix);
  }
  return host === cleanRule || host.endsWith(`.${cleanRule}`);
}

export function classifyHostScope(hostRaw: string, extraBypassHosts: string[] = []): EndpointScope {
  const unwrapped = hostRaw.trim().toLowerCase().replace(/^\[/, '').replace(/\]$/, '');
  // Normalize FQDN trailing dots (e.g. "mac-studio.local." -> "mac-studio.local")
  const clean = unwrapped.includes(':') ? unwrapped : unwrapped.replace(/\.+$/, '');
  if (clean.length === 0) {
    return 'private';
  }
  if (clean === 'localhost' || clean.endsWith('.localhost')) {
    return 'private';
  }
  if (isPrivateIpv4(clean) || isPrivateIpv6(clean)) {
    return 'private';
  }
  if (
    clean.endsWith('.local') ||
    clean.endsWith('.lan') ||
    clean.endsWith('.home.arpa') ||
    clean.endsWith('.internal') ||
    clean.endsWith('.invalid') ||
    clean.endsWith('.ts.net')
  ) {
    return 'private';
  }
  // Single-label hostnames (no dot and not an IP literal) are LAN / MagicDNS short names
  if (!clean.includes('.') && !clean.includes(':')) {
    return 'private';
  }
  for (let i = 0; i < extraBypassHosts.length; i++) {
    if (matchesBypassRule(clean, extraBypassHosts[i])) {
      return 'private';
    }
  }
  return 'public';
}

export function classifyEndpointScope(urlOrHost: string, extraBypassHosts: string[] = []): EndpointScope {
  const parsed = extractEndpointTarget(urlOrHost);
  if (parsed) {
    return classifyHostScope(parsed.host, extraBypassHosts);
  }
  return classifyHostScope(urlOrHost, extraBypassHosts);
}

/**
 * Central manager for network proxy configuration, transactional credential save,
 * network-fingerprint preference cache, and config-change notifications.
 */
export class ProxyRoutingPolicy {
  private static instance: ProxyRoutingPolicy | null = null;
  private networkFingerprint: string = 'default';
  private netConn: connection.NetConnection | null = null;
  private preferenceCache: Map<string, NetworkPreferenceEntry> = new Map();
  private listeners: Set<ProxyConfigChangeListener> = new Set();
  private routingStateListeners: Set<ProxyRoutingStateListener> = new Set();
  private configEpoch: number = 0;
  private lastIssuedCredentialVersion: number = 0;
  private configOpChain: Promise<void> = Promise.resolve();
  private committedConfig: NetworkProxyConfig | null = null;
  private pendingRemoveVersions: Set<number> = new Set();
  private pendingVersionsHydrated: boolean = false;
  private preferenceTtlMs: number = PREFERENCE_TTL_MS;
  private preferenceExpiryTimerId: number = -1;
  private notifiedProxyPreferredActive: boolean = false;
  private persistence: ProxyPersistenceDriver = createDefaultPersistenceDriver();
  private healthNotice: string = '';

  static getInstance(): ProxyRoutingPolicy {
    if (!ProxyRoutingPolicy.instance) {
      ProxyRoutingPolicy.instance = new ProxyRoutingPolicy();
    }
    return ProxyRoutingPolicy.instance;
  }

  startNetworkMonitoring(): void {
    if (this.netConn) {
      return;
    }
    try {
      const nc = connection.createNetConnection();
      this.netConn = nc;
      nc.register(() => {});
      nc.on('netAvailable', (handle: connection.NetHandle) => {
        this.updateFingerprintFromHandle(handle);
      });
      nc.on('netCapabilitiesChange', (data: connection.NetCapabilityInfo) => {
        const bearers = data.netCap?.bearerTypes?.join(',') ?? '';
        const nextFp = `${data.netHandle.netId}:${bearers}`;
        if (nextFp !== this.networkFingerprint) {
          this.networkFingerprint = nextFp;
          this.clearPreferenceCache('network_capabilities_changed');
        }
      });
      nc.on('netLost', () => {
        this.networkFingerprint = `lost_${Date.now()}`;
        this.clearPreferenceCache('network_lost');
      });
      connection.getDefaultNet()
        .then((handle: connection.NetHandle) => {
          this.updateFingerprintFromHandle(handle);
        })
        .catch(() => {});
    } catch (e) {
      hilog.warn(0xFF00, TAG, 'Network monitoring unavailable: %{public}s', (e as Error).message);
    }
  }

  private updateFingerprintFromHandle(handle: connection.NetHandle): void {
    connection.getNetCapabilities(handle)
      .then((cap: connection.NetCapabilities) => {
        const bearers = cap.bearerTypes ? cap.bearerTypes.join(',') : '';
        const nextFp = `${handle.netId}:${bearers}`;
        if (nextFp !== this.networkFingerprint) {
          this.networkFingerprint = nextFp;
          this.clearPreferenceCache('default_net_changed');
        }
      })
      .catch(() => {
        const nextFp = `${handle.netId}`;
        if (nextFp !== this.networkFingerprint) {
          this.networkFingerprint = nextFp;
          this.clearPreferenceCache('default_net_id_changed');
        }
      });
  }

  addConfigListener(listener: ProxyConfigChangeListener): void {
    this.listeners.add(listener);
  }

  removeConfigListener(listener: ProxyConfigChangeListener): void {
    this.listeners.delete(listener);
  }

  addRoutingStateListener(listener: ProxyRoutingStateListener): void {
    this.routingStateListeners.add(listener);
  }

  removeRoutingStateListener(listener: ProxyRoutingStateListener): void {
    this.routingStateListeners.delete(listener);
  }

  private notifyRoutingStateListeners(reason: string): void {
    this.routingStateListeners.forEach((fn: ProxyRoutingStateListener) => {
      try {
        fn(reason);
      } catch (e) {
        hilog.warn(0xFF00, TAG, 'Routing state listener error: %{public}s', (e as Error).message);
      }
    });
  }

  configureForTest(driver: ProxyPersistenceDriver | null, preferenceTtlMs: number = PREFERENCE_TTL_MS): void {
    this.persistence = driver ?? createDefaultPersistenceDriver();
    this.preferenceTtlMs = Math.max(20, preferenceTtlMs);
    this.configOpChain = Promise.resolve();
    this.committedConfig = null;
    this.pendingRemoveVersions.clear();
    this.pendingVersionsHydrated = false;
    this.notifiedProxyPreferredActive = false;
    this.clearPreferenceExpiryTimer();
    this.preferenceCache.clear();
  }

  private ensurePendingVersionsHydrated(): void {
    if (this.pendingVersionsHydrated) {
      return;
    }
    this.pendingVersionsHydrated = true;
    try {
      const persisted = this.persistence.getState
        ? this.persistence.getState().pendingRemoveVersions
        : (this.persistence.getPendingRemoveVersions ? this.persistence.getPendingRemoveVersions() : []);
      for (let i = 0; i < persisted.length; i++) {
        if (persisted[i] > 0) {
          this.pendingRemoveVersions.add(persisted[i]);
        }
      }
    } catch {
      // ignore if backing store is not initialized yet
    }
  }

  private pendingVersionsArray(): number[] {
    const list: number[] = [];
    this.pendingRemoveVersions.forEach((v: number) => {
      if (v > 0 && !list.includes(v)) {
        list.push(v);
      }
    });
    return list;
  }

  private async commitAtomicState(
    nextConfig: NetworkProxyConfig,
    nextPending: number[],
    isClear: boolean,
    walOnly: boolean = false
  ): Promise<void> {
    const cleanedPending: number[] = [];
    for (let i = 0; i < nextPending.length; i++) {
      const v = nextPending[i];
      if (v > 0 && !cleanedPending.includes(v)) {
        cleanedPending.push(v);
      }
    }
    if (this.persistence.commitState) {
      await this.persistence.commitState({
        config: this.cloneConfig(nextConfig),
        pendingRemoveVersions: cleanedPending
      });
      return;
    }
    // Fallback for test drivers without commitState: durably write pending versions FIRST
    // (never swallowing errors) so a crash after config write still remembers old credentials.
    if (this.persistence.setPendingRemoveVersions) {
      await this.persistence.setPendingRemoveVersions(cleanedPending);
    }
    if (walOnly) {
      return;
    }
    if (isClear) {
      await this.persistence.clearConfig();
    } else {
      await this.persistence.setConfig(nextConfig);
    }
  }

  private async persistPostCleanupShrink(activeConfig: NetworkProxyConfig): Promise<void> {
    const list = this.pendingVersionsArray();
    try {
      if (this.persistence.commitState) {
        await this.persistence.commitState({
          config: this.cloneConfig(activeConfig),
          pendingRemoveVersions: list
        });
      } else if (this.persistence.setPendingRemoveVersions) {
        await this.persistence.setPendingRemoveVersions(list);
      }
    } catch (e) {
      // Already deleted in AssetStore; next startup retry will see NOT_FOUND (24000002) and shrink cleanly.
      hilog.warn(0xFF00, TAG, 'Deferred shrink of cleaned pending versions: %{public}s', (e as Error).message);
    }
  }

  getPendingRemoveVersions(): number[] {
    this.ensurePendingVersionsHydrated();
    return this.pendingVersionsArray();
  }

  retryPendingCredentialCleanups(): Promise<void> {
    return this.enqueueConfigMutation<void>(async () => {
      this.ensurePendingVersionsHydrated();
      const activeCfg = this.getConfig();
      await this.drainPendingCredentialRemovals(activeCfg);
    });
  }

  getConfigEpoch(): number {
    return this.configEpoch;
  }

  private cloneConfig(cfg: NetworkProxyConfig): NetworkProxyConfig {
    return {
      enabled: cfg.enabled,
      protocol: cfg.protocol,
      host: cfg.host,
      port: cfg.port,
      username: cfg.username,
      hasPassword: cfg.hasPassword,
      credentialVersion: cfg.credentialVersion,
      routingMode: cfg.routingMode,
      bypassHosts: cfg.bypassHosts.slice()
    };
  }

  getConfig(): NetworkProxyConfig {
    if (this.committedConfig !== null) {
      return this.cloneConfig(this.committedConfig);
    }
    const loaded = this.persistence.getState ? this.persistence.getState().config : this.persistence.getConfig();
    this.committedConfig = this.cloneConfig(loaded);
    return this.cloneConfig(loaded);
  }

  private async drainPendingCredentialRemovals(activeConfig: NetworkProxyConfig): Promise<Error | null> {
    this.ensurePendingVersionsHydrated();
    const keepVersion = activeConfig.credentialVersion;
    let firstErr: Error | null = null;
    const versions: number[] = [];
    this.pendingRemoveVersions.forEach((v: number) => {
      if (v > 0 && v !== keepVersion) {
        versions.push(v);
      }
    });
    let changed = false;
    for (let i = 0; i < versions.length; i++) {
      const v = versions[i];
      try {
        await this.persistence.removePasswordVersion(v);
        this.pendingRemoveVersions.delete(v);
        changed = true;
      } catch (e) {
        if (!firstErr) {
          firstErr = e as Error;
        }
      }
    }
    if (changed) {
      await this.persistPostCleanupShrink(activeConfig);
    }
    return firstErr;
  }

  async resolveActiveConfig(): Promise<ResolvedProxyConfig> {
    const cfg = this.getConfig();
    let password = '';
    if (cfg.hasPassword && cfg.credentialVersion > 0) {
      password = await this.persistence.loadPassword(cfg.credentialVersion);
    }
    return {
      enabled: cfg.enabled,
      protocol: cfg.protocol,
      host: cfg.host,
      port: cfg.port,
      username: cfg.username,
      password,
      credentialVersion: cfg.credentialVersion,
      routingMode: cfg.routingMode,
      bypassHosts: cfg.bypassHosts.slice()
    };
  }

  private allocateCredentialVersion(prevVersion: number): number {
    const floor = Math.max(this.lastIssuedCredentialVersion, prevVersion, 0);
    const candidate = Math.max(floor + 1, Date.now());
    this.lastIssuedCredentialVersion = candidate;
    return candidate;
  }

  private enqueueConfigMutation<T>(fn: () => Promise<T>): Promise<T> {
    const run = this.configOpChain.then(fn, fn);
    this.configOpChain = run.then(
      () => {},
      () => {}
    );
    return run;
  }

  private publishCommittedState(
    prev: NetworkProxyConfig,
    next: NetworkProxyConfig,
    nextPending: number[],
    cacheReason: string
  ): void {
    this.committedConfig = this.cloneConfig(next);
    this.pendingRemoveVersions.clear();
    for (let i = 0; i < nextPending.length; i++) {
      if (nextPending[i] > 0) {
        this.pendingRemoveVersions.add(nextPending[i]);
      }
    }
    this.configEpoch += 1;
    this.healthNotice = '';
    this.clearPreferenceCache(cacheReason);
    this.notifyConfigListeners(prev, next);
  }

  /**
   * Crash-safe transactional & serialized persistence for proxy configuration & AssetStore password:
   * - Disable intent (!nextDraft.enabled): evaluated first inside serialized queue against latest
   *   committed config. If already disabled, no-op returning committed copy. If enabled, clones
   *   committed config with enabled=false only (preserving host/port/username/hasPassword/
   *   credentialVersion/routingMode/bypassHosts and pendingRemoveVersions), skips credential ops,
   *   commits atomically once, and publishes.
   * - Enable intent (nextDraft.enabled):
   *   1. WAL prepare (when writing a new password): atomically persist {prevConfig, pending ∪ {nextVersion}}
   *      BEFORE writing AssetStore so a crash before commit cleans up nextVersion on restart.
   *   2. Write new uniquely versioned password to AssetStore.
   *   3. Single atomic commit: persist {nextConfig, (pending ∪ {prevVersion}) \ {nextVersion}} in ONE
   *      Preferences flush so a crash immediately after commit already has prevVersion on disk for cleanup.
   *   4. Synchronously publish committedConfig & increment configEpoch before cleaning up old credentials.
   *   5. Drain pending credential removals from AssetStore and shrink persisted pending list.
   */
  saveConfig(nextDraft: NetworkProxyConfig, newPassword: string): Promise<NetworkProxyConfig> {
    return this.enqueueConfigMutation<NetworkProxyConfig>(async () => {
      this.ensurePendingVersionsHydrated();
      const prev = this.getConfig();
      const basePending = this.pendingVersionsArray();

      if (!nextDraft.enabled) {
        if (!prev.enabled) {
          return this.cloneConfig(prev);
        }
        const disabledCopy = this.cloneConfig(prev);
        disabledCopy.enabled = false;
        try {
          await this.commitAtomicState(disabledCopy, basePending, false);
        } catch (e) {
          if (!this.persistence.commitState) {
            await this.persistPostCleanupShrink(prev);
          }
          throw e as Error;
        }
        this.publishCommittedState(prev, disabledCopy, basePending, 'proxy_config_saved');
        return this.cloneConfig(disabledCopy);
      }

      const normalizedHost = normalizeProxyHost(nextDraft.host);
      if (normalizedHost.length > 0 && !isValidProxyHost(normalizedHost)) {
        throw new Error('代理服务器地址格式无效，禁止保存包含协议或凭据的字符串');
      }
      const hasPass = newPassword.length > 0;
      const nextVersion = hasPass ? this.allocateCredentialVersion(prev.credentialVersion) : 0;

      const toSave: NetworkProxyConfig = {
        enabled: true,
        protocol: nextDraft.protocol,
        host: normalizedHost,
        port: nextDraft.port,
        username: nextDraft.username.trim(),
        hasPassword: hasPass,
        credentialVersion: nextVersion,
        routingMode: nextDraft.routingMode,
        bypassHosts: nextDraft.bypassHosts.slice()
      };

      if (hasPass) {
        // WAL prepare: record nextVersion as pending orphan BEFORE writing to AssetStore
        const walPending = basePending.slice();
        if (!walPending.includes(nextVersion)) {
          walPending.push(nextVersion);
        }
        await this.commitAtomicState(prev, walPending, false, true);
        this.pendingRemoveVersions.add(nextVersion);

        try {
          await this.persistence.savePassword(nextVersion, newPassword);
        } catch (e) {
          this.pendingRemoveVersions.delete(nextVersion);
          await this.persistPostCleanupShrink(prev);
          throw e as Error;
        }
      }

      // Single atomic commit: nextConfig + old credential version queued for removal in the SAME write
      const committedPending = basePending.filter((v: number) => v !== nextVersion);
      if (prev.credentialVersion > 0 && prev.credentialVersion !== nextVersion && !committedPending.includes(prev.credentialVersion)) {
        committedPending.push(prev.credentialVersion);
      }

      try {
        await this.commitAtomicState(toSave, committedPending, false);
      } catch (e) {
        if (hasPass) {
          // nextVersion is the uncommitted orphan; prev.credentialVersion remains active
          this.pendingRemoveVersions.add(nextVersion);
          if (prev.credentialVersion > 0) {
            this.pendingRemoveVersions.delete(prev.credentialVersion);
          }
          try {
            await this.persistence.removePasswordVersion(nextVersion);
            this.pendingRemoveVersions.delete(nextVersion);
            await this.persistPostCleanupShrink(prev);
          } catch {
            // Rollback removal also failed; ensure disk pending list tracks nextVersion (and not active prev)
            await this.persistPostCleanupShrink(prev);
          }
        } else if (!this.persistence.commitState) {
          if (prev.credentialVersion > 0) {
            this.pendingRemoveVersions.delete(prev.credentialVersion);
          }
          await this.persistPostCleanupShrink(prev);
        }
        throw e as Error;
      }

      // Publish committed snapshot & configEpoch synchronously right after atomic commit
      this.publishCommittedState(prev, toSave, committedPending, 'proxy_config_saved');

      const cleanupErr = await this.drainPendingCredentialRemovals(toSave);
      if (cleanupErr) {
        hilog.warn(0xFF00, TAG, 'Saved proxy config, but old credential cleanup deferred: %{public}s', cleanupErr.message);
      }
      return toSave;
    });
  }

  clearConfig(): Promise<NetworkProxyConfig> {
    return this.enqueueConfigMutation<NetworkProxyConfig>(async () => {
      this.ensurePendingVersionsHydrated();
      const prev = this.getConfig();
      const empty = defaultNetworkProxyConfig();
      const nextPending = this.pendingVersionsArray();
      if (prev.credentialVersion > 0 && !nextPending.includes(prev.credentialVersion)) {
        nextPending.push(prev.credentialVersion);
      }

      // Single atomic commit: clear config + durably queue prev.credentialVersion for removal together
      try {
        await this.commitAtomicState(empty, nextPending, true);
      } catch (e) {
        if (!this.persistence.commitState) {
          await this.persistPostCleanupShrink(prev);
        }
        throw e as Error;
      }
      this.persistence.clearPasswordCache();

      this.publishCommittedState(prev, empty, nextPending, 'proxy_config_cleared');

      const removeErr = await this.drainPendingCredentialRemovals(empty);
      if (removeErr) {
        throw new Error(`已关闭代理配置，但安全凭据删除未完成，请重试清除 (${removeErr.message})`);
      }
      return empty;
    });
  }

  private notifyConfigListeners(prev: NetworkProxyConfig, next: NetworkProxyConfig): void {
    this.listeners.forEach((fn: ProxyConfigChangeListener) => {
      try {
        fn(prev, next);
      } catch (e) {
        hilog.warn(0xFF00, TAG, 'Config listener error: %{public}s', (e as Error).message);
      }
    });
  }

  private clearPreferenceExpiryTimer(): void {
    if (this.preferenceExpiryTimerId >= 0) {
      clearTimeout(this.preferenceExpiryTimerId);
      this.preferenceExpiryTimerId = -1;
    }
  }

  private schedulePreferenceExpiryTimer(): void {
    this.clearPreferenceExpiryTimer();
    const now = Date.now();
    let earliestRemainingMs = -1;
    const prefix = `${this.networkFingerprint}:`;
    this.preferenceCache.forEach((entry: NetworkPreferenceEntry, key: string) => {
      if (!key.startsWith(prefix) || !entry.preferProxy) {
        return;
      }
      const rem = this.preferenceTtlMs - (now - entry.updatedAt);
      if (earliestRemainingMs < 0 || rem < earliestRemainingMs) {
        earliestRemainingMs = rem;
      }
    });
    if (earliestRemainingMs < 0) {
      return;
    }
    const delayMs = Math.max(5, earliestRemainingMs + 5);
    this.preferenceExpiryTimerId = setTimeout(() => {
      this.preferenceExpiryTimerId = -1;
      this.sweepExpiredPreferences();
    }, delayMs);
  }

  private computeActiveProxyPreferredOnCurrentNetwork(now: number): boolean {
    const cfg = this.getConfig();
    if (!isProxyConfigUsable(cfg)) {
      return false;
    }
    if (cfg.routingMode === 'always-relay') {
      return true;
    }
    let found = false;
    this.preferenceCache.forEach((entry: NetworkPreferenceEntry, key: string) => {
      if (key.startsWith(`${this.networkFingerprint}:`) && entry.preferProxy && now - entry.updatedAt < this.preferenceTtlMs) {
        found = true;
      }
    });
    return found;
  }

  private sweepExpiredPreferences(): void {
    const now = Date.now();
    const expiredKeys: string[] = [];
    this.preferenceCache.forEach((entry: NetworkPreferenceEntry, key: string) => {
      if (now - entry.updatedAt >= this.preferenceTtlMs) {
        expiredKeys.push(key);
      }
    });
    for (let i = 0; i < expiredKeys.length; i++) {
      this.preferenceCache.delete(expiredKeys[i]);
    }
    const stillPreferred = this.computeActiveProxyPreferredOnCurrentNetwork(now);
    if (this.notifiedProxyPreferredActive && !stillPreferred) {
      this.notifiedProxyPreferredActive = false;
      this.clearPreferenceExpiryTimer();
      this.notifyRoutingStateListeners('preference_expired');
    } else if (stillPreferred) {
      this.schedulePreferenceExpiryTimer();
    } else {
      this.clearPreferenceExpiryTimer();
    }
  }

  isProxyPreferredForTarget(targetKey: string): boolean {
    const cfg = this.getConfig();
    if (!isProxyConfigUsable(cfg)) {
      return false;
    }
    if (cfg.routingMode === 'always-relay') {
      return true;
    }
    const key = `${this.networkFingerprint}:${targetKey}`;
    const entry = this.preferenceCache.get(key);
    if (!entry) {
      return false;
    }
    if (Date.now() - entry.updatedAt >= this.preferenceTtlMs) {
      // Delegate all expiry cleanup to sweepExpiredPreferences() so ArkWeb is always notified
      this.sweepExpiredPreferences();
      return false;
    }
    return entry.preferProxy;
  }

  recordTargetOutcome(targetKey: string, viaProxy: boolean): void {
    const prevAny = this.hasAnyProxyPreferredOnCurrentNetwork();
    const key = `${this.networkFingerprint}:${targetKey}`;
    this.preferenceCache.set(key, {
      preferProxy: viaProxy,
      updatedAt: Date.now()
    });
    const nextAny = this.computeActiveProxyPreferredOnCurrentNetwork(Date.now());
    this.notifiedProxyPreferredActive = nextAny;
    this.schedulePreferenceExpiryTimer();
    if (prevAny !== nextAny) {
      this.notifyRoutingStateListeners(viaProxy ? 'target_prefers_proxy' : 'target_prefers_direct');
    }
  }

  hasAnyProxyPreferredOnCurrentNetwork(): boolean {
    const now = Date.now();
    let hasExpired = false;
    this.preferenceCache.forEach((entry: NetworkPreferenceEntry) => {
      if (now - entry.updatedAt >= this.preferenceTtlMs) {
        hasExpired = true;
      }
    });
    if (hasExpired) {
      this.sweepExpiredPreferences();
    }
    return this.computeActiveProxyPreferredOnCurrentNetwork(now);
  }

  clearPreferenceCache(reason: string): void {
    this.clearPreferenceExpiryTimer();
    this.notifiedProxyPreferredActive = false;
    const hadEntries = this.preferenceCache.size > 0;
    if (hadEntries) {
      hilog.info(0xFF00, TAG, 'Cleared proxy preference cache (%{public}s)', reason);
      this.preferenceCache.clear();
    }
    if (hadEntries || reason.startsWith('network_') || reason.startsWith('default_net')) {
      this.notifyRoutingStateListeners(reason);
    }
  }

  setHealthNotice(notice: string): void {
    this.healthNotice = notice;
  }

  getHealthNotice(): string {
    return this.healthNotice;
  }
}
