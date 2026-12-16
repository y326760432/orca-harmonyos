import {
  NativeSessionSummary,
  NativeWorkspaceGroup,
  NativeWorktreeInfo
} from './OrcaModels';
import {
  V2_DEFAULT_GROUP_ID,
  V2_DEFAULT_GROUP_NAME,
  V2DrawerStore,
  V2HiddenSession,
  V2HostDrawerMeta
} from '../storage/V2DrawerStore';

export interface AgentBadgeMeta {
  text: string;
  bg: string;
  fg: string;
}

export interface V2DrawerGroup {
  id: string;
  name: string;
  rawName: string;
  repoName: string;
  worktreeName: string;
  branch: string;
  worktreeId: string;
  worktreeSelector: string;
  worktreePath: string;
  isDefault: boolean;
  isCustom: boolean;
  pinnedOrder: number;
  expanded: boolean;
  sessions: NativeSessionSummary[];
}

export interface V2HiddenDrawerItem {
  id: string;
  title: string;
  detail: string;
  groupHidden: boolean;
}

export interface V2ProjectionResult {
  recentSessions: NativeSessionSummary[];
  drawerGroups: V2DrawerGroup[];
  selectableGroups: V2DrawerGroup[];
  allSessions: NativeSessionSummary[];
  hiddenGroups: V2HiddenDrawerItem[];
  hiddenSessions: V2HiddenDrawerItem[];
  sessionGroupByKey: Map<string, V2DrawerGroup>;
  defaultWorktree: NativeWorktreeInfo | null;
}

export class V2WorkspaceHelper {
  static formatWorktreeGroupBaseName(g: NativeWorkspaceGroup): string {
    const repo = g.repoName.trim();
    const wt = g.worktreeName.trim();
    if (repo.length > 0) {
      if (wt.length === 0 || wt === repo || wt === 'main' || wt === 'master') {
        return repo;
      }
      return `${repo} · ${wt}`;
    }
    if (wt.length > 0) {
      return wt;
    }
    if (g.branch.trim().length > 0) {
      return g.branch.trim();
    }
    return '工作区';
  }

  static getWorktreeGroupId(g: NativeWorkspaceGroup): string {
    if (g.worktreeId.length > 0) {
      return g.worktreeId;
    }
    if (g.worktreeSelector.length > 0) {
      return g.worktreeSelector;
    }
    return `wt_${g.repoName}_${g.worktreeName}`;
  }

  static getHiddenSessionId(session: NativeSessionSummary): string {
    const paneKey = session.paneKey || '';
    if (session.kind === 'terminal' && paneKey.length > 0 && paneKey !== session.terminalHandle &&
      paneKey !== session.tabId) {
      return `terminal-pane:${session.worktreeId || session.worktreeSelector}:${paneKey}`;
    }
    return session.key;
  }

  static sessionAgentKey(agent: string): string {
    const normalized = agent.trim().toLowerCase();
    if (normalized === 'antigravity' || normalized === 'ant' || normalized === 'agy') {
      return 'antigravity';
    }
    if (normalized === 'codex') {
      return 'codex';
    }
    if (normalized === 'dsh' || normalized === 'deepseek' || normalized === 'deepseek-harness' || normalized === 'deepseek harness') {
      return 'dsh';
    }
    if (normalized === 'claude' || normalized === 'claude-code' || normalized === 'claude code') {
      return 'claude';
    }
    if (normalized === 'gemini' || normalized === 'gemini-cli' || normalized === 'gemini cli') {
      return 'gemini';
    }
    if (normalized === 'copilot' || normalized === 'github copilot' || normalized === 'github-copilot') {
      return 'copilot';
    }
    return normalized;
  }

  static formatAgentDisplayName(agent: string): string {
    const raw = agent.trim();
    if (raw.length === 0) {
      return 'Antigravity';
    }
    const key = V2WorkspaceHelper.sessionAgentKey(raw);
    if (key === 'antigravity') {
      return 'Antigravity';
    }
    if (key === 'codex') {
      return 'Codex';
    }
    if (key === 'dsh') {
      return 'DeepSeek Harness';
    }
    if (key === 'claude') {
      return 'Claude Code';
    }
    if (key === 'gemini') {
      return 'Gemini CLI';
    }
    if (key === 'cursor') {
      return 'Cursor';
    }
    if (key === 'kimi') {
      return 'Kimi';
    }
    if (key === 'copilot') {
      return 'GitHub Copilot';
    }
    if (key === 'grok') {
      return 'Grok';
    }
    if (key === 'opencode') {
      return 'OpenCode';
    }
    if (key === 'opencode2') {
      return 'OpenCode 2';
    }
    if (key === 'qwen-code') {
      return 'Qwen Code';
    }
    if (key === 'codebuddy') {
      return 'CodeBuddy';
    }
    if (key === 'qoder-cn') {
      return 'Qoder CN';
    }
    if (key === 'qoder') {
      return 'Qoder';
    }
    if (key === 'mimo-code') {
      return 'MiMo Code';
    }
    if (key === 'cline') {
      return 'Cline';
    }
    if (key === 'kiro') {
      return 'Kiro';
    }
    if (key === 'goose') {
      return 'Goose';
    }
    if (key === 'kilo') {
      return 'Kilo Code';
    }
    if (key === 'devin') {
      return 'Devin';
    }
    if (key === 'droid') {
      return 'Factory Droid';
    }
    if (key === 'aug') {
      return 'Augment';
    }
    if (key === 'hermes') {
      return 'Hermes';
    }
    if (key === 'pi') {
      return 'Pi';
    }
    if (key === 'omp') {
      return 'OMP';
    }
    if (key === 'openclaw') {
      return 'OpenClaw';
    }
    // Graceful title-case for any new custom/server agent ID
    const parts = raw.split(/[-_\s]+/);
    const titled: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (p.length > 0) {
        titled.push(`${p.charAt(0).toUpperCase()}${p.slice(1)}`);
      }
    }
    return titled.length > 0 ? titled.join(' ') : raw;
  }

  static agentSubtitle(agent: string, managedRuntime: boolean = false): string {
    const key = V2WorkspaceHelper.sessionAgentKey(agent);
    if (key === 'antigravity') {
      return '多步规划推理与全栈开发助手';
    }
    if (key === 'codex') {
      return '高效代码生成与命令行执行助手';
    }
    if (key === 'dsh') {
      return 'DeepSeek 原生 Agent Harness';
    }
    if (key === 'claude') {
      return 'Anthropic Claude Code 编程助手';
    }
    if (key === 'gemini') {
      return 'Google Gemini CLI 编程助手';
    }
    if (key === 'cursor') {
      return 'Cursor Agent 编程助手';
    }
    if (key === 'kimi') {
      return 'Moonshot Kimi 编程助手';
    }
    if (key === 'qwen-code') {
      return '通义千问 Qwen Code 助手';
    }
    if (key === 'codebuddy') {
      return 'CodeBuddy 编程助手';
    }
    if (key === 'qoder-cn' || key === 'qoder') {
      return 'Qoder 编程助手';
    }
    if (key === 'copilot') {
      return 'GitHub Copilot Agent';
    }
    if (key === 'opencode' || key === 'opencode2') {
      return 'OpenCode 开源编程 Agent';
    }
    if (key === 'grok') {
      return 'xAI Grok 编程助手';
    }
    return managedRuntime ? '主机托管运行时 Agent' : '服务端已开放的 Agent';
  }

  static agentBadgeMeta(agent: string): AgentBadgeMeta {
    const key = V2WorkspaceHelper.sessionAgentKey(agent);
    if (key === 'dsh') {
      return { text: 'DS', bg: '#4D6BFE', fg: '#FFFFFF' };
    }
    if (key === 'claude') {
      return { text: 'CL', bg: '#D97757', fg: '#FFFFFF' };
    }
    if (key === 'gemini') {
      return { text: 'GM', bg: '#4285F4', fg: '#FFFFFF' };
    }
    if (key === 'cursor') {
      return { text: 'CU', bg: '#111827', fg: '#FFFFFF' };
    }
    if (key === 'kimi') {
      return { text: 'KM', bg: '#1F2937', fg: '#FFFFFF' };
    }
    if (key === 'qwen-code') {
      return { text: 'QW', bg: '#6366F1', fg: '#FFFFFF' };
    }
    if (key === 'codebuddy') {
      return { text: 'CB', bg: '#0EA5E9', fg: '#FFFFFF' };
    }
    if (key === 'qoder-cn' || key === 'qoder') {
      return { text: 'QD', bg: '#10B981', fg: '#FFFFFF' };
    }
    if (key === 'copilot') {
      return { text: 'CP', bg: '#334155', fg: '#FFFFFF' };
    }
    if (key === 'grok') {
      return { text: 'GK', bg: '#18181B', fg: '#FFFFFF' };
    }
    if (key === 'opencode' || key === 'opencode2') {
      return { text: 'OC', bg: '#0F766E', fg: '#FFFFFF' };
    }
    const clean = agent.replace(/[^A-Za-z0-9]/g, '').toUpperCase();
    const label = clean.length >= 2 ? clean.slice(0, 2) : (clean.length === 1 ? clean : 'AG');
    const palette: string[] = ['#3B82F6', '#6366F1', '#0EA5E9', '#10B981', '#8B5CF6', '#EC4899', '#F59E0B'];
    let hash = 0;
    for (let i = 0; i < key.length; i++) {
      hash = (hash * 31 + key.charCodeAt(i)) % palette.length;
    }
    return { text: label, bg: palette[Math.abs(hash) % palette.length], fg: '#FFFFFF' };
  }

  static pickDefaultWorktree(
    worktrees: NativeWorktreeInfo[],
    workspaceGroups: NativeWorkspaceGroup[]
  ): NativeWorktreeInfo | null {
    // Prefer the most recently active non-archived worktree
    let best: NativeWorktreeInfo | null = null;
    for (let i = 0; i < worktrees.length; i++) {
      const wt = worktrees[i];
      if (wt.isArchived || wt.selector.length === 0) {
        continue;
      }
      if (!best || wt.lastActivityAt > best.lastActivityAt) {
        best = wt;
      }
    }
    if (best) {
      return best;
    }
    for (let i = 0; i < workspaceGroups.length; i++) {
      const g = workspaceGroups[i];
      if (g.worktreeSelector.length > 0) {
        return {
          id: g.worktreeId,
          selector: g.worktreeSelector,
          name: g.worktreeName,
          branch: g.branch,
          path: g.worktreePath,
          repoId: '',
          repoName: g.repoName,
          lastActivityAt: 0,
          isArchived: false
        };
      }
    }
    return null;
  }

  static buildProjection(
    workspaceGroups: NativeWorkspaceGroup[],
    worktrees: NativeWorktreeInfo[],
    meta: V2HostDrawerMeta
  ): V2ProjectionResult {
    const store = V2DrawerStore.getInstance();
    const hiddenSet: Set<string> = new Set(meta.hiddenGroupIds);
    const expandedSet: Set<string> = new Set(meta.expandedGroupIds);
    const defaultWt = V2WorkspaceHelper.pickDefaultWorktree(worktrees, workspaceGroups);

    const groupMap: Map<string, V2DrawerGroup> = new Map();

    // 1. Always prepare Default Group
    const defaultGroup: V2DrawerGroup = {
      id: V2_DEFAULT_GROUP_ID,
      name: V2_DEFAULT_GROUP_NAME,
      rawName: V2_DEFAULT_GROUP_NAME,
      repoName: defaultWt ? defaultWt.repoName : '',
      worktreeName: defaultWt ? defaultWt.name : '',
      branch: defaultWt ? defaultWt.branch : '',
      worktreeId: defaultWt ? defaultWt.id : '',
      worktreeSelector: defaultWt ? defaultWt.selector : '',
      worktreePath: defaultWt ? defaultWt.path : '',
      isDefault: true,
      isCustom: false,
      pinnedOrder: store.getGroupPinOrder(meta, V2_DEFAULT_GROUP_ID),
      expanded: expandedSet.has(V2_DEFAULT_GROUP_ID),
      sessions: []
    };
    groupMap.set(V2_DEFAULT_GROUP_ID, defaultGroup);

    // Keep hidden groups available for labels and restoration.
    const allSessions: NativeSessionSummary[] = [];
    const seenSessionKeys: Set<string> = new Set();

    for (let i = 0; i < workspaceGroups.length; i++) {
      const wg = workspaceGroups[i];
      const gid = V2WorkspaceHelper.getWorktreeGroupId(wg);
      if (!groupMap.has(gid)) {
        const baseName = V2WorkspaceHelper.formatWorktreeGroupBaseName(wg);
        const renamed = meta.renamedGroups[gid];
        const displayName = typeof renamed === 'string' && renamed.trim().length > 0 ? renamed.trim() : baseName;
        groupMap.set(gid, {
          id: gid,
          name: displayName,
          rawName: baseName,
          repoName: wg.repoName,
          worktreeName: wg.worktreeName,
          branch: wg.branch,
          worktreeId: wg.worktreeId,
          worktreeSelector: wg.worktreeSelector,
          worktreePath: wg.worktreePath,
          isDefault: false,
          isCustom: false,
          pinnedOrder: store.getGroupPinOrder(meta, gid),
          expanded: expandedSet.has(gid),
          sessions: []
        });
      }
      for (let j = 0; j < wg.sessions.length; j++) {
        const s = wg.sessions[j];
        if (!seenSessionKeys.has(s.key)) {
          seenSessionKeys.add(s.key);
          allSessions.push(s);
        }
      }
    }

    // 3. Register custom groups created from V2 UI.
    for (let i = 0; i < meta.customGroups.length; i++) {
      const cg = meta.customGroups[i];
      if (groupMap.has(cg.id)) {
        continue;
      }
      const renamed = meta.renamedGroups[cg.id];
      const displayName = typeof renamed === 'string' && renamed.trim().length > 0 ? renamed.trim() : cg.name;
      groupMap.set(cg.id, {
        id: cg.id,
        name: displayName,
        rawName: cg.name,
        repoName: defaultWt ? defaultWt.repoName : '',
        worktreeName: defaultWt ? defaultWt.name : '',
        branch: defaultWt ? defaultWt.branch : '',
        worktreeId: defaultWt ? defaultWt.id : '',
        worktreeSelector: defaultWt ? defaultWt.selector : '',
        worktreePath: defaultWt ? defaultWt.path : '',
        isDefault: false,
        isCustom: true,
        pinnedOrder: store.getGroupPinOrder(meta, cg.id),
        expanded: expandedSet.has(cg.id),
        sessions: []
      });
    }

    const hiddenSessionIds = new Set<string>(meta.hiddenSessions.map((record: V2HiddenSession) => record.id));
    const hiddenSessionDetails = new Map<string, V2HiddenDrawerItem>();
    const visibleSessions: NativeSessionSummary[] = [];
    const sessionGroupByKey: Map<string, V2DrawerGroup> = new Map();
    for (let i = 0; i < allSessions.length; i++) {
      const s = allSessions[i];
      const overrideId = store.getSessionGroupOverride(meta, s.key, s.sessionId);
      const naturalId = s.worktreeId.length > 0 ? s.worktreeId : s.worktreeSelector;
      const targetGroup = (hiddenSet.has(overrideId) ? undefined : groupMap.get(overrideId)) ??
        (hiddenSet.has(naturalId) ? undefined : groupMap.get(naturalId));
      const hiddenId = V2WorkspaceHelper.getHiddenSessionId(s);
      if (hiddenSessionIds.has(hiddenId)) {
        const group = targetGroup ?? groupMap.get(overrideId) ?? groupMap.get(naturalId) ?? defaultGroup;
        hiddenSessionDetails.set(hiddenId, V2WorkspaceHelper.describeHiddenSession(hiddenId, s.title, group.name,
          hiddenSet.has(group.id)));
      } else {
        visibleSessions.push(s);
        targetGroup?.sessions.push(s);
      }
      const headerGroup = targetGroup ?? defaultGroup;
      sessionGroupByKey.set(s.key, headerGroup);
      if (s.sessionId.length > 0) {
        sessionGroupByKey.set(s.sessionId, headerGroup);
      }
    }

    // 5. Sort sessions inside each group (pinned desc, then updatedAt desc)
    const sortSessions = (list: NativeSessionSummary[]): NativeSessionSummary[] => {
      return list.slice().sort((a: NativeSessionSummary, b: NativeSessionSummary) => {
        const pinA = store.getSessionPinOrder(meta, a.key);
        const pinB = store.getSessionPinOrder(meta, b.key);
        if (pinA !== pinB) {
          return pinB - pinA;
        }
        return b.updatedAt - a.updatedAt;
      });
    };

    const allGroupsList: V2DrawerGroup[] = [];
    groupMap.forEach((grp: V2DrawerGroup) => {
      if (!hiddenSet.has(grp.id) || grp.isDefault) {
        grp.sessions = sortSessions(grp.sessions);
        allGroupsList.push(grp);
      }
    });

    // 6. Sort groups for drawer display (pinned desc, then non-empty latest activity desc, then name)
    const sortGroupsForDrawer = (list: V2DrawerGroup[]): V2DrawerGroup[] => {
      return list.slice().sort((a: V2DrawerGroup, b: V2DrawerGroup) => {
        if (a.pinnedOrder !== b.pinnedOrder) {
          return b.pinnedOrder - a.pinnedOrder;
        }
        if (a.isDefault !== b.isDefault) {
          return a.isDefault ? -1 : 1;
        }
        const aTs = a.sessions.length > 0 ? a.sessions[0].updatedAt : 0;
        const bTs = b.sessions.length > 0 ? b.sessions[0].updatedAt : 0;
        if (aTs !== bTs) {
          return bTs - aTs;
        }
        return a.name.localeCompare(b.name);
      });
    };

    // Drawer groups: 默认分组 only appears when it has >= 1 session (matches V2 prototype!)
    const drawerCandidates: V2DrawerGroup[] = [];
    for (let i = 0; i < allGroupsList.length; i++) {
      const g = allGroupsList[i];
      if (g.isDefault && g.sessions.length === 0) {
        continue;
      }
      drawerCandidates.push(g);
    }
    const drawerGroups = sortGroupsForDrawer(drawerCandidates);

    // Selectable groups (for Task Runtime Settings -> 选择分组): 默认分组 is ALWAYS first
    const nonDefaultGroups = sortGroupsForDrawer(
      allGroupsList.filter((g: V2DrawerGroup) => !g.isDefault)
    );
    const selectableGroups: V2DrawerGroup[] = [defaultGroup];
    for (let i = 0; i < nonDefaultGroups.length; i++) {
      selectableGroups.push(nonDefaultGroups[i]);
    }

    const hiddenGroups: V2HiddenDrawerItem[] = [];
    hiddenSet.forEach((id: string) => {
      if (id !== V2_DEFAULT_GROUP_ID) {
        const group = groupMap.get(id);
        const path = id.split('::')[1] ?? '';
        const pathName = path.split('/').pop() || '';
        const title = group?.name || meta.renamedGroups[id] || pathName || '已隐藏分组';
        const detail = group ? (!group.isCustom && group.worktreeName.length > 0 ? `工作树 ${group.worktreeName}` : '')
          : (path.length > 0 ? path : id);
        hiddenGroups.push({ id, title, detail, groupHidden: false });
      }
    });
    const hiddenSessions = meta.hiddenSessions.map((record: V2HiddenSession): V2HiddenDrawerItem => {
      const group = groupMap.get(record.groupId);
      return hiddenSessionDetails.get(record.id) ?? V2WorkspaceHelper.describeHiddenSession(record.id, record.title,
        group?.name || record.groupName || V2_DEFAULT_GROUP_NAME, hiddenSet.has(record.groupId));
    });

    return {
      recentSessions: sortSessions(visibleSessions),
      drawerGroups,
      selectableGroups,
      allSessions,
      hiddenGroups,
      hiddenSessions,
      sessionGroupByKey,
      defaultWorktree: defaultWt
    };
  }

  private static describeHiddenSession(id: string, title: string, groupName: string, groupHidden: boolean): V2HiddenDrawerItem {
    return { id, title, detail: groupHidden ? `${groupName}（已隐藏）` : groupName, groupHidden };
  }

  static pickMostRecentSession(allSessions: NativeSessionSummary[]): NativeSessionSummary | null {
    if (allSessions.length === 0) {
      return null;
    }
    let best = allSessions[0];
    for (let i = 1; i < allSessions.length; i++) {
      if (allSessions[i].updatedAt > best.updatedAt) {
        best = allSessions[i];
      }
    }
    return best;
  }

  static isDuplicateGroupName(
    name: string,
    selectableGroups: V2DrawerGroup[],
    excludeGroupId: string = ''
  ): boolean {
    const normalized = name.trim().toLowerCase();
    if (normalized.length === 0) {
      return false;
    }
    if (normalized === V2_DEFAULT_GROUP_NAME.toLowerCase()) {
      return true;
    }
    for (let i = 0; i < selectableGroups.length; i++) {
      const g = selectableGroups[i];
      if (g.id === excludeGroupId) {
        continue;
      }
      if (g.name.trim().toLowerCase() === normalized) {
        return true;
      }
    }
    return false;
  }
}
