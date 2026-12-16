import { OrcaRpcClient, RpcResponse } from '../transport/rpc/OrcaRpcClient';

type UsageObject = Record<string, Object>;

export interface AgentUsageWindow {
  label: string;
  usedPercent: number;
  resetsAt: number;
}

export interface AgentUsageGroup {
  label: string;
  windows: AgentUsageWindow[];
}

export interface AgentUsageBalance {
  currency: string;
  amount: number;
}

interface AccountTarget {
  runtime: string;
  wslDistro: string | null;
}

interface AccountListParams {
  refreshUsage?: boolean;
  refreshProvider?: string;
}

interface AccountSelectParams {
  accountId: string | null;
  target?: AccountTarget;
  runningSessions?: string;
}

export interface AgentUsageAccount {
  id: string | null;
  label: string;
  current: boolean;
  selectable: boolean;
  target: AccountTarget;
  plan: string;
  message: string;
  groups: AgentUsageGroup[];
  balances: AgentUsageBalance[];
}

export interface AgentUsageProvider {
  id: string;
  name: string;
  switchScope: string;
  accounts: AgentUsageAccount[];
}

export interface AgentUsageSnapshot {
  capturedAt: number;
  providers: AgentUsageProvider[];
}

interface ProviderUsageSource {
  id: string;
  name: string;
  configuredBy: string[];
  accountLabel: string;
}

const READ_ONLY_PROVIDERS: ProviderUsageSource[] = [
  { id: 'deepseek', name: 'DeepSeek', configuredBy: ['deepseekApiKeyConfigured'], accountLabel: 'API 账号' },
  { id: 'copilot', name: 'GitHub Copilot', configuredBy: ['copilotAuthConfigured'], accountLabel: '已登录账号' },
  { id: 'gemini', name: 'Gemini', configuredBy: [], accountLabel: '已登录账号' },
  { id: 'opencodeGo', name: 'OpenCode Go', configuredBy: ['opencodeGoApiKeyConfigured'], accountLabel: '已登录账号' },
  { id: 'kimi', name: 'Kimi', configuredBy: [], accountLabel: '已登录账号' },
  { id: 'minimax', name: 'MiniMax', configuredBy: ['minimaxCookieConfigured', 'minimaxApiKeyConfigured'], accountLabel: '已配置账号' },
  { id: 'grok', name: 'Grok', configuredBy: ['grokAuthConfigured'], accountLabel: '已登录账号' },
  { id: 'cursor', name: 'Cursor', configuredBy: ['cursorAuthConfigured'], accountLabel: '已登录账号' },
  { id: 'zcode', name: 'ZCode', configuredBy: ['zcodePlanApiKeyConfigured'], accountLabel: '已配置账号' },
  { id: 'muse', name: 'Muse Code', configuredBy: [], accountLabel: '已登录账号' },
  { id: 'glmCodingPlan', name: 'GLM Coding Plan', configuredBy: ['glmCodingPlanApiKeyConfigured'], accountLabel: '已配置账号' }
];

function record(value: Object | null | undefined): UsageObject | null {
  return value !== null && value !== undefined && typeof value === 'object' && !Array.isArray(value)
    ? value as UsageObject : null;
}

function text(value: Object | null | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

function rows(value: Object | null | undefined): UsageObject[] {
  const result: UsageObject[] = [];
  if (Array.isArray(value)) {
    for (const item of value as Object[]) {
      const row = record(item);
      if (row) {
        result.push(row);
      }
    }
  }
  return result;
}

function readTarget(raw: UsageObject | null): AccountTarget {
  const distro = text(raw?.['wslDistro']);
  return { runtime: raw?.['runtime'] === 'wsl' ? 'wsl' : 'host', wslDistro: distro || null };
}

function accountTarget(account: UsageObject, fallback: AccountTarget): AccountTarget {
  const runtime = text(account['managedHomeRuntime']);
  if (runtime === 'wsl') {
    return { runtime, wslDistro: text(account['wslDistro']) || null };
  }
  return runtime === 'host' ? { runtime, wslDistro: null } : fallback;
}

function activeIdForTarget(roster: UsageObject, target: AccountTarget): string {
  const byRuntime = record(roster['activeAccountIdsByRuntime']);
  const selected = target.runtime === 'wsl' && target.wslDistro
    ? record(byRuntime?.['wsl'])?.[target.wslDistro] : byRuntime?.['host'];
  if (target.runtime === 'host' || target.wslDistro) {
    if (selected !== undefined) {
      return text(selected);
    }
  }
  return text(roster['activeAccountId']);
}

function readWindow(value: Object | undefined, label: string): AgentUsageWindow | null {
  const window = record(value);
  const used = window?.['usedPercent'];
  if (typeof used !== 'number' || !Number.isFinite(used) || used < 0) {
    return null;
  }
  const timestamp = window?.['resetsAt'];
  const resetsAt = typeof timestamp === 'number' && Number.isFinite(timestamp) && timestamp > 0
    ? (timestamp < 100000000000 ? timestamp * 1000 : timestamp) : 0;
  const minutes = window?.['windowMinutes'];
  if (minutes === 300) {
    label = '5 小时额度';
  } else if (minutes === 1440) {
    label = '每日额度';
  } else if (minutes === 10080) {
    label = '每周额度';
  }
  return { label, usedPercent: used, resetsAt };
}

function readUsageGroups(limits: UsageObject | null): AgentUsageGroup[] {
  const groups: AgentUsageGroup[] = [];
  const buckets = rows(limits?.['buckets']);
  if (buckets.length > 0) {
    const labels = new Map<string, string>([['Gemini Models', 'Gemini 模型'], ['Claude and GPT models', 'Claude 和 GPT 模型']]);
    const byLabel = new Map<string, AgentUsageGroup>();
    for (const bucket of buckets) {
      const window = readWindow(bucket, text(bucket['name']) || '当前周期额度');
      if (!window) {
        continue;
      }
      const name = text(bucket['group']);
      const label = labels.get(name) ?? name;
      let group = byLabel.get(label);
      if (!group) {
        group = { label, windows: [] };
        byLabel.set(label, group);
        groups.push(group);
      }
      group.windows.push(window);
    }
    if (groups.length > 0) {
      return groups;
    }
  }
  const windows: AgentUsageWindow[] = [];
  const periodKeys: string[] = ['session', 'weekly', 'monthly'];
  const periodLabels: string[] = ['当前周期额度', '每周额度', '每月额度'];
  for (let i = 0; i < periodKeys.length; i++) {
    const window = readWindow(limits?.[periodKeys[i]], periodLabels[i]);
    if (window) {
      windows.push(window);
    }
  }
  return windows.length > 0 ? [{ label: '', windows }] : [];
}

function readBalances(limits: UsageObject | null): AgentUsageBalance[] {
  const balance = record(limits?.['prepaidBalance']);
  const result: AgentUsageBalance[] = [];
  if (balance?.['available'] !== true) {
    return result;
  }
  for (const entry of rows(balance['entries'])) {
    const currency = text(entry['currencyCode']).toUpperCase();
    const total = entry['total'];
    const amount = typeof total === 'number' || (typeof total === 'string' && total.trim()) ? Number(total) : NaN;
    if (/^[A-Z]{3}$/.test(currency) && Number.isFinite(amount)) {
      result.push({ currency, amount });
    }
  }
  return result;
}

function makeAccount(id: string | null, label: string, target: AccountTarget, current: boolean, selectable: boolean,
  limits: UsageObject | null, emptyMessage: string): AgentUsageAccount {
  const groups = readUsageGroups(limits);
  const balances = readBalances(limits);
  const plan = text(limits?.['planType']);
  return {
    id, label, target, current, selectable, groups, balances,
    plan: plan.length > 0 ? plan.charAt(0).toUpperCase() + plan.slice(1) : '',
    message: groups.length > 0 || balances.length > 0 ? '' : emptyMessage
  };
}

function matchingInactive(values: UsageObject[], id: string): UsageObject | undefined {
  return values.find((row: UsageObject) => row['accountId'] === id);
}

function ownedActiveUsage(limits: UsageObject | null, id: string | null, target: AccountTarget, current: boolean): UsageObject | null {
  if (!limits || !current) {
    return null;
  }
  const metadata = record(limits['usageMetadata']);
  const owner = record(metadata?.['readingAccount']);
  if (owner && (text(owner['accountId']) !== (id ?? '') ||
    (text(owner['runtime']) && owner['runtime'] !== target.runtime) ||
    (target.runtime === 'wsl' && text(owner['wslDistro']) !== (target.wslDistro ?? '')))) {
    return null;
  }
  return limits;
}

function readManagedProvider(snapshot: UsageObject, rateLimits: UsageObject | null, id: string,
  name: string): AgentUsageProvider | null {
  const roster = record(snapshot[id]);
  if (!roster) {
    return null;
  }
  const target = readTarget(record(rateLimits?.[`${id}Target`]));
  const activeLimits = record(rateLimits?.[id]);
  const selectable = id === 'codex' || id === 'claude';
  const inactive = rows(rateLimits?.[id === 'codex' ? 'inactiveCodexAccounts' : 'inactiveClaudeAccounts']);
  const rosterAccounts = rows(roster['accounts']);
  const accounts: AgentUsageAccount[] = [];
  for (const info of rosterAccounts) {
    const accountId = text(info['id']);
    if (!accountId) {
      continue;
    }
    const hostTarget = accountTarget(info, target);
    const current = activeIdForTarget(roster, hostTarget) === accountId;
    const sameTarget = hostTarget.runtime === target.runtime && hostTarget.wslDistro === target.wslDistro;
    const limits = ownedActiveUsage(activeLimits, accountId, hostTarget, current && sameTarget) ??
      record(matchingInactive(inactive, accountId)?.['rateLimits']);
    const label = text(info['displayName']) || text(info['email']) || text(info['name']) || `账号 ${accounts.length + 1}`;
    accounts.push(makeAccount(accountId, label, hostTarget, current, selectable, limits, '用量暂不可用'));
  }
  const system = record(roster['systemDefault']);
  const systemProviderId = text(system?.['providerAccountId']);
  const sameManagedAccount = systemProviderId.length > 0 && rosterAccounts.some((info: UsageObject) =>
    info['providerAccountId'] === systemProviderId);
  const usingSystem = activeIdForTarget(roster, target).length === 0;
  if (selectable && !sameManagedAccount && (system?.['hasAuth'] === true ||
    (usingSystem && readUsageGroups(ownedActiveUsage(activeLimits, null, target, true)).length > 0))) {
    const systemUsage = target.runtime === 'host' ? matchingInactive(inactive, `${id}-system-default`) : undefined;
    const limits = ownedActiveUsage(activeLimits, null, target, usingSystem) ?? record(systemUsage?.['rateLimits']);
    accounts.push(makeAccount(null, text(system?.['email']) || '系统账号', target, usingSystem,
      id === 'codex' || target.runtime === 'host', limits,
      '系统账号 · 用量暂不可用'));
  }
  if (accounts.length === 0) {
    return null;
  }
  return { id, name, switchScope: selectable ? '新会话' : '', accounts };
}

function readAntigravity(snapshot: UsageObject, rateLimits: UsageObject | null): AgentUsageProvider | null {
  const roster = record(snapshot['antigravity']);
  const target = readTarget(record(rateLimits?.['antigravityTarget']));
  const published = rows(rateLimits?.['antigravityAccounts']);
  const saved = rows(roster?.['accounts']);
  const inactive = rows(rateLimits?.['inactiveAntigravityReads']);
  const activeLimits = record(rateLimits?.['antigravity']);
  // Headless snapshots can publish the saved logins inside rateLimits without a separate roster.
  const accounts: AgentUsageAccount[] = [];
  for (const info of saved.length > 0 ? saved : published) {
    const id = text(info['id'] ?? info['accountId']);
    if (!id) {
      continue;
    }
    const usage = matchingInactive(published, id);
    const current = roster?.['activeAccountId'] !== undefined ? roster['activeAccountId'] === id : usage?.['active'] === true;
    const inactiveRead = matchingInactive(inactive, id);
    const accountLimits = ownedActiveUsage(activeLimits, id, target, current) ?? record(usage?.['rateLimits']);
    const label = text(info['displayName']) || text(info['email']) || `账号 ${accounts.length + 1}`;
    accounts.push(makeAccount(id, label, target, current, true, accountLimits,
      inactiveRead?.['status'] === 'not-read' ? '尚未读取用量' : '用量暂不可用'));
  }
  if (accounts.length === 0 && readUsageGroups(activeLimits).length > 0) {
    accounts.push(makeAccount(null, text(record(roster?.['currentAccount'])?.['email']) || '已登录账号',
      target, true, false, activeLimits, '用量暂不可用'));
  }
  return accounts.length > 0 ? { id: 'antigravity', name: 'Antigravity', switchScope: '主机 agy 登录', accounts } : null;
}

function readProviderUsage(rateLimits: UsageObject | null, source: ProviderUsageSource): AgentUsageProvider | null {
  const limits = record(rateLimits?.[source.id]);
  const metadata = record(limits?.['usageMetadata']);
  const info = record(metadata?.['account']);
  const label = text(info?.['displayName']) || text(info?.['email']) || source.accountLabel;
  const account = makeAccount(null, label, readTarget(null), false, false, limits,
    source.id === 'deepseek' ? '余额暂不可用' : '额度暂不可用');
  const configured = source.configuredBy.some((flag: string) => rateLimits?.[flag] === true);
  if (!configured && account.groups.length === 0 && account.balances.length === 0) {
    return null;
  }
  return { id: source.id, name: source.name, switchScope: '', accounts: [account] };
}

function readConfiguredDataProvider(snapshot: UsageObject, id: string, name: string): AgentUsageProvider | null {
  const roster = record(snapshot[id]);
  const accounts: AgentUsageAccount[] = [];
  for (const item of rows(roster?.['accounts'])) {
    const accountId = text(item['id']);
    if (accountId) {
      const label = text(item['displayName']) || text(item['email']) || text(item['name']) || `账号 ${accounts.length + 1}`;
      accounts.push(makeAccount(accountId, label, readTarget(null), roster?.['activeAccountId'] === accountId,
        false, null, '额度暂不可用'));
    }
  }
  return accounts.length > 0 ? { id, name, switchScope: '', accounts } : null;
}

export class AgentUsageService {
  private static snapshots: Map<string, AgentUsageSnapshot> = new Map();

  static cached(hostId: string): AgentUsageSnapshot | undefined {
    return AgentUsageService.snapshots.get(hostId);
  }

  static async load(rpc: OrcaRpcClient, hostId: string, refresh: boolean, providerId: string = ''): Promise<AgentUsageSnapshot> {
    const params: AccountListParams = {};
    if (providerId) {
      params.refreshProvider = providerId;
    } else {
      params.refreshUsage = refresh;
    }
    const response = await rpc.sendRequest('accounts.list', params, 25000);
    if (!response.ok) {
      if (response.error?.code === 'method_not_found') {
        throw new Error('当前主机版本暂不支持用量统计，请更新 Orca 后重试');
      }
      throw new Error('主机暂时无法提供账号用量，请稍后重试');
    }
    const snapshot = record(response.result);
    if (!snapshot) {
      throw new Error('主机返回的用量数据不可用');
    }
    const rateLimits = record(snapshot['rateLimits']);
    const providers: AgentUsageProvider[] = [];
    const managedProviders = [readManagedProvider(snapshot, rateLimits, 'codex', 'Codex'),
      readManagedProvider(snapshot, rateLimits, 'claude', 'Claude'),
      readAntigravity(snapshot, rateLimits),
      readConfiguredDataProvider(snapshot, 'opencode', 'OpenCode'),
      readConfiguredDataProvider(snapshot, 'devin', 'Devin')];
    for (const provider of managedProviders) {
      if (provider) {
        providers.push(provider);
      }
    }
    for (const source of READ_ONLY_PROVIDERS) {
      const provider = readProviderUsage(rateLimits, source);
      if (provider) {
        providers.push(provider);
      }
    }
    const data: AgentUsageSnapshot = { capturedAt: Date.now(), providers };
    AgentUsageService.snapshots.set(hostId, data);
    return data;
  }

  static async select(rpc: OrcaRpcClient, provider: AgentUsageProvider, account: AgentUsageAccount): Promise<void> {
    if (!provider.switchScope || !account.selectable || account.current) {
      return;
    }
    const accountId = account.id;
    const params: AccountSelectParams = { accountId };
    let response: RpcResponse;
    if (provider.id === 'codex') {
      params.target = account.target;
      response = await rpc.sendRequest('accounts.selectCodexForTarget', params, 30000);
      if (response.error?.code === 'method_not_found' && account.target.runtime === 'host') {
        const legacyParams: AccountSelectParams = { accountId };
        response = await rpc.sendRequest('accounts.selectCodex', legacyParams, 30000);
      }
    } else if (provider.id === 'claude') {
      params.runningSessions = 'keep';
      response = await rpc.sendRequest('accounts.selectClaude', params, 30000);
    } else if (provider.id === 'antigravity' && accountId) {
      params.target = account.target;
      params.runningSessions = 'keep';
      response = await rpc.sendRequest('accounts.antigravitySelect', params, 30000);
    } else {
      throw new Error('该账号暂不支持切换');
    }
    if (!response.ok) {
      const code = response.error?.code ?? '';
      if (code === 'forbidden' || code === 'permission_denied' || code === 'unauthorized') {
        throw new Error('当前配对设备没有切换账号的权限');
      }
      if (code === 'method_not_found') {
        throw new Error('当前主机版本暂不支持切换此账号');
      }
      throw new Error('账号切换失败，请重试');
    }
  }
}
