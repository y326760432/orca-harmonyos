import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { isProxyConfigUsable, NetworkProxyConfig, normalizeProxyHost } from './ProxyConfig';
import { classifyEndpointScope, isIpv6Literal, ProxyRoutingPolicy } from './ProxyRoutingPolicy';

const TAG = 'ArkWebProxy';

export type ArkWebProxyState = 'disabled' | 'applying' | 'ready' | 'removing' | 'failed' | 'remove-failed';

export interface ArkWebProxyControllerDriver {
  applyOverride: (rule: string, bypassRules: string[], onDone: () => void) => void;
  removeOverride: (onDone: () => void) => void;
}

export const ARKWEB_STATIC_BYPASS_RULES: string[] = [
  'localhost',
  '*.localhost',
  '127.0.0.1',
  '127.0.0.0/8',
  '[::1]',
  '::1/128',
  '10.0.0.0/8',
  '172.16.0.0/12',
  '192.168.0.0/16',
  '100.64.0.0/10',
  '169.254.0.0/16',
  'fc00::/7',
  'fe80::/10',
  '*.local',
  '*.lan',
  '*.home.arpa',
  '*.internal',
  '*.invalid',
  '*.ts.net'
];

const DEFAULT_APPLY_TIMEOUT_MS = 3000;

function createDefaultDriver(): ArkWebProxyControllerDriver {
  return {
    applyOverride: (rule: string, bypassRules: string[], onDone: () => void) => {
      const proxyConfig = new webview.ProxyConfig();
      proxyConfig.insertProxyRule(rule, webview.ProxySchemeFilter.MATCH_ALL_SCHEMES);
      proxyConfig.bypassHostnamesWithoutPeriod();
      for (let i = 0; i < bypassRules.length; i++) {
        proxyConfig.insertBypassRule(bypassRules[i]);
      }
      webview.ProxyController.applyProxyOverride(proxyConfig, onDone);
    },
    removeOverride: (onDone: () => void) => {
      webview.ProxyController.removeProxyOverride(onDone);
    }
  };
}

/**
 * Synchronizes ArkWeb global ProxyController with KoraDeck's NetworkProxyConfig.
 * - Tracks explicit state ('disabled' | 'applying' | 'ready' | 'failed').
 * - Custom proxy disabled: removes any override (system default).
 * - Smart mode: keeps ArkWeb on system default unless current network already confirmed proxy-preferred;
 *   automatically removes override when network changes clear preference cache.
 * - Always-relay mode: applies ProxyController rule for unauthenticated HTTP/HTTPS/SOCKS5 proxies;
 *   blocks unproxied public third-party loads via shouldBlockPublicWebRequest() whenever proxy requires
 *   credentials OR ProxyController override is not confirmed 'ready' (e.g. applying/failed/timed out).
 */
export class ArkWebProxyManager {
  private static instance: ArkWebProxyManager | null = null;
  private state: ArkWebProxyState = 'disabled';
  private appliedRuleKey: string = '';
  private syncGeneration: number = 0;
  private opChain: Promise<void> = Promise.resolve();
  private applyTimeoutMs: number = DEFAULT_APPLY_TIMEOUT_MS;
  private driver: ArkWebProxyControllerDriver = createDefaultDriver();

  static getInstance(): ArkWebProxyManager {
    if (!ArkWebProxyManager.instance) {
      ArkWebProxyManager.instance = new ArkWebProxyManager();
    }
    return ArkWebProxyManager.instance;
  }

  getState(): ArkWebProxyState {
    return this.state;
  }

  /**
   * Test hook for deterministic ArkWeb ProxyController timeout/failure verification.
   */
  configureForTest(driver: ArkWebProxyControllerDriver | null, timeoutMs: number = DEFAULT_APPLY_TIMEOUT_MS): void {
    this.driver = driver ?? createDefaultDriver();
    this.applyTimeoutMs = Math.max(50, timeoutMs);
    this.state = 'disabled';
    this.appliedRuleKey = '';
    this.syncGeneration += 1;
    this.opChain = Promise.resolve();
  }

  private buildRuleString(cfg: NetworkProxyConfig): string {
    const bareHost = normalizeProxyHost(cfg.host);
    const hostLiteral = isIpv6Literal(bareHost) ? `[${bareHost}]` : bareHost;
    return `${cfg.protocol}://${hostLiteral}:${cfg.port}`;
  }

  private buildBypassRules(cfg: NetworkProxyConfig): string[] {
    const rules = ARKWEB_STATIC_BYPASS_RULES.slice();
    for (let i = 0; i < cfg.bypassHosts.length; i++) {
      const item = cfg.bypassHosts[i].trim();
      if (item.length > 0 && !rules.includes(item)) {
        rules.push(item);
      }
    }
    return rules;
  }

  /**
   * True when user chose strict `always-relay` mode and the public URL cannot be guaranteed to go
   * through the configured proxy (either proxy requires authentication unsupported by ArkWeb
   * ProxyController, or the proxy override has not reached confirmed `ready` state).
   * Private/LAN/local virtual origins are never blocked.
   */
  shouldBlockPublicWebRequest(url: string, configOverride?: NetworkProxyConfig): boolean {
    const cfg = configOverride ?? ProxyRoutingPolicy.getInstance().getConfig();
    if (!isProxyConfigUsable(cfg) || cfg.routingMode !== 'always-relay') {
      return false;
    }
    if (classifyEndpointScope(url, cfg.bypassHosts) !== 'public') {
      return false;
    }
    const hasAuth = cfg.username.trim().length > 0 || cfg.hasPassword;
    if (hasAuth) {
      return true;
    }
    return this.state !== 'ready';
  }

  async syncFromPolicy(configOverride?: NetworkProxyConfig, smartProxyPreferredOverride?: boolean): Promise<ArkWebProxyState> {
    const policy = ProxyRoutingPolicy.getInstance();
    const cfg = configOverride ?? policy.getConfig();
    const smartPreferred = smartProxyPreferredOverride !== undefined
      ? smartProxyPreferredOverride
      : policy.hasAnyProxyPreferredOnCurrentNetwork();

    const hasAuth = cfg.username.trim().length > 0 || cfg.hasPassword;
    const shouldEnableOverride =
      isProxyConfigUsable(cfg) &&
      !hasAuth &&
      (cfg.routingMode === 'always-relay' || smartPreferred);

    if (!shouldEnableOverride) {
      if (this.state !== 'disabled' || this.appliedRuleKey.length > 0) {
        return this.removeOverride();
      }
      return this.state;
    }

    const rule = this.buildRuleString(cfg);
    const bypassRules = this.buildBypassRules(cfg);
    const key = `${rule}|${bypassRules.join(',')}`;
    if (this.state === 'ready' && this.appliedRuleKey === key) {
      return this.state;
    }

    const gen = ++this.syncGeneration;
    this.state = 'applying';
    this.appliedRuleKey = '';

    const run = this.opChain.then(async (): Promise<void> => {
      if (gen !== this.syncGeneration) {
        return;
      }
      try {
        const confirmed = await new Promise<boolean>((resolve) => {
          let done = false;
          const timer = setTimeout(() => {
            if (!done) {
              done = true;
              resolve(false);
            }
          }, this.applyTimeoutMs);
          try {
            this.driver.applyOverride(rule, bypassRules, () => {
              if (!done) {
                done = true;
                clearTimeout(timer);
                resolve(true);
              }
            });
          } catch {
            if (!done) {
              done = true;
              clearTimeout(timer);
              resolve(false);
            }
          }
        });

        if (gen !== this.syncGeneration) {
          return;
        }
        if (confirmed) {
          this.state = 'ready';
          this.appliedRuleKey = key;
          hilog.info(0xFF00, TAG, 'Applied ArkWeb proxy override: %{public}s', cfg.protocol);
        } else {
          this.state = 'failed';
          this.appliedRuleKey = '';
          hilog.warn(0xFF00, TAG, 'applyProxyOverride timed out or failed; strict mode will block public loads');
        }
      } catch (e) {
        if (gen === this.syncGeneration) {
          this.state = 'failed';
          this.appliedRuleKey = '';
        }
        hilog.warn(0xFF00, TAG, 'applyProxyOverride error: %{public}s', (e as Error).message);
      }
    });
    this.opChain = run.catch(() => {});
    await run;
    return this.state;
  }

  async removeOverride(): Promise<ArkWebProxyState> {
    const gen = ++this.syncGeneration;
    this.state = 'removing';
    this.appliedRuleKey = '';

    const run = this.opChain.then(async (): Promise<void> => {
      if (gen !== this.syncGeneration) {
        return;
      }
      try {
        const confirmed = await new Promise<boolean>((resolve) => {
          let done = false;
          const timer = setTimeout(() => {
            if (!done) {
              done = true;
              resolve(false);
            }
          }, this.applyTimeoutMs);
          try {
            this.driver.removeOverride(() => {
              if (!done) {
                done = true;
                clearTimeout(timer);
                resolve(true);
              }
            });
          } catch {
            if (!done) {
              done = true;
              clearTimeout(timer);
              resolve(false);
            }
          }
        });
        if (gen === this.syncGeneration) {
          if (confirmed) {
            this.state = 'disabled';
            this.appliedRuleKey = '';
            hilog.info(0xFF00, TAG, 'Removed ArkWeb proxy override');
          } else {
            this.state = 'remove-failed';
            hilog.warn(0xFF00, TAG, 'removeProxyOverride timed out or failed; will retry on next sync');
          }
        }
      } catch (e) {
        if (gen === this.syncGeneration) {
          this.state = 'remove-failed';
        }
        hilog.warn(0xFF00, TAG, 'removeProxyOverride error: %{public}s', (e as Error).message);
      }
    });
    this.opChain = run.catch(() => {});
    await run;
    return this.state;
  }
}
