import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';

const TAG = 'ProxyCredStore';
const DEFAULT_ALIAS_PREFIX = 'horca_net_proxy_pwd_v';
const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');

/**
 * Stores proxy password securely inside HarmonyOS AssetStoreKit, isolated from
 * HostStore Preferences. Supports versioned aliases for transactional save/rollback.
 */
export class ProxyCredentialStore {
  private static instance: ProxyCredentialStore | null = null;
  private readonly aliasPrefix: string;
  private cachedVersion: number = -1;
  private cachedPassword: string = '';

  constructor(aliasPrefix: string = DEFAULT_ALIAS_PREFIX) {
    this.aliasPrefix = aliasPrefix;
  }

  static getInstance(): ProxyCredentialStore {
    if (!ProxyCredentialStore.instance) {
      ProxyCredentialStore.instance = new ProxyCredentialStore();
    }
    return ProxyCredentialStore.instance;
  }

  private encodeAlias(version: number): Uint8Array {
    return textEncoder.encodeInto(`${this.aliasPrefix}${version}`);
  }

  async savePassword(version: number, password: string): Promise<void> {
    if (version <= 0 || password.length === 0) {
      return;
    }
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.ALIAS, this.encodeAlias(version));
    attr.set(asset.Tag.SECRET, textEncoder.encodeInto(password));
    attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try {
      await asset.add(attr);
      this.cachedVersion = version;
      this.cachedPassword = password;
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0xFF00, TAG, 'AssetStore add failed: code=%{public}d', err?.code ?? -1);
      throw new Error(`保存代理凭据失败 (${err?.code ?? 'unknown'})`);
    }
  }

  async loadPassword(version: number): Promise<string> {
    if (version <= 0) {
      return '';
    }
    if (this.cachedVersion === version) {
      return this.cachedPassword;
    }
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, this.encodeAlias(version));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const list = await asset.query(query);
      if (list && list.length > 0) {
        const raw = list[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
        if (raw && raw.byteLength > 0) {
          const decoded = textDecoder.decodeToString(raw);
          this.cachedVersion = version;
          this.cachedPassword = decoded;
          return decoded;
        }
      }
      return '';
    } catch (e) {
      const err = e as BusinessError;
      if (err?.code === 24000002) {
        // NOT_FOUND
        return '';
      }
      hilog.warn(0xFF00, TAG, 'AssetStore query failed: code=%{public}d', err?.code ?? -1);
      return '';
    }
  }

  async removeVersion(version: number): Promise<void> {
    if (version <= 0) {
      return;
    }
    if (this.cachedVersion === version) {
      this.cachedVersion = -1;
      this.cachedPassword = '';
    }
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, this.encodeAlias(version));
    try {
      await asset.remove(query);
    } catch (e) {
      const err = e as BusinessError;
      if (err?.code === 24000002) {
        // NOT_FOUND: credential is already absent
        return;
      }
      hilog.error(0xFF00, TAG, 'AssetStore remove failed: code=%{public}d', err?.code ?? -1);
      throw new Error(`删除代理凭据失败 (${err?.code ?? 'unknown'})`);
    }
  }

  clearMemoryCache(): void {
    this.cachedVersion = -1;
    this.cachedPassword = '';
  }
}
