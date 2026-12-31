import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import {
  defaultNetworkProxyConfig,
  isValidProxyHost,
  NetworkProxyConfig,
  normalizeProxyHost,
  sanitizeNetworkProxyConfig
} from '../transport/proxy/ProxyConfig';

export interface PairedHostRelayRecord {
  directorUrl: string;
  cellUrl: string;
  relayHostId: string;
  assignmentEpoch: number;
  resumeToken?: string;
  resumeExpiresAt?: number;
}

export interface PairedHostRecord {
  id: string;
  name: string;
  endpoint: string;
  publicKeyB64: string;
  deviceToken: string;
  deviceId?: string;
  devicePublicKeyB64?: string;
  deviceSecretKeyB64?: string;
  lastKnownMachineName?: string;
  lastKnownHostPlatform?: string;
  lastConnected: number;
  relay?: PairedHostRelayRecord;
}

export interface DeviceStoreWriteOp {
  key: string;
  value: string | null;
}

export interface PersistedProxyState {
  config: NetworkProxyConfig;
  pendingRemoveVersions: number[];
}

export type UsageDisplayMode = 'remaining' | 'used';

const PREFS_HOSTS_NAME = 'orca_hosts_store';
const PREFS_PROXY_NAME = 'orca_network_proxy_v1';
const PREFS_WEB_KV_NAME = 'orca_web_kv_store';
const PREFS_DEVICE_STORE_NAME = 'orca_device_store_v1';
const KEY_HOSTS_JSON = 'hosts_v1';
const KEY_COLOR_SCHEME = 'color_scheme';
const KEY_PREFER_NATIVE_UI = 'prefer_native_ui';
const KEY_NOTIFICATIONS_ENABLED = 'notifications_enabled';
const KEY_BG_KEEP_ALIVE_ENABLED = 'bg_keep_alive_enabled';
const KEY_SMART_GRIP_ENABLED = 'smart_grip_enabled';
const KEY_USAGE_DISPLAY_MODE = 'usage_display_mode';
const KEY_NETWORK_PROXY_JSON = 'network_proxy_v1';
const KEY_PROXY_PENDING_REMOVE_JSON = 'network_proxy_pending_remove_v1';
const KEY_NETWORK_PROXY_STATE_JSON = 'network_proxy_state_v1';

export class HostStore {
  private static instance: HostStore | null = null;
  private hostPrefs: preferences.Preferences | null = null;
  private proxyPrefs: preferences.Preferences | null = null;
  private kvPrefs: preferences.Preferences | null = null;
  private deviceStorePrefs: preferences.Preferences | null = null;
  private committedProxyState: PersistedProxyState | null = null;
  private proxyFlushHookForTest: (() => Promise<void>) | null = null;

  static getInstance(): HostStore {
    if (!HostStore.instance) {
      HostStore.instance = new HostStore();
    }
    return HostStore.instance;
  }

  async init(
    context: common.Context,
    hostPrefsName: string = PREFS_HOSTS_NAME,
    proxyPrefsName: string = PREFS_PROXY_NAME
  ): Promise<void> {
    if (!this.hostPrefs) {
      this.hostPrefs = await preferences.getPreferences(context, hostPrefsName);
    }
    if (!this.proxyPrefs) {
      this.proxyPrefs = await preferences.getPreferences(context, proxyPrefsName);
    }
    if (!this.kvPrefs) {
      this.kvPrefs = await preferences.getPreferences(context, PREFS_WEB_KV_NAME);
    }
    if (!this.deviceStorePrefs) {
      this.deviceStorePrefs = await preferences.getPreferences(context, PREFS_DEVICE_STORE_NAME);
    }
    await this.migrateLegacyProxyKeysIfNeeded();
  }

  static async createIsolatedForTest(
    context: common.Context,
    proxyPrefsName: string,
    hostPrefsName?: string
  ): Promise<HostStore> {
    const store = new HostStore();
    store.proxyPrefs = await preferences.getPreferences(context, proxyPrefsName);
    if (hostPrefsName && hostPrefsName.length > 0) {
      store.hostPrefs = await preferences.getPreferences(context, hostPrefsName);
    }
    return store;
  }

  private ensureHostPrefs(): preferences.Preferences {
    if (!this.hostPrefs) {
      throw new Error('HostStore not initialized');
    }
    return this.hostPrefs;
  }

  private ensureProxyPrefs(): preferences.Preferences {
    if (!this.proxyPrefs) {
      throw new Error('HostStore proxy prefs not initialized');
    }
    return this.proxyPrefs;
  }

  private ensureKvPrefs(): preferences.Preferences {
    if (!this.kvPrefs) {
      throw new Error('HostStore KV not initialized');
    }
    return this.kvPrefs;
  }

  getHosts(): PairedHostRecord[] {
    const prefs = this.ensureHostPrefs();
    const raw = prefs.getSync(KEY_HOSTS_JSON, '[]') as string;
    try {
      const parsed = JSON.parse(raw) as PairedHostRecord[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  getHostById(id: string): PairedHostRecord | null {
    const hosts = this.getHosts();
    for (let i = 0; i < hosts.length; i++) {
      if (hosts[i].id === id) {
        return hosts[i];
      }
    }
    return null;
  }

  async upsertHost(host: PairedHostRecord): Promise<void> {
    const hosts = this.getHosts();
    let found = false;
    for (let i = 0; i < hosts.length; i++) {
      if (hosts[i].id === host.id || hosts[i].publicKeyB64 === host.publicKeyB64) {
        hosts[i] = host;
        found = true;
        break;
      }
    }
    if (!found) {
      hosts.unshift(host);
    }
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_HOSTS_JSON, JSON.stringify(hosts));
    await prefs.flush();
  }

  async removeHost(id: string): Promise<void> {
    const hosts = this.getHosts().filter((h: PairedHostRecord) => h.id !== id);
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_HOSTS_JSON, JSON.stringify(hosts));
    await prefs.flush();
  }

  getColorScheme(fallback: 'dark' | 'light' = 'dark'): 'dark' | 'light' {
    const prefs = this.ensureHostPrefs();
    const v = prefs.getSync(KEY_COLOR_SCHEME, fallback) as string;
    return v === 'light' ? 'light' : 'dark';
  }

  async setColorScheme(scheme: 'dark' | 'light'): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_COLOR_SCHEME, scheme);
    await prefs.flush();
  }

  getPreferNativeUi(): boolean {
    const prefs = this.ensureHostPrefs();
    const v = prefs.getSync(KEY_PREFER_NATIVE_UI, 'native') as string;
    return v !== 'web';
  }

  async setPreferNativeUi(preferNative: boolean): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_PREFER_NATIVE_UI, preferNative ? 'native' : 'web');
    await prefs.flush();
  }

  getNotificationsEnabled(): boolean {
    if (!this.hostPrefs) {
      return true;
    }
    const v = this.hostPrefs.getSync(KEY_NOTIFICATIONS_ENABLED, '1') as string;
    return v !== '0';
  }

  async setNotificationsEnabled(enabled: boolean): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_NOTIFICATIONS_ENABLED, enabled ? '1' : '0');
    await prefs.flush();
  }

  getBackgroundKeepAliveEnabled(): boolean {
    if (!this.hostPrefs) {
      return true;
    }
    const v = this.hostPrefs.getSync(KEY_BG_KEEP_ALIVE_ENABLED, '1') as string;
    return v !== '0';
  }

  async setBackgroundKeepAliveEnabled(enabled: boolean): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_BG_KEEP_ALIVE_ENABLED, enabled ? '1' : '0');
    await prefs.flush();
  }

  getSmartGripEnabled(): boolean {
    if (!this.hostPrefs) {
      return true;
    }
    const v = this.hostPrefs.getSync(KEY_SMART_GRIP_ENABLED, '1') as string;
    return v !== '0';
  }

  async setSmartGripEnabled(enabled: boolean): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_SMART_GRIP_ENABLED, enabled ? '1' : '0');
    await prefs.flush();
  }

  getUsageDisplayMode(): UsageDisplayMode {
    if (!this.hostPrefs) {
      return 'remaining';
    }
    const v = this.hostPrefs.getSync(KEY_USAGE_DISPLAY_MODE, 'remaining') as string;
    return v === 'used' ? 'used' : 'remaining';
  }

  async setUsageDisplayMode(mode: UsageDisplayMode): Promise<void> {
    const prefs = this.ensureHostPrefs();
    prefs.putSync(KEY_USAGE_DISPLAY_MODE, mode);
    await prefs.flush();
  }

  setProxyFlushHookForTest(hook: (() => Promise<void>) | null): void {
    this.proxyFlushHookForTest = hook;
    this.committedProxyState = null;
  }

  private sanitizePendingVersions(versions: Object[] | number[] | undefined): number[] {
    if (!versions || !Array.isArray(versions)) {
      return [];
    }
    const out: number[] = [];
    for (let i = 0; i < versions.length; i++) {
      const n = Number(versions[i]);
      if (Number.isInteger(n) && n > 0 && !out.includes(n)) {
        out.push(n);
      }
    }
    return out;
  }

  private cloneProxyState(state: PersistedProxyState): PersistedProxyState {
    return {
      config: sanitizeNetworkProxyConfig(state.config as Object),
      pendingRemoveVersions: this.sanitizePendingVersions(state.pendingRemoveVersions)
    };
  }

  private readLegacyHostPrefsProxyState(): PersistedProxyState | null {
    if (!this.hostPrefs) {
      return null;
    }
    const hasLegacyCfg = this.hostPrefs.hasSync(KEY_NETWORK_PROXY_JSON);
    const hasLegacyPending = this.hostPrefs.hasSync(KEY_PROXY_PENDING_REMOVE_JSON);
    if (!hasLegacyCfg && !hasLegacyPending) {
      return null;
    }
    let cfg = defaultNetworkProxyConfig();
    if (hasLegacyCfg) {
      const rawCfg = this.hostPrefs.getSync(KEY_NETWORK_PROXY_JSON, '') as string;
      if (rawCfg.length > 0) {
        try {
          cfg = sanitizeNetworkProxyConfig(JSON.parse(rawCfg) as Object);
        } catch {
          cfg = defaultNetworkProxyConfig();
        }
      }
    }
    let pending: number[] = [];
    if (hasLegacyPending) {
      const rawPending = this.hostPrefs.getSync(KEY_PROXY_PENDING_REMOVE_JSON, '[]') as string;
      try {
        pending = this.sanitizePendingVersions(JSON.parse(rawPending) as Object[]);
      } catch {
        pending = [];
      }
    }
    return { config: cfg, pendingRemoveVersions: pending };
  }

  private tryParsePersistedProxyState(raw: string): PersistedProxyState | null {
    if (!raw || raw.length === 0) {
      return null;
    }
    try {
      const parsed = JSON.parse(raw) as Record<string, Object> | null;
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return null;
      }
      if (!Array.isArray(parsed.pendingRemoveVersions)) {
        return null;
      }
      const rawPending = parsed.pendingRemoveVersions as Object[];
      for (let i = 0; i < rawPending.length; i++) {
        const v = Number(rawPending[i]);
        if (!Number.isInteger(v) || v <= 0) {
          return null;
        }
      }
      const rawCfgVal = parsed.config;
      if (!rawCfgVal || typeof rawCfgVal !== 'object' || Array.isArray(rawCfgVal)) {
        return null;
      }
      const rawCfg = rawCfgVal as Record<string, Object>;
      if (typeof rawCfg.enabled !== 'boolean') {
        return null;
      }
      const proto = rawCfg.protocol;
      if (proto !== 'http' && proto !== 'https' && proto !== 'socks5') {
        return null;
      }
      if (typeof rawCfg.host !== 'string') {
        return null;
      }
      if (typeof rawCfg.port !== 'number' || !Number.isInteger(rawCfg.port) || rawCfg.port < 0 || rawCfg.port > 65535) {
        return null;
      }
      if (typeof rawCfg.username !== 'string') {
        return null;
      }
      if (typeof rawCfg.hasPassword !== 'boolean') {
        return null;
      }
      if (
        typeof rawCfg.credentialVersion !== 'number' ||
        !Number.isInteger(rawCfg.credentialVersion) ||
        rawCfg.credentialVersion < 0
      ) {
        return null;
      }
      const mode = rawCfg.routingMode;
      if (mode !== 'smart' && mode !== 'always-relay') {
        return null;
      }
      if (!Array.isArray(rawCfg.bypassHosts)) {
        return null;
      }
      const trimmedHost = (rawCfg.host as string).trim();
      if (trimmedHost.length > 0 && !isValidProxyHost(normalizeProxyHost(trimmedHost))) {
        return null;
      }
      if (rawCfg.enabled === true && (trimmedHost.length === 0 || (rawCfg.port as number) < 1)) {
        return null;
      }
      if (rawCfg.hasPassword === true && ((rawCfg.credentialVersion as number) <= 0 || (rawCfg.username as string).trim().length === 0)) {
        return null;
      }
      if (rawCfg.hasPassword === false && (rawCfg.credentialVersion as number) !== 0) {
        return null;
      }
      const cfg = sanitizeNetworkProxyConfig(rawCfgVal);
      const pending = this.sanitizePendingVersions(rawPending);
      return { config: cfg, pendingRemoveVersions: pending };
    } catch {
      return null;
    }
  }

  getNetworkProxyState(): PersistedProxyState {
    if (this.committedProxyState !== null) {
      return this.cloneProxyState(this.committedProxyState);
    }
    if (this.proxyPrefs && this.proxyPrefs.hasSync(KEY_NETWORK_PROXY_STATE_JSON)) {
      const raw = this.proxyPrefs.getSync(KEY_NETWORK_PROXY_STATE_JSON, '') as string;
      const loaded = this.tryParsePersistedProxyState(raw);
      if (loaded !== null) {
        this.committedProxyState = this.cloneProxyState(loaded);
        return this.cloneProxyState(loaded);
      }
      // Corrupted or empty new state record: fall back to valid legacy hostPrefs state if present
    }
    const legacy = this.readLegacyHostPrefsProxyState();
    if (legacy !== null) {
      this.committedProxyState = this.cloneProxyState(legacy);
      return this.cloneProxyState(legacy);
    }
    return { config: defaultNetworkProxyConfig(), pendingRemoveVersions: [] };
  }

  private async cleanupLegacyHostPrefsProxyKeys(): Promise<void> {
    if (!this.hostPrefs) {
      return;
    }
    const hasLegacyCfg = this.hostPrefs.hasSync(KEY_NETWORK_PROXY_JSON);
    const hasLegacyPending = this.hostPrefs.hasSync(KEY_PROXY_PENDING_REMOVE_JSON);
    if (!hasLegacyCfg && !hasLegacyPending) {
      return;
    }
    try {
      if (hasLegacyCfg) {
        this.hostPrefs.deleteSync(KEY_NETWORK_PROXY_JSON);
      }
      if (hasLegacyPending) {
        this.hostPrefs.deleteSync(KEY_PROXY_PENDING_REMOVE_JSON);
      }
      await this.hostPrefs.flush();
    } catch {
      // Idempotent best-effort cleanup; next startup or proxy commit retries deletion
    }
  }

  async migrateLegacyProxyKeysIfNeeded(): Promise<void> {
    if (!this.proxyPrefs || !this.hostPrefs) {
      return;
    }
    const hasLegacyCfg = this.hostPrefs.hasSync(KEY_NETWORK_PROXY_JSON);
    const hasLegacyPending = this.hostPrefs.hasSync(KEY_PROXY_PENDING_REMOVE_JSON);
    if (!hasLegacyCfg && !hasLegacyPending) {
      return;
    }
    if (this.proxyPrefs.hasSync(KEY_NETWORK_PROXY_STATE_JSON)) {
      const raw = this.proxyPrefs.getSync(KEY_NETWORK_PROXY_STATE_JSON, '') as string;
      const validNew = this.tryParsePersistedProxyState(raw);
      if (validNew !== null) {
        await this.cleanupLegacyHostPrefsProxyKeys();
        return;
      }
      // New proxyPrefs record is empty or corrupted: DO NOT delete legacy keys; repair from legacy instead
    }
    const legacy = this.readLegacyHostPrefsProxyState();
    if (legacy !== null) {
      try {
        await this.commitNetworkProxyState(legacy);
      } catch {
        // Leave legacy keys intact until commitNetworkProxyState succeeds
      }
    }
  }

  async commitNetworkProxyState(nextState: PersistedProxyState): Promise<void> {
    const normalizedHost = normalizeProxyHost(nextState.config.host ?? '');
    if (normalizedHost.length > 0 && !isValidProxyHost(normalizedHost)) {
      throw new Error('代理服务器地址包含非法字符或凭据，已阻止持久化');
    }
    const prefs = this.ensureProxyPrefs();
    const hadPrev = prefs.hasSync(KEY_NETWORK_PROXY_STATE_JSON);
    const prevRaw = hadPrev ? (prefs.getSync(KEY_NETWORK_PROXY_STATE_JSON, '') as string) : '';
    const prevCommitted = this.committedProxyState ?? this.getNetworkProxyState();
    // Pin committed snapshot to previous state until dedicated proxyPrefs.flush() succeeds
    this.committedProxyState = this.cloneProxyState(prevCommitted);

    const safeState: PersistedProxyState = {
      config: sanitizeNetworkProxyConfig(nextState.config as Object),
      pendingRemoveVersions: this.sanitizePendingVersions(nextState.pendingRemoveVersions)
    };
    prefs.putSync(KEY_NETWORK_PROXY_STATE_JSON, JSON.stringify(safeState));
    try {
      if (this.proxyFlushHookForTest !== null) {
        await this.proxyFlushHookForTest();
      }
      await prefs.flush();
      this.committedProxyState = this.cloneProxyState(safeState);
    } catch (e) {
      // Roll back in-memory proxyPrefs state if disk flush fails
      try {
        if (hadPrev) {
          prefs.putSync(KEY_NETWORK_PROXY_STATE_JSON, prevRaw);
        } else {
          prefs.deleteSync(KEY_NETWORK_PROXY_STATE_JSON);
        }
      } catch {
        // ignore rollback error
      }
      throw e as Error;
    }
    await this.cleanupLegacyHostPrefsProxyKeys();
  }

  getNetworkProxyConfig(): NetworkProxyConfig {
    return this.getNetworkProxyState().config;
  }

  async setNetworkProxyConfig(config: NetworkProxyConfig): Promise<void> {
    const current = this.getNetworkProxyState();
    await this.commitNetworkProxyState({
      config,
      pendingRemoveVersions: current.pendingRemoveVersions
    });
  }

  async clearNetworkProxyConfig(): Promise<void> {
    const current = this.getNetworkProxyState();
    await this.commitNetworkProxyState({
      config: defaultNetworkProxyConfig(),
      pendingRemoveVersions: current.pendingRemoveVersions
    });
  }

  getPendingProxyRemoveVersions(): number[] {
    return this.getNetworkProxyState().pendingRemoveVersions;
  }

  async setPendingProxyRemoveVersions(versions: number[]): Promise<void> {
    const current = this.getNetworkProxyState();
    await this.commitNetworkProxyState({
      config: current.config,
      pendingRemoveVersions: versions
    });
  }

  getWorkspaceSnapshotJson(hostId: string): string | null {
    if (!this.deviceStorePrefs || hostId.length === 0) {
      return null;
    }
    const key = `ws_snapshot_v1:${hostId}`;
    if (!this.deviceStorePrefs.hasSync(key)) {
      return null;
    }
    return this.deviceStorePrefs.getSync(key, '') as string;
  }

  async setWorkspaceSnapshotJson(hostId: string, json: string): Promise<void> {
    if (!this.deviceStorePrefs || hostId.length === 0) {
      return;
    }
    const key = `ws_snapshot_v1:${hostId}`;
    this.deviceStorePrefs.putSync(key, json);
    await this.deviceStorePrefs.flush();
  }

  getV2StateJson(key: string, requireStore: boolean = false): string | null {
    if (!this.deviceStorePrefs || key.length === 0) {
      if (requireStore) {
        throw new Error('本机存储尚未就绪');
      }
      return null;
    }
    const storageKey = `v2_state:${key}`;
    if (!this.deviceStorePrefs.hasSync(storageKey)) {
      return null;
    }
    return this.deviceStorePrefs.getSync(storageKey, '') as string;
  }

  async setV2StateJson(key: string, json: string): Promise<void> {
    const prefs = this.deviceStorePrefs;
    if (!prefs || key.length === 0) {
      throw new Error('本机存储尚未就绪');
    }
    const storageKey = `v2_state:${key}`;
    const previous = prefs.hasSync(storageKey) ? prefs.getSync(storageKey, '') as string : null;
    prefs.putSync(storageKey, json);
    try {
      await prefs.flush();
    } catch (err) {
      // A failed flush leaves putSync's value in the in-memory preference store.
      if (prefs.getSync(storageKey, '') === json) {
        if (previous === null) {
          prefs.deleteSync(storageKey);
        } else {
          prefs.putSync(storageKey, previous);
        }
        await prefs.flush().catch(() => {});
      }
      throw err as Error;
    }
  }

  // Web Shell KV storage (used by bridge init + native.storage.read + notify storage)
  getWebStorageValue(key: string): string | null {
    const prefs = this.ensureKvPrefs();
    if (!prefs.hasSync(key)) {
      return null;
    }
    const val = prefs.getSync(key, '') as string;
    return val;
  }

  async setWebStorageValue(key: string, value: string | null): Promise<void> {
    const prefs = this.ensureKvPrefs();
    if (value === null) {
      prefs.deleteSync(key);
    } else {
      prefs.putSync(key, value);
    }
    await prefs.flush();
  }

  // Device Store for native.store.rows (cache / draft tables scoped per host)
  readDeviceStoreRows(hostId: string, table: string, keys: string[]): Array<string | null> {
    const out: Array<string | null> = [];
    if (!this.deviceStorePrefs) {
      for (let i = 0; i < keys.length; i++) {
        out.push(null);
      }
      return out;
    }
    for (let i = 0; i < keys.length; i++) {
      const storageKey = `${hostId}:${table}:${keys[i]}`;
      if (this.deviceStorePrefs.hasSync(storageKey)) {
        out.push(this.deviceStorePrefs.getSync(storageKey, '') as string);
      } else {
        out.push(null);
      }
    }
    return out;
  }

  async writeDeviceStoreRows(hostId: string, table: string, ops: DeviceStoreWriteOp[]): Promise<void> {
    if (!this.deviceStorePrefs) {
      return;
    }
    for (let i = 0; i < ops.length; i++) {
      const storageKey = `${hostId}:${table}:${ops[i].key}`;
      if (ops[i].value === null) {
        this.deviceStorePrefs.deleteSync(storageKey);
      } else {
        this.deviceStorePrefs.putSync(storageKey, ops[i].value as string);
      }
    }
    await this.deviceStorePrefs.flush();
  }
}
