import { router, promptAction } from '@kit.ArkUI';
import { HostStore } from '../storage/HostStore';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from '../transport/rpc/OrcaRpcClient';
import {
  NativeChatRouteParams,
  NativeSessionStatus,
  NativeSessionSummary,
  NativeWorkspaceGroup,
  NativeWorktreeInfo
} from '../services/OrcaModels';
import { AgentStatusUpdate, OrcaNativeService, ServerDirEntry } from '../services/OrcaNativeService';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { getTheme, ThemePalette } from '../theme/AppTheme';

interface NativeHostParams {
  hostId?: string;
}

interface CachedWorkspaceSnapshot {
  groups: NativeWorkspaceGroup[];
  worktrees: NativeWorktreeInfo[];
  totalSessions: number;
}

interface DirBreadcrumb {
  label: string;
  path: string;
}

type SessionFilter = 'all' | 'chat' | 'terminal' | 'active';
type AddProjectMode = 'existing' | 'create' | 'clone';

@Entry
@Component
struct NativeHostPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @StorageLink('pendingNotificationChatJson') @Watch('onPendingNotifyChat') pendingNotificationChatJson: string = '';
  @State hostId: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }
  @State hostName: string = 'KoraDeck';
  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State stageText: string = '正在建立加密连接...';
  @State errorMessage: string = '';
  @State connectionState: string = 'connecting';
  @State activePath: string = 'lan';
  @State viaProxy: boolean = false;
  @State endpointScope: string = 'private';
  @State searchText: string = '';
  @State filterMode: SessionFilter = 'all';
  @State groups: NativeWorkspaceGroup[] = [];
  @State worktrees: NativeWorktreeInfo[] = [];
  @State totalSessions: number = 0;
  @State isRefreshing: boolean = false;
  @State showLogs: boolean = false;
  @State logs: string[] = [];

  // New session sheet state
  @State showCreateSheet: boolean = false;
  @State createWorktreeSelector: string = '';
  @State createWorktreeName: string = '';
  @State createWorktreePath: string = '';
  @State createRepoName: string = '';
  @State createWorktreeId: string = '';
  @State createAgent: string = 'antigravity';
  @State isCreating: boolean = false;

  // Add project sheet state
  @State showAddProjectSheet: boolean = false;
  @State addProjectMode: AddProjectMode = 'existing';
  @State addProjectPath: string = '';
  @State addProjectDisplayName: string = '';
  @State createProjectName: string = '';
  @State createProjectParentPath: string = '';
  @State createProjectKind: 'git' | 'folder' = 'git';
  @State cloneRepoUrl: string = '';
  @State cloneDestination: string = '';
  @State cloneFolderName: string = '';
  @State isSubmittingProject: boolean = false;
  @State showDirBrowser: boolean = false;
  @State browseCurrentPath: string = '';
  @State browsePathFlavor: string = 'posix';
  @State browseIsGitRepo: boolean = false;
  @State browseEntries: ServerDirEntry[] = [];
  @State browseSearchText: string = '';
  @State isBrowsingDir: boolean = false;
  @State browseError: string = '';

  // Session action sheet / rename / delete modals
  @State showSessionActionSheet: boolean = false;
  @State activeActionSession: NativeSessionSummary | null = null;
  @State showRenameModal: boolean = false;
  @State renameInputText: string = '';
  @State showDeleteConfirmModal: boolean = false;
  @State isMutatingSession: boolean = false;

  private rpcClient: OrcaRpcClient | null = null;
  private statusSubId: string = '';
  private tabsSubId: string = '';
  private tabsRefreshTimer: number = -1;
  private connListener: ConnectionListener | null = null;
  private lastConnectedGeneration: number = -1;
  private refreshInFlight: boolean = false;
  private pendingRefreshAfterReconnect: boolean = false;
  private liveStatusBySessionId: Map<string, AgentStatusUpdate> = new Map();
  private conversationNameBySessionId: Map<string, string> = new Map();
  private localTerminalUnreadKeys: Set<string> = new Set();
  private suppressSessionClickUntil: number = 0;

  aboutToAppear(): void {
    const params = router.getParams() as NativeHostParams | undefined;
    const hostId = params?.hostId ?? '';
    if (hostId.length === 0) {
      this.phase = 'error';
      this.errorMessage = '缺少 hostId 参数';
      return;
    }
    this.hostId = hostId;
    const rec = HostSessionManager.getInstance().getActiveHost(hostId);
    if (rec) {
      this.hostName = rec.name;
    }
    this.hydrateCachedSnapshot(hostId);
    this.connectAndLoad();
  }

  private hydrateCachedSnapshot(hostId: string): void {
    try {
      const raw = HostStore.getInstance().getWorkspaceSnapshotJson(hostId);
      if (raw && raw.length > 2) {
        const parsed = JSON.parse(raw) as CachedWorkspaceSnapshot;
        if (parsed && Array.isArray(parsed.groups) && parsed.groups.length > 0) {
          this.groups = parsed.groups;
          this.worktrees = Array.isArray(parsed.worktrees) ? parsed.worktrees : [];
          this.totalSessions = typeof parsed.totalSessions === 'number' ? parsed.totalSessions : 0;
          this.phase = 'ready';
          this.isRefreshing = true;
        }
      }
    } catch {
      // ignore invalid cache
    }
  }

  onPageShow(): void {
    LocalNotificationService.getInstance().consumePendingNotificationNavigation('');
    const activeRpc = this.hostId.length > 0 ? HostSessionManager.getInstance().getActiveRpc(this.hostId) : null;
    if (activeRpc !== null && activeRpc !== this.rpcClient && this.phase === 'ready') {
      this.connectAndLoad();
      return;
    }
    if (this.rpcClient && this.phase === 'ready') {
      const snap = this.rpcClient.getSnapshot();
      this.connectionState = snap.state;
      this.activePath = snap.activePath;
      this.viaProxy = snap.viaProxy;
      this.endpointScope = snap.endpointScope;
      this.rpcClient.probeOrReconnect();
      if (snap.state === 'connected') {
        if (snap.generation !== this.lastConnectedGeneration) {
          this.lastConnectedGeneration = snap.generation;
          this.startStatusSubscription();
        }
        this.refreshSessions(true);
      } else {
        // Keep cached session list visible while reconnecting; onStateChange('connected') will refresh automatically
        this.pendingRefreshAfterReconnect = true;
      }
    } else if (!this.rpcClient && this.hostId.length > 0 && this.phase === 'ready') {
      this.connectAndLoad();
    }
  }

  onPendingNotifyChat(): void {
    if (this.pendingNotificationChatJson.length > 0) {
      LocalNotificationService.getInstance().consumePendingNotificationNavigation('');
    }
  }

  aboutToDisappear(): void {
    // Keep foreground E2EE connection alive in HostSessionManager for instant re-entry;
    // EntryAbility.onBackground() pauses all timers when the app actually leaves foreground.
    this.detachListeners();
  }

  onBackPress(): boolean {
    if (this.showDeleteConfirmModal) {
      if (!this.isMutatingSession) {
        this.showDeleteConfirmModal = false;
      }
      return true;
    }
    if (this.showRenameModal) {
      if (!this.isMutatingSession) {
        this.showRenameModal = false;
      }
      return true;
    }
    if (this.showSessionActionSheet) {
      if (!this.isMutatingSession) {
        this.showSessionActionSheet = false;
      }
      return true;
    }
    if (this.showDirBrowser) {
      this.showDirBrowser = false;
      return true;
    }
    if (this.showAddProjectSheet) {
      if (!this.isSubmittingProject) {
        this.showAddProjectSheet = false;
      }
      return true;
    }
    if (this.showCreateSheet) {
      if (!this.isCreating) {
        this.showCreateSheet = false;
      }
      return true;
    }
    return false;
  }

  private detachListeners(): void {
    if (this.tabsRefreshTimer >= 0) {
      clearTimeout(this.tabsRefreshTimer);
      this.tabsRefreshTimer = -1;
    }
    if (this.rpcClient) {
      if (this.statusSubId.length > 0) {
        this.rpcClient.unsubscribe(this.statusSubId);
        this.statusSubId = '';
      }
      if (this.tabsSubId.length > 0) {
        this.rpcClient.unsubscribe(this.tabsSubId);
        this.tabsSubId = '';
      }
      if (this.connListener) {
        this.rpcClient.removeListener(this.connListener);
        this.connListener = null;
      }
    }
  }

  private appendLog(line: string): void {
    const next = this.logs.slice();
    next.push(line);
    this.logs = next.length > 80 ? next.slice(next.length - 80) : next;
  }

  private async connectAndLoad(): Promise<void> {
    this.detachListeners();
    const hasCachedUi = this.phase === 'ready' && this.groups.length > 0;
    if (!hasCachedUi) {
      this.phase = 'loading';
    } else {
      this.isRefreshing = true;
    }
    this.errorMessage = '';
    this.stageText = '正在建立 E2EE v2 加密连接...';

    try {
      const bundle = await HostSessionManager.getInstance().ensureConnected(
        this.hostId,
        (stage: string) => {
          this.stageText = stage;
        },
        (line: string) => {
          this.appendLog(line);
        }
      );
      this.hostName = bundle.host.name;
      this.rpcClient = bundle.rpc;
      const snap = bundle.rpc.getSnapshot();
      this.connectionState = snap.state;
      this.activePath = snap.activePath;
      this.viaProxy = snap.viaProxy;
      this.endpointScope = snap.endpointScope;
      this.lastConnectedGeneration = snap.generation;

      const listener: ConnectionListener = {
        onStateChange: (s: RpcConnectionSnapshot) => {
          const prevState = this.connectionState;
          this.connectionState = s.state;
          this.activePath = s.activePath;
          this.viaProxy = s.viaProxy;
          this.endpointScope = s.endpointScope;
          if (s.state === 'connected' && this.rpcClient === bundle.rpc) {
            const reconnected = prevState !== 'connected' || s.generation !== this.lastConnectedGeneration;
            if (reconnected) {
              this.lastConnectedGeneration = s.generation;
              this.startStatusSubscription();
            }
            if (reconnected || this.pendingRefreshAfterReconnect) {
              this.pendingRefreshAfterReconnect = false;
              this.refreshSessions(true);
            }
          }
        },
        onLog: (line: string) => {
          this.appendLog(line);
        }
      };
      this.connListener = listener;
      bundle.rpc.addListener(listener);

      this.stageText = '正在加载工作区与会话...';
      await this.refreshSessions(false);
      this.startStatusSubscription();
      this.phase = 'ready';
    } catch (e) {
      const msg = (e as Error).message;
      this.appendLog(`Connect failed: ${msg}`);
      this.isRefreshing = false;
      this.connectionState = 'disconnected';
      if (!hasCachedUi) {
        this.phase = 'error';
        this.errorMessage = msg;
      } else {
        try {
          promptAction.showToast({ message: `同步失败：${msg}，可点右上角重试`, duration: 2400 });
        } catch {
          // ignore
        }
      }
    }
  }

  private persistWorkspaceSnapshot(groups: NativeWorkspaceGroup[], worktrees: NativeWorktreeInfo[], total: number): void {
    const snapshot: CachedWorkspaceSnapshot = {
      groups,
      worktrees,
      totalSessions: total
    };
    HostStore.getInstance().setWorkspaceSnapshotJson(this.hostId, JSON.stringify(snapshot)).catch(() => {});
  }

  private sortWorkspaceGroups(groups: NativeWorkspaceGroup[]): NativeWorkspaceGroup[] {
    const out: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const sortedSessions = g.sessions.slice().sort(
        (a: NativeSessionSummary, b: NativeSessionSummary) => b.updatedAt - a.updatedAt
      );
      out.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: sortedSessions,
        expanded: g.expanded
      });
    }
    out.sort((a: NativeWorkspaceGroup, b: NativeWorkspaceGroup) => {
      if (a.sessions.length > 0 && b.sessions.length === 0) {
        return -1;
      }
      if (a.sessions.length === 0 && b.sessions.length > 0) {
        return 1;
      }
      const aTs = a.sessions.length > 0 ? a.sessions[0].updatedAt : 0;
      const bTs = b.sessions.length > 0 ? b.sessions[0].updatedAt : 0;
      return bTs - aTs;
    });
    return out;
  }

  private mergeLiveStatusIntoGroups(groups: NativeWorkspaceGroup[]): NativeWorkspaceGroup[] {
    const merged: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        const u = s.sessionId.length > 0 ? this.liveStatusBySessionId.get(s.sessionId) : undefined;
        const liveName = s.sessionId.length > 0 ? (this.conversationNameBySessionId.get(s.sessionId) ?? '') : '';
        const mergedUnread = s.kind === 'terminal'
          ? (s.unread || this.localTerminalUnreadKeys.has(s.key))
          : s.unread;
        if (u || liveName.length > 0 || mergedUnread !== s.unread) {
          const resolvedTitle = liveName.length > 0
            ? liveName
            : (u && u.title.length > 0 ? u.title : s.title);
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: resolvedTitle,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: u && u.agent.length > 0 ? u.agent : s.agent,
            status: u ? u.status : s.status,
            preview: u && u.preview.length > 0 ? u.preview : s.preview,
            updatedAt: u && u.updatedAt > 0 ? u.updatedAt : s.updatedAt,
            unread: mergedUnread
          });
        } else {
          nextSessions.push(s);
        }
      }
      merged.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    return this.sortWorkspaceGroups(merged);
  }

  private async refreshSessions(silent: boolean): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    if (this.rpcClient.getSnapshot().state !== 'connected') {
      this.pendingRefreshAfterReconnect = true;
      this.isRefreshing = false;
      return;
    }
    if (this.refreshInFlight) {
      this.pendingRefreshAfterReconnect = true;
      return;
    }
    this.refreshInFlight = true;
    const reqGeneration = this.rpcClient.getSnapshot().generation;
    if (!silent) {
      this.isRefreshing = true;
    }
    try {
      const data = await OrcaNativeService.loadWorkspacesAndSessions(this.rpcClient);
      // Ignore stale result if connection rotated or dropped mid-request
      const currentSnap = this.rpcClient.getSnapshot();
      if (currentSnap.state !== 'connected' || currentSnap.generation !== reqGeneration) {
        this.pendingRefreshAfterReconnect = true;
        return;
      }
      // Preserve user collapse state and previously known live status timestamps
      const expandedById: Map<string, boolean> = new Map();
      for (let i = 0; i < this.groups.length; i++) {
        expandedById.set(this.groups[i].worktreeId, this.groups[i].expanded);
      }
      for (let i = 0; i < data.groups.length; i++) {
        const g = data.groups[i];
        const prev = expandedById.get(g.worktreeId);
        if (prev !== undefined) {
          g.expanded = prev;
        }
      }
      const mergedGroups = this.mergeLiveStatusIntoGroups(data.groups);
      HostSessionManager.getInstance().rememberSessionMetas(data.sessions);
      this.worktrees = data.worktrees;
      this.groups = mergedGroups;
      this.totalSessions = data.sessions.length;
      this.pendingRefreshAfterReconnect = false;
      this.persistWorkspaceSnapshot(mergedGroups, data.worktrees, data.sessions.length);
    } catch (e) {
      this.appendLog(`Refresh sessions failed: ${(e as Error).message}`);
      if (this.rpcClient && this.rpcClient.getSnapshot().state !== 'connected') {
        this.pendingRefreshAfterReconnect = true;
      }
    } finally {
      this.refreshInFlight = false;
      this.isRefreshing = false;
      if (this.pendingRefreshAfterReconnect && this.rpcClient && this.rpcClient.getSnapshot().state === 'connected') {
        this.pendingRefreshAfterReconnect = false;
        this.refreshSessions(true);
      }
    }
  }

  private scheduleSilentRefreshFromTabs(): void {
    if (this.tabsRefreshTimer >= 0) {
      clearTimeout(this.tabsRefreshTimer);
    }
    this.tabsRefreshTimer = setTimeout(() => {
      this.tabsRefreshTimer = -1;
      if (this.rpcClient && this.phase === 'ready') {
        this.refreshSessions(true);
      }
    }, 450);
  }

  private startStatusSubscription(): void {
    if (!this.rpcClient) {
      return;
    }
    if (this.statusSubId.length > 0) {
      this.rpcClient.unsubscribe(this.statusSubId);
      this.statusSubId = '';
    }
    if (this.tabsSubId.length > 0) {
      this.rpcClient.unsubscribe(this.tabsSubId);
      this.tabsSubId = '';
    }
    this.statusSubId = OrcaNativeService.subscribeAgentSessionStatus(this.rpcClient, {
      onSnapshot: (updates: AgentStatusUpdate[]) => {
        this.applyStatusUpdates(updates);
      },
      onStatus: (update: AgentStatusUpdate) => {
        this.applyStatusUpdates([update]);
      },
      onRemoved: (sessionIds: string[]) => {
        this.removeSessionsByIds(sessionIds);
      },
      onConversationNames: (namesBySessionId: Map<string, string>) => {
        this.applyConversationNames(namesBySessionId);
      }
    });
    this.tabsSubId = OrcaNativeService.subscribeAllSessionTabs(this.rpcClient, () => {
      this.scheduleSilentRefreshFromTabs();
    });
  }

  private applyConversationNames(namesBySessionId: Map<string, string>): void {
    if (namesBySessionId.size === 0) {
      return;
    }
    namesBySessionId.forEach((name: string, sid: string) => {
      if (sid.length > 0 && name.length > 0) {
        this.conversationNameBySessionId.set(sid, name);
      }
    });
    let changed = false;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        const nextTitle = s.sessionId.length > 0 ? namesBySessionId.get(s.sessionId) : undefined;
        if (nextTitle && nextTitle.length > 0 && nextTitle !== s.title) {
          changed = true;
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: nextTitle,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: s.agent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread: s.unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (changed) {
      this.groups = nextGroups;
      this.persistWorkspaceSnapshot(nextGroups, this.worktrees, this.totalSessions);
    }
  }

  private applyStatusUpdates(updates: AgentStatusUpdate[]): void {
    if (updates.length === 0) {
      return;
    }
    const updateById: Map<string, AgentStatusUpdate> = new Map();
    for (let i = 0; i < updates.length; i++) {
      const u = updates[i];
      updateById.set(u.sessionId, u);
      this.liveStatusBySessionId.set(u.sessionId, u);
    }
    let changed = false;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        const u = s.sessionId.length > 0 ? updateById.get(s.sessionId) : undefined;
        if (u) {
          changed = true;
          const liveName = this.conversationNameBySessionId.get(s.sessionId) ?? '';
          const nextTitle = liveName.length > 0 ? liveName : (u.title.length > 0 ? u.title : s.title);
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: nextTitle,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: u.agent.length > 0 ? u.agent : s.agent,
            status: u.status,
            preview: u.preview.length > 0 ? u.preview : s.preview,
            updatedAt: u.updatedAt > 0 ? u.updatedAt : s.updatedAt,
            unread: s.unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (changed) {
      const sorted = this.sortWorkspaceGroups(nextGroups);
      this.groups = sorted;
      this.persistWorkspaceSnapshot(sorted, this.worktrees, this.totalSessions);
    }
  }

  private removeSessionsByIds(sessionIds: string[]): void {
    const idSet: Set<string> = new Set(sessionIds);
    const nextGroups: NativeWorkspaceGroup[] = [];
    let count = 0;
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const kept = g.sessions.filter((s: NativeSessionSummary) => !idSet.has(s.sessionId));
      count += kept.length;
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: kept,
        expanded: g.expanded
      });
    }
    this.groups = nextGroups;
    this.totalSessions = count;
  }

  private getFilteredGroups(): NativeWorkspaceGroup[] {
    const q = this.searchText.trim().toLowerCase();
    const out: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const groupMatched =
        q.length > 0 &&
        (g.repoName.toLowerCase().includes(q) ||
          g.worktreeName.toLowerCase().includes(q) ||
          g.branch.toLowerCase().includes(q));

      const filteredSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (this.filterMode === 'chat' && s.kind !== 'agent-chat') {
          continue;
        }
        if (this.filterMode === 'terminal' && s.kind !== 'terminal') {
          continue;
        }
        if (this.filterMode === 'active' && s.status !== 'working' && s.status !== 'attention') {
          continue;
        }
        if (q.length > 0 && !groupMatched) {
          const agentTitle = this.resolveSessionAgentTitle(s.agent).toLowerCase();
          const hit =
            s.title.toLowerCase().includes(q) ||
            s.preview.toLowerCase().includes(q) ||
            s.agent.toLowerCase().includes(q) ||
            (agentTitle.length > 0 && agentTitle.includes(q));
          if (!hit) {
            continue;
          }
        }
        filteredSessions.push(s);
      }

      const keepEmptyGroup =
        this.filterMode === 'all' && (q.length === 0 || groupMatched);
      if (filteredSessions.length > 0 || keepEmptyGroup) {
        out.push({
          worktreeId: g.worktreeId,
          worktreeSelector: g.worktreeSelector,
          repoName: g.repoName,
          worktreeName: g.worktreeName,
          branch: g.branch,
          worktreePath: g.worktreePath,
          sessions: filteredSessions,
          expanded: g.expanded
        });
      }
    }
    return out;
  }

  private toggleGroupExpanded(worktreeId: string): void {
    const next: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      next.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: g.sessions,
        expanded: g.worktreeId === worktreeId ? !g.expanded : g.expanded
      });
    }
    this.groups = next;
  }

  private showToast(message: string, duration: number = 2200): void {
    try {
      promptAction.showToast({ message, duration });
    } catch {
      // ignore
    }
  }

  private countUnreadSessions(): number {
    let count = 0;
    for (let i = 0; i < this.groups.length; i++) {
      const sessions = this.groups[i].sessions;
      for (let j = 0; j < sessions.length; j++) {
        if (sessions[j].unread) {
          count += 1;
        }
      }
    }
    return count;
  }

  private updateSessionLocally(
    targetKey: string,
    nextTitle: string | null,
    nextUnread: boolean | null
  ): void {
    let changed = false;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.key === targetKey) {
          changed = true;
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: nextTitle !== null ? nextTitle : s.title,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: s.agent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread: nextUnread !== null ? nextUnread : s.unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (changed) {
      this.groups = nextGroups;
      this.persistWorkspaceSnapshot(nextGroups, this.worktrees, this.totalSessions);
    }
  }

  private removeSessionByKey(targetKey: string): void {
    this.localTerminalUnreadKeys.delete(targetKey);
    const nextGroups: NativeWorkspaceGroup[] = [];
    let count = 0;
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const kept = g.sessions.filter((s: NativeSessionSummary) => s.key !== targetKey);
      count += kept.length;
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: kept,
        expanded: g.expanded
      });
    }
    this.groups = nextGroups;
    this.totalSessions = count;
    this.persistWorkspaceSnapshot(nextGroups, this.worktrees, count);
  }

  private openSessionActions(session: NativeSessionSummary): void {
    this.activeActionSession = session;
    this.showSessionActionSheet = true;
  }

  private openRenameDialogForActiveSession(): void {
    if (!this.activeActionSession) {
      return;
    }
    this.renameInputText = this.activeActionSession.title;
    this.showSessionActionSheet = false;
    this.showRenameModal = true;
  }

  private openDeleteConfirmForActiveSession(): void {
    if (!this.activeActionSession) {
      return;
    }
    this.showSessionActionSheet = false;
    this.showDeleteConfirmModal = true;
  }

  private async handleConfirmRename(): Promise<void> {
    if (!this.rpcClient || !this.activeActionSession || this.isMutatingSession) {
      return;
    }
    const target = this.activeActionSession;
    const newName = this.renameInputText.trim();
    if (newName.length === 0) {
      this.showToast('请输入新的会话名称');
      return;
    }
    this.isMutatingSession = true;
    try {
      await OrcaNativeService.renameSession(this.rpcClient, target, newName);
      if (target.sessionId.length > 0) {
        this.conversationNameBySessionId.set(target.sessionId, newName);
      }
      this.updateSessionLocally(target.key, newName, null);
      this.showRenameModal = false;
      this.activeActionSession = null;
      this.showToast('已重命名会话');
    } catch (e) {
      this.showToast(`重命名失败：${(e as Error).message}`, 2800);
    } finally {
      this.isMutatingSession = false;
    }
  }

  private async handleMarkActiveSessionUnread(): Promise<void> {
    if (!this.rpcClient || !this.activeActionSession || this.isMutatingSession) {
      return;
    }
    const target = this.activeActionSession;
    const paneKey = target.paneKey || (target.sessionId.length > 0 ? `agent-session:${target.sessionId}` : (target.tabId || target.terminalHandle));
    this.showSessionActionSheet = false;
    this.activeActionSession = null;
    if (target.kind === 'terminal') {
      this.localTerminalUnreadKeys.add(target.key);
    }
    this.updateSessionLocally(target.key, null, true);
    try {
      const ok = await OrcaNativeService.setSessionsRead(
        this.rpcClient,
        [paneKey],
        false
      );
      this.showToast(ok ? '已标为未读' : '同步未读状态失败');
    } catch (e) {
      this.showToast(`同步未读状态失败：${(e as Error).message}`);
    }
  }

  private async handleMarkAllRead(): Promise<void> {
    if (!this.rpcClient || this.isMutatingSession) {
      return;
    }
    const paneKeys: string[] = [];
    let unreadCount = 0;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g = this.groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.unread) {
          unreadCount += 1;
          const pk = s.paneKey || (s.sessionId.length > 0 ? `agent-session:${s.sessionId}` : (s.tabId || s.terminalHandle));
          if (pk.length > 0) {
            paneKeys.push(pk);
          }
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: s.title,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: s.agent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread: false
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (unreadCount === 0) {
      return;
    }
    this.localTerminalUnreadKeys.clear();
    this.groups = nextGroups;
    this.persistWorkspaceSnapshot(nextGroups, this.worktrees, this.totalSessions);
    try {
      const ok = paneKeys.length > 0
        ? await OrcaNativeService.setSessionsRead(this.rpcClient, paneKeys, true, Date.now())
        : true;
      this.showToast(ok ? '已全部标为已读' : '同步已读状态失败');
    } catch (e) {
      this.showToast(`同步已读失败：${(e as Error).message}`);
    }
  }

  private async handleConfirmDeleteSession(): Promise<void> {
    if (!this.rpcClient || !this.activeActionSession || this.isMutatingSession) {
      return;
    }
    const target = this.activeActionSession;
    this.isMutatingSession = true;
    try {
      await OrcaNativeService.deleteAgentSession(this.rpcClient, target);
      if (target.sessionId.length > 0) {
        this.liveStatusBySessionId.delete(target.sessionId);
        this.conversationNameBySessionId.delete(target.sessionId);
      }
      this.showDeleteConfirmModal = false;
      this.activeActionSession = null;
      this.removeSessionByKey(target.key);
      this.showToast('已删除会话');
      this.refreshSessions(true);
    } catch (e) {
      this.showToast(`删除失败：${(e as Error).message}`, 2800);
    } finally {
      this.isMutatingSession = false;
    }
  }

  private openSession(session: NativeSessionSummary): void {
    this.localTerminalUnreadKeys.delete(session.key);
    if (session.unread) {
      this.updateSessionLocally(session.key, null, false);
    }
    if (this.rpcClient) {
      const pk = session.paneKey || (session.sessionId.length > 0 ? `agent-session:${session.sessionId}` : (session.tabId || session.terminalHandle));
      if (pk.length > 0) {
        OrcaNativeService.setSessionsRead(this.rpcClient, [pk], true, Date.now()).catch(() => {});
      }
    }
    const params: NativeChatRouteParams = {
      hostId: this.hostId,
      kind: session.kind,
      title: session.title,
      worktreeId: session.worktreeId,
      worktreeSelector: session.worktreeSelector,
      worktreeName: session.worktreeName,
      worktreePath: session.worktreePath,
      repoName: session.repoName,
      sessionId: session.sessionId,
      terminalHandle: session.terminalHandle,
      tabId: session.tabId,
      agent: session.agent
    };
    router.pushUrl({
      url: 'pages/NativeChatPage',
      params: params
    });
  }

  private sessionAgentKey(agent: string): string {
    const normalized = agent.trim().toLowerCase();
    if (normalized === 'antigravity' || normalized === 'ant' || normalized === 'agy') {
      return 'antigravity';
    }
    if (normalized === 'codex') {
      return 'codex';
    }
    return '';
  }

  private resolveSessionAgentTitle(agent: string): string {
    const key = this.sessionAgentKey(agent);
    if (key === 'antigravity') {
      return 'Antigravity';
    }
    if (key === 'codex') {
      return 'Codex';
    }
    return '';
  }

  private formatAgentDisplayName(agent: string): string {
    const brandTitle = this.resolveSessionAgentTitle(agent);
    if (brandTitle.length > 0) {
      return brandTitle;
    }
    return agent;
  }

  private formatActionSessionSubtitle(session: NativeSessionSummary): string {
    const parts: string[] = [];
    if (session.subtitle.trim().length > 0) {
      parts.push(session.subtitle.trim());
    }
    const agentLabel = this.formatAgentDisplayName(session.agent).trim();
    if (agentLabel.length > 0) {
      parts.push(agentLabel);
    }
    return parts.join(' · ');
  }

  private openCreateSheetForGroup(group: NativeWorkspaceGroup): void {
    this.createWorktreeId = group.worktreeId;
    this.createWorktreeSelector = group.worktreeSelector;
    this.createWorktreeName = group.worktreeName;
    this.createWorktreePath = group.worktreePath;
    this.createRepoName = group.repoName;
    this.createAgent = 'antigravity';
    this.showCreateSheet = true;
  }

  private async handleCreateSession(): Promise<void> {
    if (!this.rpcClient || this.isCreating || this.createWorktreeSelector.length === 0) {
      return;
    }
    this.isCreating = true;
    try {
      const created = await OrcaNativeService.createNewSession(
        this.rpcClient,
        this.createWorktreeSelector,
        this.createAgent
      );
      this.showCreateSheet = false;
      const params: NativeChatRouteParams = {
        hostId: this.hostId,
        kind: created.kind,
        title: `${this.formatAgentDisplayName(this.createAgent)} 新对话`,
        worktreeId: this.createWorktreeId,
        worktreeSelector: this.createWorktreeSelector,
        worktreeName: this.createWorktreeName,
        worktreePath: this.createWorktreePath,
        repoName: this.createRepoName,
        sessionId: created.sessionId,
        terminalHandle: created.terminalHandle,
        tabId: created.tabId,
        agent: this.createAgent
      };
      router.pushUrl({
        url: 'pages/NativeChatPage',
        params: params
      });
    } catch (e) {
      try {
        promptAction.showToast({ message: `新建失败：${(e as Error).message}` });
      } catch {
        // ignore
      }
    } finally {
      this.isCreating = false;
    }
  }

  private openAddProjectSheet(): void {
    this.addProjectMode = 'existing';
    this.addProjectDisplayName = '';
    this.createProjectName = '';
    this.createProjectKind = 'git';
    this.cloneRepoUrl = '';
    this.cloneFolderName = '';
    this.showDirBrowser = false;
    this.browseError = '';
    this.showAddProjectSheet = true;
    this.preloadDefaultProjectParent();
  }

  private async preloadDefaultProjectParent(): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    try {
      const defParent = await OrcaNativeService.getDefaultCreateParent(this.rpcClient);
      if (defParent.length > 0) {
        if (this.createProjectParentPath.length === 0) {
          this.createProjectParentPath = defParent;
        }
        if (this.cloneDestination.length === 0) {
          this.cloneDestination = defParent;
        }
        if (this.addProjectPath.length === 0) {
          this.addProjectPath = defParent;
        }
      }
    } catch {
      // optional hint only
    }
  }

  private getCurrentActiveProjectPath(): string {
    if (this.addProjectMode === 'create') {
      return this.createProjectParentPath;
    }
    if (this.addProjectMode === 'clone') {
      return this.cloneDestination;
    }
    return this.addProjectPath;
  }

  private applySelectedRemotePath(selectedPath: string): void {
    if (this.addProjectMode === 'create') {
      this.createProjectParentPath = selectedPath;
    } else if (this.addProjectMode === 'clone') {
      this.cloneDestination = selectedPath;
    } else {
      this.addProjectPath = selectedPath;
    }
    this.showDirBrowser = false;
  }

  private isWindowsDriveRoot(p: string): boolean {
    return /^[A-Za-z]:[\\/]?$/.test(p.trim());
  }

  private isWindowsPath(p: string): boolean {
    return this.browsePathFlavor === 'win32' || /^[A-Za-z]:[\\/]/.test(p.trim()) || p.includes('\\');
  }

  private joinRemotePath(basePath: string, childName: string): string {
    if (this.isWindowsDriveRoot(childName)) {
      return childName.endsWith('\\') ? childName : `${childName}\\`;
    }
    const win = this.isWindowsPath(basePath);
    if (win && (basePath === '/' || basePath === '\\' || basePath.length === 0)) {
      return childName;
    }
    const sep = win ? '\\' : '/';
    if (basePath.length === 0) {
      return childName;
    }
    if (basePath.endsWith('/') || basePath.endsWith('\\')) {
      return `${basePath}${childName}`;
    }
    return `${basePath}${sep}${childName}`;
  }

  private parentRemotePath(currentPath: string): string {
    const trimmed = currentPath.trim();
    if (trimmed.length === 0 || trimmed === '/' || trimmed === '\\') {
      return '/';
    }
    const win = this.isWindowsPath(trimmed);
    if (win) {
      if (this.isWindowsDriveRoot(trimmed)) {
        return '/';
      }
      const normalized = (trimmed.endsWith('\\') || trimmed.endsWith('/'))
        ? trimmed.slice(0, trimmed.length - 1)
        : trimmed;
      const sepIdx = Math.max(normalized.lastIndexOf('\\'), normalized.lastIndexOf('/'));
      if (sepIdx < 0) {
        return '/';
      }
      const parent = normalized.slice(0, sepIdx);
      if (/^[A-Za-z]:$/.test(parent)) {
        return `${parent}\\`;
      }
      return parent.length > 0 ? parent : '/';
    }
    if (trimmed.length <= 1) {
      return '/';
    }
    const normalized = trimmed.endsWith('/') ? trimmed.slice(0, trimmed.length - 1) : trimmed;
    const slashIdx = normalized.lastIndexOf('/');
    if (slashIdx <= 0) {
      return '/';
    }
    return normalized.slice(0, slashIdx);
  }

  private isVirtualDriveRoot(): boolean {
    return this.browsePathFlavor === 'win32' && (this.browseCurrentPath === '/' || this.browseCurrentPath === '\\');
  }

  private canBrowseParent(): boolean {
    if (this.isBrowsingDir || this.browseCurrentPath.length === 0) {
      return false;
    }
    if (this.browseCurrentPath === '/' || this.browseCurrentPath === '\\') {
      return false;
    }
    return true;
  }

  private async loadRemoteDir(targetPath: string, allowFallback: boolean = false): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    this.isBrowsingDir = true;
    this.browseError = '';
    this.browseSearchText = '';
    try {
      const candidates: string[] = [targetPath];
      if (allowFallback && targetPath.trim().length > 0) {
        let cur = targetPath.trim();
        for (let hop = 0; hop < 4; hop++) {
          const parent = this.parentRemotePath(cur);
          if (parent === cur || parent === '/' || candidates.includes(parent)) {
            break;
          }
          candidates.push(parent);
          cur = parent;
        }
        if (!candidates.includes('')) {
          candidates.push('');
        }
      }

      let lastErrMsg = '无法读取目录';
      for (let i = 0; i < candidates.length; i++) {
        try {
          const res = await OrcaNativeService.browseServerDir(this.rpcClient, candidates[i]);
          this.browseCurrentPath = res.resolvedPath;
          this.browsePathFlavor = res.pathFlavor;
          this.browseIsGitRepo = res.isGitRepo;
          this.browseEntries = res.entries;
          this.browseError = '';
          return;
        } catch (e) {
          lastErrMsg = (e as Error).message || '无法读取目录';
          const isMissing =
            lastErrMsg.includes('ENOENT') ||
            lastErrMsg.includes('ENOTDIR') ||
            lastErrMsg.includes('not a directory') ||
            lastErrMsg.includes('no such file');
          if (!allowFallback || !isMissing) {
            break;
          }
        }
      }
      this.browseError = lastErrMsg;
    } finally {
      this.isBrowsingDir = false;
    }
  }

  private openDirBrowserModal(): void {
    this.browseSearchText = '';
    this.browseError = '';
    this.showDirBrowser = true;
    const initialPath = this.getCurrentActiveProjectPath().trim();
    this.loadRemoteDir(initialPath, true);
  }

  private getBrowseBreadcrumbs(): DirBreadcrumb[] {
    const out: DirBreadcrumb[] = [];
    const cur = this.browseCurrentPath.trim();
    if (this.browsePathFlavor === 'win32') {
      out.push({ label: '此电脑', path: '/' });
      if (cur.length === 0 || cur === '/' || cur === '\\') {
        return out;
      }
      const normalized = cur.replace(/\//g, '\\');
      const m = /^([A-Za-z]:)\\?(.*)$/.exec(normalized);
      if (m) {
        const driveRoot = `${m[1]}\\`;
        out.push({ label: driveRoot, path: driveRoot });
        const rest = m[2];
        if (rest.length > 0) {
          const parts = rest.split('\\');
          let acc = driveRoot;
          for (let i = 0; i < parts.length; i++) {
            const seg = parts[i].trim();
            if (seg.length === 0) {
              continue;
            }
            acc = acc.endsWith('\\') ? `${acc}${seg}` : `${acc}\\${seg}`;
            out.push({ label: seg, path: acc });
          }
        }
      } else {
        out.push({ label: cur, path: cur });
      }
      return out;
    }

    out.push({ label: '/', path: '/' });
    if (cur.length === 0 || cur === '/') {
      return out;
    }
    const parts = cur.split('/');
    let acc = '';
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i].trim();
      if (seg.length === 0) {
        continue;
      }
      acc = `${acc}/${seg}`;
      out.push({ label: seg, path: acc });
    }
    return out;
  }

  private getFilteredBrowseEntries(): ServerDirEntry[] {
    const q = this.browseSearchText.trim().toLowerCase();
    if (q.length === 0) {
      return this.browseEntries;
    }
    const out: ServerDirEntry[] = [];
    for (let i = 0; i < this.browseEntries.length; i++) {
      const item = this.browseEntries[i];
      if (item.name.toLowerCase().includes(q)) {
        out.push(item);
      }
    }
    return out;
  }

  private looksLikeDirectPathInput(): boolean {
    const q = this.browseSearchText.trim();
    return q.length >= 2 && (q.includes('/') || q.includes('\\') || /^[A-Za-z]:/.test(q));
  }

  private async handleSubmitProject(): Promise<void> {
    if (!this.rpcClient || this.isSubmittingProject) {
      return;
    }
    this.isSubmittingProject = true;
    try {
      let addedName = '';
      if (this.addProjectMode === 'existing') {
        const res = await OrcaNativeService.addExistingProject(
          this.rpcClient,
          this.addProjectPath,
          this.addProjectDisplayName
        );
        addedName = res.name;
      } else if (this.addProjectMode === 'create') {
        const res = await OrcaNativeService.createNewProject(
          this.rpcClient,
          this.createProjectParentPath,
          this.createProjectName,
          this.createProjectKind
        );
        addedName = res.name;
      } else {
        const res = await OrcaNativeService.cloneGitProject(
          this.rpcClient,
          this.cloneRepoUrl,
          this.cloneDestination,
          this.cloneFolderName
        );
        addedName = res.name;
      }
      this.showAddProjectSheet = false;
      this.showDirBrowser = false;
      try {
        promptAction.showToast({ message: `已添加项目：${addedName}` });
      } catch {
        // ignore
      }
      await this.refreshSessions(false);
    } catch (e) {
      try {
        promptAction.showToast({ message: `添加失败：${(e as Error).message}`, duration: 2800 });
      } catch {
        // ignore
      }
    } finally {
      this.isSubmittingProject = false;
    }
  }

  private addProjectSubmitLabel(): string {
    if (this.addProjectMode === 'create') {
      return this.isSubmittingProject ? '正在创建...' : '创建并添加';
    }
    if (this.addProjectMode === 'clone') {
      return this.isSubmittingProject ? '正在克隆...' : '克隆并添加';
    }
    return this.isSubmittingProject ? '正在添加...' : '添加项目';
  }

  private workspaceGroupRenderKey(group: NativeWorkspaceGroup): string {
    let key = `${group.worktreeId}_${group.sessions.length}_${group.expanded}_${this.colorScheme}`;
    for (let i = 0; i < group.sessions.length; i++) {
      const s = group.sessions[i];
      key += `|${s.key}:${s.agent}:${s.status}:${s.updatedAt}:${s.unread ? '1' : '0'}:${s.title}:${s.preview.length}`;
    }
    return key;
  }

  private formatRelativeTime(ts: number): string {
    if (!ts || ts <= 0) {
      return '';
    }
    const diff = Math.floor((Date.now() - ts) / 1000);
    if (diff < 60) {
      return '刚刚';
    }
    if (diff < 3600) {
      return `${Math.floor(diff / 60)} 分钟前`;
    }
    if (diff < 86400) {
      return `${Math.floor(diff / 3600)} 小时前`;
    }
    return `${Math.floor(diff / 86400)} 天前`;
  }

  private statusDotColor(status: NativeSessionStatus): string {
    if (status === 'working') {
      return '#3FB950';
    }
    if (status === 'attention') {
      return '#D29922';
    }
    if (status === 'error') {
      return '#F85149';
    }
    if (status === 'sleeping') {
      return '#484F58';
    }
    return '#6E7681';
  }

  private statusLabel(status: NativeSessionStatus): string {
    if (status === 'working') {
      return '进行中';
    }
    if (status === 'attention') {
      return '待确认';
    }
    if (status === 'error') {
      return '异常';
    }
    if (status === 'sleeping') {
      return '休眠';
    }
    return '空闲';
  }

  private connectionBadgeText(): string {
    if (this.connectionState === 'connected') {
      if (this.activePath === 'relay') {
        return this.viaProxy ? '已连接 · Cloud Relay（经代理）' : '已连接 · Cloud Relay';
      }
      if (this.activePath === 'tailscale') {
        return '已连接 · Tailscale';
      }
      if (this.endpointScope === 'public') {
        return this.viaProxy ? '已连接 · 公网（经代理）' : '已连接 · 公网直连';
      }
      return '已连接 · 局域网';
    }
    if (this.connectionState === 'reconnecting') {
      return '重连中...';
    }
    if (this.connectionState === 'connecting' || this.connectionState === 'handshaking') {
      return '连接中...';
    }
    return '已断开';
  }

  @Builder
  private buildFilterPill(label: string, mode: SessionFilter) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.filterMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.filterMode === mode ? this.theme().buttonPrimaryText : this.theme().textMuted)
      .backgroundColor(this.filterMode === mode ? this.theme().buttonPrimaryBg : this.theme().cardBg)
      .borderRadius(16)
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .border({ width: 1, color: this.filterMode === mode ? this.theme().buttonPrimaryBg : this.theme().border })
      .onClick(() => {
        this.filterMode = mode;
      })
  }

  @Builder
  private buildAddProjectModeTab(label: string, mode: AddProjectMode) {
    Button(label)
      .layoutWeight(1)
      .height(36)
      .fontSize(13)
      .fontWeight(this.addProjectMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.addProjectMode === mode ? '#FFFFFF' : this.theme().textSecondary)
      .backgroundColor(this.addProjectMode === mode ? this.theme().accent : this.theme().buttonSecondaryBg)
      .borderRadius(9)
      .border({ width: 1, color: this.addProjectMode === mode ? this.theme().accent : this.theme().border })
      .onClick(() => {
        this.addProjectMode = mode;
        this.showDirBrowser = false;
      })
  }

  @Builder
  private buildDirBrowserModal() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.theme().scrimBg)
        .onClick(() => {
          this.showDirBrowser = false;
        })

      Column({ space: 10 }) {
        // Modal Header
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('选择主机目录')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
            Text('点击文件夹逐级进入，确认后点底部「选择当前目录」')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button('关闭')
            .fontSize(13)
            .fontColor(this.theme().textMuted)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(8)
            .height(30)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              this.showDirBrowser = false;
            })
        }
        .width('100%')

        // Breadcrumb bar
        Scroll() {
          Row({ space: 4 }) {
            ForEach(this.getBrowseBreadcrumbs(), (crumb: DirBreadcrumb, idx: number) => {
              Row({ space: 4 }) {
                if (idx > 0) {
                  Text('›')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                }
                Text(crumb.label)
                  .fontSize(12)
                  .fontWeight(idx === this.getBrowseBreadcrumbs().length - 1 ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(
                    idx === this.getBrowseBreadcrumbs().length - 1
                      ? this.theme().accentSoftText
                      : this.theme().textSecondary
                  )
                  .backgroundColor(
                    idx === this.getBrowseBreadcrumbs().length - 1
                      ? this.theme().accentSoftBg
                      : this.theme().cardBg
                  )
                  .borderRadius(6)
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .onClick(() => {
                    if (!this.isBrowsingDir) {
                      this.loadRemoteDir(crumb.path, false);
                    }
                  })
              }
            }, (crumb: DirBreadcrumb, idx: number) => `${idx}_${crumb.path}_${this.colorScheme}`)
          }
          .padding({ top: 2, bottom: 2 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')

        // Search input
        Row({ space: 8 }) {
          TextInput({ placeholder: '搜索当前目录文件夹，或输入路径跳转...', text: this.browseSearchText })
            .placeholderColor(this.theme().textMuted)
            .fontColor(this.theme().textPrimary)
            .fontSize(13)
            .backgroundColor(this.theme().inputBg)
            .borderRadius(10)
            .border({ width: 1, color: this.theme().border })
            .height(38)
            .layoutWeight(1)
            .padding({ left: 12, right: 12 })
            .onChange((val: string) => {
              this.browseSearchText = val;
            })
            .onSubmit(() => {
              if (this.looksLikeDirectPathInput()) {
                this.loadRemoteDir(this.browseSearchText.trim(), false);
              }
            })

          if (this.looksLikeDirectPathInput()) {
            Button('跳转')
              .fontSize(12)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().accent)
              .borderRadius(10)
              .height(38)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.loadRemoteDir(this.browseSearchText.trim(), false);
              })
          } else if (this.browseSearchText.length > 0) {
            Button('清空')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(10)
              .height(38)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                this.browseSearchText = '';
              })
          }
        }
        .width('100%')

        // Quick navigation actions + count
        Row({ space: 6 }) {
          Button('‹ 上一级')
            .fontSize(12)
            .fontColor(this.theme().textPrimary)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(8)
            .height(30)
            .padding({ left: 10, right: 10 })
            .enabled(this.canBrowseParent())
            .onClick(() => {
              this.loadRemoteDir(this.parentRemotePath(this.browseCurrentPath), false);
            })

          Button('主目录')
            .fontSize(12)
            .fontColor(this.theme().textPrimary)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(8)
            .height(30)
            .padding({ left: 10, right: 10 })
            .enabled(!this.isBrowsingDir)
            .onClick(() => {
              this.loadRemoteDir('', false);
            })

          if (this.browsePathFlavor === 'win32') {
            Button('盘符')
              .fontSize(12)
              .fontColor(this.theme().textPrimary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(8)
              .height(30)
              .padding({ left: 10, right: 10 })
              .enabled(!this.isBrowsingDir)
              .onClick(() => {
                this.loadRemoteDir('/', false);
              })
          }

          Blank()

          Text(
            this.browseSearchText.trim().length > 0
              ? `匹配 ${this.getFilteredBrowseEntries().length}/${this.browseEntries.length}`
              : `共 ${this.browseEntries.length} 项`
          )
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')

        // Dedicated directory List (single scroll container, full-row drill-down)
        if (this.isBrowsingDir) {
          Column({ space: 10 }) {
            LoadingProgress()
              .width(28)
              .height(28)
              .color(this.theme().accent)
            Text('正在读取主机目录...')
              .fontSize(13)
              .fontColor(this.theme().textMuted)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else if (this.browseError.length > 0) {
          Column({ space: 10 }) {
            Text(this.browseError)
              .fontSize(13)
              .fontColor(this.theme().dangerSoftText)
              .textAlign(TextAlign.Center)
              .width('100%')
              .padding(12)
              .backgroundColor(this.theme().dangerSoftBg)
              .borderRadius(10)

            Row({ space: 10 }) {
              Button('返回主目录 (~)')
                .fontSize(13)
                .fontColor(this.theme().accentSoftText)
                .backgroundColor(this.theme().accentSoftBg)
                .borderRadius(8)
                .height(34)
                .padding({ left: 14, right: 14 })
                .onClick(() => {
                  this.loadRemoteDir('', false);
                })

              if (this.browsePathFlavor === 'win32') {
                Button('查看所有盘符')
                  .fontSize(13)
                  .fontColor(this.theme().textPrimary)
                  .backgroundColor(this.theme().buttonSecondaryBg)
                  .borderRadius(8)
                  .height(34)
                  .padding({ left: 14, right: 14 })
                  .onClick(() => {
                    this.loadRemoteDir('/', false);
                  })
              }
            }
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else if (this.getFilteredBrowseEntries().length === 0) {
          Column({ space: 8 }) {
            Text(this.browseSearchText.trim().length > 0 ? '没有匹配的文件夹' : '当前目录下没有子文件夹')
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
            if (this.browseSearchText.trim().length === 0 && !this.isVirtualDriveRoot()) {
              Text('你可以直接点击下方「选择当前目录」使用此文件夹')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else {
          List({ space: 6 }) {
            ForEach(this.getFilteredBrowseEntries(), (entry: ServerDirEntry) => {
              ListItem() {
                Row({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.folder'))
                    .fontSize(20)
                    .fontColor([entry.isGitRepo ? this.theme().accent : this.theme().textMuted])

                  Text(entry.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.theme().textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)

                  if (entry.isGitRepo) {
                    Text('Git')
                      .fontSize(10)
                      .fontColor(this.theme().greenSoftText)
                      .backgroundColor(this.theme().greenSoftBg)
                      .borderRadius(5)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  }

                  Text('›')
                    .fontSize(20)
                    .fontColor(this.theme().textMuted)
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 12, bottom: 12 })
                .backgroundColor(this.theme().cardBg)
                .borderRadius(10)
                .border({ width: 1, color: this.theme().border })
                .onClick(() => {
                  this.loadRemoteDir(this.joinRemotePath(this.browseCurrentPath, entry.name), false);
                })
              }
            }, (entry: ServerDirEntry) => `${this.browseCurrentPath}_${entry.name}_${this.colorScheme}`)
          }
          .width('100%')
          .layoutWeight(1)
        }

        // Pinned footer: selected path preview + confirm CTA
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            Text(
              this.isVirtualDriveRoot()
                ? '请先点击上方盘符进入子目录'
                : (this.browseCurrentPath.length > 0 ? this.browseCurrentPath : '未选择目录')
            )
              .fontSize(12)
              .fontColor(this.isVirtualDriveRoot() ? this.theme().textMuted : this.theme().textSecondary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (this.browseIsGitRepo && !this.isVirtualDriveRoot()) {
              Text('Git 仓库')
                .fontSize(10)
                .fontColor(this.theme().greenSoftText)
                .backgroundColor(this.theme().greenSoftBg)
                .borderRadius(4)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
          }
          .width('100%')

          Button('选择当前目录')
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(
              this.browseCurrentPath.length > 0 && !this.isVirtualDriveRoot()
                ? this.theme().accent
                : this.theme().buttonSecondaryBg
            )
            .borderRadius(12)
            .enabled(this.browseCurrentPath.length > 0 && !this.isVirtualDriveRoot())
            .onClick(() => {
              this.applySelectedRemotePath(this.browseCurrentPath);
            })
        }
        .width('100%')
        .padding({ top: 8 })
        .border({ width: { top: 1 }, color: this.theme().border })
      }
      .width('100%')
      .height('86%')
      .padding({ left: 16, right: 16, top: 16, bottom: Math.max(24, this.navBarHeightVp + 12) })
      .backgroundColor(this.theme().sheetBg)
      .borderRadius({ topLeft: 20, topRight: 20 })
      .border({ width: { top: 1 }, color: this.theme().border })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildAgentOption(label: string, subtitle: string, value: string, iconRes: Resource, tintWithTheme: boolean) {
    Row({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (tintWithTheme) {
          Image(iconRes)
            .width(26)
            .height(26)
            .objectFit(ImageFit.Contain)
            .fillColor(this.theme().textPrimary)
        } else {
          Image(iconRes)
            .width(26)
            .height(26)
            .objectFit(ImageFit.Contain)
        }
      }
      .width(46)
      .height(46)
      .borderRadius(12)
      .backgroundColor(this.theme().subCardBg)
      .border({ width: 1, color: this.theme().border })

      Column({ space: 4 }) {
        Text(label)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
        Text(subtitle)
          .fontSize(12)
          .fontColor(this.theme().textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Stack({ alignContent: Alignment.Center }) {
        if (this.createAgent === value) {
          Text('✓')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
        }
      }
      .width(24)
      .height(24)
      .borderRadius(12)
      .backgroundColor(this.createAgent === value ? this.theme().accent : Color.Transparent)
      .border({
        width: this.createAgent === value ? 0 : 1.5,
        color: this.theme().border
      })
    }
    .width('100%')
    .constraintSize({ minHeight: 74 })
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(this.createAgent === value ? this.theme().accentSoftBg : this.theme().cardBg)
    .borderRadius(14)
    .border({
      width: this.createAgent === value ? 1.5 : 1,
      color: this.createAgent === value ? this.theme().accent : this.theme().border
    })
    .onClick(() => {
      this.createAgent = value;
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        // Header
        Row({ space: 10 }) {
          Button('‹')
            .fontSize(22)
            .fontColor(this.theme().textPrimary)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(18)
            .width(36)
            .height(36)
            .padding(0)
            .onClick(() => {
              router.back();
            })

          Column({ space: 2 }) {
            Text(this.hostName)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })

            Row({ space: 6 }) {
              Circle({ width: 7, height: 7 })
                .fill(this.connectionState === 'connected' ? '#3FB950' : '#D29922')
              Text(this.connectionBadgeText())
                .fontSize(12)
                .fontColor(this.theme().textMuted)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          if (this.phase === 'ready') {
            Button('+ 项目')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().greenSoftText)
              .backgroundColor(this.theme().greenSoftBg)
              .borderRadius(18)
              .height(36)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.openAddProjectSheet();
              })
          }

          Button({ type: ButtonType.Circle }) {
            if (this.isRefreshing) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(this.theme().accentSoftText)
            } else {
              SymbolGlyph($r('sys.symbol.arrow_clockwise'))
                .fontSize(18)
                .fontColor([this.theme().textPrimary])
            }
          }
          .backgroundColor(this.theme().buttonSecondaryBg)
          .width(36)
          .height(36)
          .onClick(() => {
            if (this.rpcClient && this.rpcClient.getSnapshot().state === 'connected') {
              this.refreshSessions(false);
            } else {
              this.connectAndLoad();
            }
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 10, bottom: 12 })

        if (this.phase === 'loading') {
          Column({ space: 14 }) {
            LoadingProgress()
              .width(36)
              .height(36)
              .color(this.theme().accent)
            Text(this.stageText)
              .fontSize(14)
              .fontColor(this.theme().textMuted)
              .textAlign(TextAlign.Center)
            Button(this.showLogs ? '隐藏日志' : '查看连接日志')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
              .backgroundColor(this.theme().cardBg)
              .borderRadius(8)
              .height(30)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.showLogs = !this.showLogs;
              })

            if (this.showLogs && this.logs.length > 0) {
              Scroll() {
                Column({ space: 4 }) {
                  ForEach(this.logs, (line: string, idx: number) => {
                    Text(line)
                      .fontSize(11)
                      .fontColor(this.theme().textSecondary)
                      .fontFamily('monospace')
                      .width('100%')
                  }, (_line: string, idx: number) => `${idx}`)
                }
                .width('100%')
                .padding(10)
              }
              .width('92%')
              .height(220)
              .backgroundColor(this.theme().cardBg)
              .borderRadius(10)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else if (this.phase === 'error') {
          Column({ space: 14 }) {
            Text('连接桌面主机失败')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)

            Text(this.errorMessage)
              .fontSize(13)
              .fontColor(this.theme().dangerSoftText)
              .textAlign(TextAlign.Center)
              .padding(14)
              .backgroundColor(this.theme().dangerSoftBg)
              .borderRadius(12)
              .width('88%')

            Button('重新连接')
              .height(42)
              .fontSize(14)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(10)
              .padding({ left: 24, right: 24 })
              .onClick(() => {
                this.connectAndLoad();
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else {
          // Search box
          Row() {
            TextInput({ placeholder: '搜索工作区、分支或会话...', text: this.searchText })
              .placeholderColor(this.theme().textMuted)
              .fontColor(this.theme().textPrimary)
              .fontSize(14)
              .backgroundColor(this.theme().cardBg)
              .borderRadius(12)
              .border({ width: 1, color: this.theme().border })
              .height(40)
              .width('100%')
              .padding({ left: 14, right: 14 })
              .onChange((val: string) => {
                this.searchText = val;
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 10 })

          // Filter pills + Mark All Read shortcut
          Scroll() {
            Row({ space: 8 }) {
              this.buildFilterPill(`全部 (${this.totalSessions})`, 'all')
              this.buildFilterPill('对话', 'chat')
              this.buildFilterPill('终端', 'terminal')
              this.buildFilterPill('进行中', 'active')
              if (this.countUnreadSessions() > 0) {
                Text(`全部已读 (${this.countUnreadSessions()})`)
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(16)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.handleMarkAllRead();
                  })
              }
            }
            .padding({ left: 16, right: 16 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .padding({ bottom: 12 })

          // Workspace & Sessions List
          if (this.getFilteredGroups().length === 0) {
            Column({ space: 12 }) {
              Text('暂无匹配的会话')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textSecondary)
              Text('点击右上角「+ 项目」添加工作区，或点刷新图标同步最新会话列表。')
                .fontSize(13)
                .fontColor(this.theme().textMuted)
                .textAlign(TextAlign.Center)
                .padding({ left: 32, right: 32 })

              Button('+ 新增项目')
                .height(40)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().buttonPrimaryText)
                .backgroundColor(this.theme().accent)
                .borderRadius(10)
                .padding({ left: 20, right: 20 })
                .margin({ top: 4 })
                .onClick(() => {
                  this.openAddProjectSheet();
                })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else {
            List({ space: 12 }) {
              ForEach(this.getFilteredGroups(), (group: NativeWorkspaceGroup) => {
                ListItem() {
                  Column({ space: 8 }) {
                    // Workspace Header Row
                    Row({ space: 8 }) {
                      Text(group.expanded ? '▾' : '▸')
                        .fontSize(14)
                        .fontColor(this.theme().textMuted)

                      Column({ space: 2 }) {
                        Row({ space: 6 }) {
                          Text(group.repoName)
                            .fontSize(14)
                            .fontWeight(FontWeight.Bold)
                            .fontColor(this.theme().textPrimary)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })

                          if (group.worktreeName.length > 0 && group.worktreeName !== group.repoName) {
                            Text(group.worktreeName)
                              .fontSize(11)
                              .fontColor(this.theme().accentSoftText)
                              .backgroundColor(this.theme().accentSoftBg)
                              .borderRadius(6)
                              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                              .maxLines(1)
                          }
                        }

                        if (group.worktreePath.length > 0) {
                          Text(group.worktreePath)
                            .fontSize(11)
                            .fontColor(this.theme().textMuted)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                        }
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)
                      .onClick(() => {
                        this.toggleGroupExpanded(group.worktreeId);
                      })

                      if (group.worktreeSelector.length > 0) {
                        Button('+ 新建')
                          .fontSize(12)
                          .fontColor(this.theme().greenSoftText)
                          .backgroundColor(this.theme().greenSoftBg)
                          .borderRadius(8)
                          .height(28)
                          .padding({ left: 10, right: 10 })
                          .onClick(() => {
                            this.openCreateSheetForGroup(group);
                          })
                      }
                    }
                    .width('100%')
                    .padding({ left: 12, right: 12, top: 10, bottom: 6 })

                    if (group.expanded) {
                      if (group.sessions.length === 0) {
                        Row() {
                          Text('当前工作区还没有打开的会话，点右上角「+ 新建」开始对话')
                            .fontSize(12)
                            .fontColor(this.theme().textMuted)
                        }
                        .width('100%')
                        .padding({ left: 14, right: 14, bottom: 12 })
                      } else {
                        Column({ space: 8 }) {
                          ForEach(group.sessions, (sess: NativeSessionSummary) => {
                            Column({ space: 6 }) {
                              Row({ space: 8 }) {
                                Circle({ width: 8, height: 8 })
                                  .fill(this.statusDotColor(sess.status))

                                Text(sess.title)
                                  .fontSize(15)
                                  .fontWeight(sess.unread ? FontWeight.Bold : FontWeight.Medium)
                                  .fontColor(this.theme().textPrimary)
                                  .maxLines(1)
                                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                                  .layoutWeight(1)

                                if (sess.unread) {
                                  Text('未读')
                                    .fontSize(10)
                                    .fontWeight(FontWeight.Medium)
                                    .fontColor(this.theme().buttonPrimaryText)
                                    .backgroundColor(this.theme().accent)
                                    .borderRadius(8)
                                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                                }

                                if (sess.updatedAt > 0) {
                                  Text(this.formatRelativeTime(sess.updatedAt))
                                    .fontSize(11)
                                    .fontColor(this.theme().textMuted)
                                }
                              }
                              .width('100%')
                              .alignItems(VerticalAlign.Center)

                              if (sess.preview.length > 0) {
                                Text(sess.preview)
                                  .fontSize(13)
                                  .fontColor(this.theme().textMuted)
                                  .maxLines(2)
                                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                                  .lineHeight(18)
                                  .width('100%')
                              }

                              Row({ space: 6 }) {
                                Text(sess.kind === 'agent-chat' ? '原生对话' : '终端对话')
                                  .fontSize(10)
                                  .fontColor(sess.kind === 'agent-chat' ? this.theme().accentSoftText : this.theme().purpleSoftText)
                                  .backgroundColor(sess.kind === 'agent-chat' ? this.theme().accentSoftBg : this.theme().purpleSoftBg)
                                  .borderRadius(5)
                                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })

                                if (this.sessionAgentKey(sess.agent) === 'antigravity') {
                                  Stack({ alignContent: Alignment.Center }) {
                                    Image($r('app.media.ic_agent_antigravity'))
                                      .width(16)
                                      .height(16)
                                      .objectFit(ImageFit.Contain)
                                  }
                                  .width(22)
                                  .height(18)
                                  .borderRadius(5)
                                  .backgroundColor(this.theme().buttonSecondaryBg)
                                  .accessibilityText('Antigravity')
                                } else if (this.sessionAgentKey(sess.agent) === 'codex') {
                                  Stack({ alignContent: Alignment.Center }) {
                                    Image($r('app.media.ic_agent_codex'))
                                      .width(16)
                                      .height(16)
                                      .objectFit(ImageFit.Contain)
                                      .fillColor(this.theme().textPrimary)
                                  }
                                  .width(22)
                                  .height(18)
                                  .borderRadius(5)
                                  .backgroundColor(this.theme().buttonSecondaryBg)
                                  .accessibilityText('Codex')
                                }

                                Text(this.statusLabel(sess.status))
                                  .fontSize(10)
                                  .fontColor(this.statusDotColor(sess.status))
                                  .padding({ left: 2 })
                              }
                              .width('100%')
                              .alignItems(VerticalAlign.Center)
                            }
                            .width('100%')
                            .padding(12)
                            .backgroundColor(this.theme().subCardBg)
                            .borderRadius(12)
                            .border({ width: 1, color: this.theme().border })
                            .onClick(() => {
                              if (this.showSessionActionSheet || Date.now() < this.suppressSessionClickUntil) {
                                return;
                              }
                              this.openSession(sess);
                            })
                            .gesture(
                              LongPressGesture({ repeat: false, duration: 500 })
                                .onAction(() => {
                                  this.suppressSessionClickUntil = Date.now() + 500;
                                  this.openSessionActions(sess);
                                })
                            )
                          }, (sess: NativeSessionSummary) => `${sess.key}_${sess.agent}_${sess.status}_${sess.updatedAt}_${sess.unread ? '1' : '0'}_${sess.title}_${this.colorScheme}`)
                        }
                        .width('100%')
                        .padding({ left: 10, right: 10, bottom: 10 })
                      }
                    }
                  }
                  .width('100%')
                  .backgroundColor(this.theme().cardBg)
                  .borderRadius(14)
                  .border({ width: 1, color: this.theme().border })
                }
              }, (group: NativeWorkspaceGroup) => this.workspaceGroupRenderKey(group))
            }
            .width('100%')
            .layoutWeight(1)
            .padding({ left: 14, right: 14, bottom: this.navBarHeightVp + 16 })
          }
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.theme().pageBg)

      // Add Project Bottom Sheet
      if (this.showAddProjectSheet) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              if (!this.isSubmittingProject) {
                this.showAddProjectSheet = false;
                this.showDirBrowser = false;
              }
            })

          Scroll() {
            Column({ space: 14 }) {
              Row() {
                Column({ space: 2 }) {
                  Text('新增项目')
                    .fontSize(17)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.theme().textPrimary)
                  Text(`添加到主机 ${this.hostName}`)
                    .fontSize(12)
                    .fontColor(this.theme().textMuted)
                }
                .alignItems(HorizontalAlign.Start)

                Blank()

                Button('取消')
                  .fontSize(13)
                  .fontColor(this.theme().textMuted)
                  .backgroundColor(this.theme().buttonSecondaryBg)
                  .borderRadius(8)
                  .height(30)
                  .padding({ left: 10, right: 10 })
                  .enabled(!this.isSubmittingProject)
                  .onClick(() => {
                    this.showAddProjectSheet = false;
                    this.showDirBrowser = false;
                  })
              }
              .width('100%')

              // Mode switcher
              Row({ space: 8 }) {
                this.buildAddProjectModeTab('已有目录', 'existing')
                this.buildAddProjectModeTab('新建项目', 'create')
                this.buildAddProjectModeTab('克隆仓库', 'clone')
              }
              .width('100%')

              if (this.addProjectMode === 'existing') {
                Column({ space: 8 }) {
                  Text('主机目录路径')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)

                  Row({ space: 8 }) {
                    TextInput({ placeholder: '/Users/.../project', text: this.addProjectPath })
                      .placeholderColor(this.theme().textMuted)
                      .fontColor(this.theme().textPrimary)
                      .fontSize(13)
                      .backgroundColor(this.theme().inputBg)
                      .borderRadius(10)
                      .border({ width: 1, color: this.theme().border })
                      .height(40)
                      .layoutWeight(1)
                      .padding({ left: 12, right: 12 })
                      .onChange((val: string) => {
                        this.addProjectPath = val;
                      })

                    Button('浏览')
                      .fontSize(13)
                      .fontColor(this.theme().accentSoftText)
                      .backgroundColor(this.theme().accentSoftBg)
                      .borderRadius(10)
                      .height(40)
                      .padding({ left: 12, right: 12 })
                      .onClick(() => {
                        this.openDirBrowserModal();
                      })
                  }
                  .width('100%')

                  Text('显示名称（可选）')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 4 })

                  TextInput({ placeholder: '留空默认使用目录名', text: this.addProjectDisplayName })
                    .placeholderColor(this.theme().textMuted)
                    .fontColor(this.theme().textPrimary)
                    .fontSize(13)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(10)
                    .border({ width: 1, color: this.theme().border })
                    .height(40)
                    .width('100%')
                    .padding({ left: 12, right: 12 })
                    .onChange((val: string) => {
                      this.addProjectDisplayName = val;
                    })
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              } else if (this.addProjectMode === 'create') {
                Column({ space: 8 }) {
                  Text('项目名称')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)

                  TextInput({ placeholder: '例如 my-app', text: this.createProjectName })
                    .placeholderColor(this.theme().textMuted)
                    .fontColor(this.theme().textPrimary)
                    .fontSize(13)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(10)
                    .border({ width: 1, color: this.theme().border })
                    .height(40)
                    .width('100%')
                    .padding({ left: 12, right: 12 })
                    .onChange((val: string) => {
                      this.createProjectName = val;
                    })

                  Text('父目录路径')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 4 })

                  Row({ space: 8 }) {
                    TextInput({ placeholder: '/Users/.../projects', text: this.createProjectParentPath })
                      .placeholderColor(this.theme().textMuted)
                      .fontColor(this.theme().textPrimary)
                      .fontSize(13)
                      .backgroundColor(this.theme().inputBg)
                      .borderRadius(10)
                      .border({ width: 1, color: this.theme().border })
                      .height(40)
                      .layoutWeight(1)
                      .padding({ left: 12, right: 12 })
                      .onChange((val: string) => {
                        this.createProjectParentPath = val;
                      })

                    Button('浏览')
                      .fontSize(13)
                      .fontColor(this.theme().accentSoftText)
                      .backgroundColor(this.theme().accentSoftBg)
                      .borderRadius(10)
                      .height(40)
                      .padding({ left: 12, right: 12 })
                      .onClick(() => {
                        this.openDirBrowserModal();
                      })
                  }
                  .width('100%')

                  Text('项目类型')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 4 })

                  Row({ space: 10 }) {
                    Button('Git 仓库')
                      .layoutWeight(1)
                      .height(38)
                      .fontSize(13)
                      .fontColor(this.createProjectKind === 'git' ? '#FFFFFF' : this.theme().textSecondary)
                      .backgroundColor(this.createProjectKind === 'git' ? this.theme().accent : this.theme().buttonSecondaryBg)
                      .borderRadius(10)
                      .border({ width: 1, color: this.createProjectKind === 'git' ? this.theme().accent : this.theme().border })
                      .onClick(() => {
                        this.createProjectKind = 'git';
                      })

                    Button('普通文件夹')
                      .layoutWeight(1)
                      .height(38)
                      .fontSize(13)
                      .fontColor(this.createProjectKind === 'folder' ? '#FFFFFF' : this.theme().textSecondary)
                      .backgroundColor(this.createProjectKind === 'folder' ? this.theme().accent : this.theme().buttonSecondaryBg)
                      .borderRadius(10)
                      .border({ width: 1, color: this.createProjectKind === 'folder' ? this.theme().accent : this.theme().border })
                      .onClick(() => {
                        this.createProjectKind = 'folder';
                      })
                  }
                  .width('100%')
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              } else {
                Column({ space: 8 }) {
                  Text('Git 仓库地址')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)

                  TextInput({ placeholder: 'https://github.com/owner/repo.git', text: this.cloneRepoUrl })
                    .placeholderColor(this.theme().textMuted)
                    .fontColor(this.theme().textPrimary)
                    .fontSize(13)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(10)
                    .border({ width: 1, color: this.theme().border })
                    .height(40)
                    .width('100%')
                    .padding({ left: 12, right: 12 })
                    .onChange((val: string) => {
                      this.cloneRepoUrl = val;
                    })

                  Text('保存目录')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 4 })

                  Row({ space: 8 }) {
                    TextInput({ placeholder: '/Users/.../projects', text: this.cloneDestination })
                      .placeholderColor(this.theme().textMuted)
                      .fontColor(this.theme().textPrimary)
                      .fontSize(13)
                      .backgroundColor(this.theme().inputBg)
                      .borderRadius(10)
                      .border({ width: 1, color: this.theme().border })
                      .height(40)
                      .layoutWeight(1)
                      .padding({ left: 12, right: 12 })
                      .onChange((val: string) => {
                        this.cloneDestination = val;
                      })

                    Button('浏览')
                      .fontSize(13)
                      .fontColor(this.theme().accentSoftText)
                      .backgroundColor(this.theme().accentSoftBg)
                      .borderRadius(10)
                      .height(40)
                      .padding({ left: 12, right: 12 })
                      .onClick(() => {
                        this.openDirBrowserModal();
                      })
                  }
                  .width('100%')

                  Text('目录名称（可选）')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 4 })

                  TextInput({ placeholder: '留空默认使用仓库名', text: this.cloneFolderName })
                    .placeholderColor(this.theme().textMuted)
                    .fontColor(this.theme().textPrimary)
                    .fontSize(13)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(10)
                    .border({ width: 1, color: this.theme().border })
                    .height(40)
                    .width('100%')
                    .padding({ left: 12, right: 12 })
                    .onChange((val: string) => {
                      this.cloneFolderName = val;
                    })
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              Button(this.addProjectSubmitLabel())
                .width('100%')
                .height(44)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().buttonPrimaryText)
                .backgroundColor(this.theme().accent)
                .borderRadius(12)
                .enabled(!this.isSubmittingProject)
                .onClick(() => {
                  this.handleSubmitProject();
                })
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 18, bottom: Math.max(28, this.navBarHeightVp + 14) })
          }
          .width('100%')
          .constraintSize({ maxHeight: '84%' })
          .backgroundColor(this.theme().sheetBg)
          .borderRadius({ topLeft: 20, topRight: 20 })
          .border({ width: { top: 1 }, color: this.theme().border })
        }
        .width('100%')
        .height('100%')
      }

      // Dedicated Remote Directory Picker Modal (stacked above Add Project Sheet)
      if (this.showDirBrowser) {
        this.buildDirBrowserModal()
      }

      // New Session Bottom Sheet
      if (this.showCreateSheet) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              if (!this.isCreating) {
                this.showCreateSheet = false;
              }
            })

          Column({ space: 18 }) {
            // Drag handle bar
            Row()
              .width(38)
              .height(4)
              .borderRadius(2)
              .backgroundColor(this.theme().border)
              .alignSelf(ItemAlign.Center)

            Row() {
              Column({ space: 3 }) {
                Text('新建会话')
                  .fontSize(19)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().textPrimary)
                Text(`${this.createRepoName} · ${this.createWorktreeName}`)
                  .fontSize(13)
                  .fontColor(this.theme().textMuted)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Button('取消')
                .fontSize(13)
                .fontColor(this.theme().textMuted)
                .backgroundColor(this.theme().buttonSecondaryBg)
                .borderRadius(9)
                .height(32)
                .padding({ left: 12, right: 12 })
                .onClick(() => {
                  this.showCreateSheet = false;
                })
            }
            .width('100%')

            Column({ space: 10 }) {
              Text('选择 Agent')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textMuted)
              Column({ space: 12 }) {
                this.buildAgentOption(
                  'Antigravity',
                  '多步规划推理与全栈开发助手',
                  'antigravity',
                  $r('app.media.ic_agent_antigravity'),
                  false
                )
                this.buildAgentOption(
                  'Codex',
                  '高效代码生成与命令行执行助手',
                  'codex',
                  $r('app.media.ic_agent_codex'),
                  true
                )
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Button(this.isCreating ? '正在创建...' : '开始对话')
              .width('100%')
              .height(48)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().accent)
              .borderRadius(14)
              .margin({ top: 4 })
              .enabled(!this.isCreating)
              .onClick(() => {
                this.handleCreateSession();
              })
          }
          .width('100%')
          .constraintSize({ minHeight: 380 })
          .padding({ left: 20, right: 20, top: 14, bottom: Math.max(36, this.navBarHeightVp + 24) })
          .backgroundColor(this.theme().sheetBg)
          .borderRadius({ topLeft: 24, topRight: 24 })
          .border({ width: { top: 1 }, color: this.theme().border })
        }
        .width('100%')
        .height('100%')
      }

      // Session Action Bottom Sheet (Rename / Delete / Mark Unread)
      if (this.showSessionActionSheet && this.activeActionSession !== null) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              if (!this.isMutatingSession) {
                this.showSessionActionSheet = false;
              }
            })

          Column({ space: 10 }) {
            Row()
              .width(38)
              .height(4)
              .borderRadius(2)
              .backgroundColor(this.theme().border)
              .alignSelf(ItemAlign.Center)

            Column({ space: 3 }) {
              Text(this.activeActionSession.title)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.theme().textPrimary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(this.formatActionSessionSubtitle(this.activeActionSession))
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ bottom: 4 })

            Button('重命名')
              .width('100%')
              .height(46)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .backgroundColor(this.theme().subCardBg)
              .borderRadius(12)
              .border({ width: 1, color: this.theme().border })
              .enabled(!this.isMutatingSession)
              .onClick(() => {
                this.openRenameDialogForActiveSession();
              })

            if (this.activeActionSession.kind === 'agent-chat' && this.activeActionSession.sessionId.length > 0) {
              Button('删除会话')
                .width('100%')
                .height(46)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().dangerSoftText)
                .backgroundColor(this.theme().dangerSoftBg)
                .borderRadius(12)
                .enabled(!this.isMutatingSession)
                .onClick(() => {
                  this.openDeleteConfirmForActiveSession();
                })
            }

            Button('标记未读')
              .width('100%')
              .height(46)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .backgroundColor(this.theme().subCardBg)
              .borderRadius(12)
              .border({ width: 1, color: this.theme().border })
              .enabled(!this.isMutatingSession)
              .onClick(() => {
                this.handleMarkActiveSessionUnread();
              })
          }
          .width('100%')
          .padding({ left: 17, right: 17, top: 12, bottom: Math.max(28, this.navBarHeightVp + 16) })
          .backgroundColor(this.theme().sheetBg)
          .borderRadius({ topLeft: 24, topRight: 24 })
          .border({ width: { top: 1 }, color: this.theme().border })
        }
        .width('100%')
        .height('100%')
      }

      // Rename Session Modal
      if (this.showRenameModal && this.activeActionSession !== null) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              if (!this.isMutatingSession) {
                this.showRenameModal = false;
              }
            })

          Column({ space: 14 }) {
            Text('重命名会话')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .width('100%')

            TextInput({ placeholder: '输入新的会话名称...', text: this.renameInputText })
              .placeholderColor(this.theme().textMuted)
              .fontColor(this.theme().textPrimary)
              .fontSize(15)
              .backgroundColor(this.theme().inputBg)
              .borderRadius(10)
              .border({ width: 1, color: this.theme().border })
              .height(44)
              .width('100%')
              .padding({ left: 12, right: 12 })
              .onChange((val: string) => {
                this.renameInputText = val;
              })
              .onSubmit(() => {
                this.handleConfirmRename();
              })

            Row({ space: 10 }) {
              Button('取消')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
                .backgroundColor(this.theme().buttonSecondaryBg)
                .borderRadius(10)
                .enabled(!this.isMutatingSession)
                .onClick(() => {
                  this.showRenameModal = false;
                })

              Button(this.isMutatingSession ? '保存中...' : '保存')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
                .backgroundColor(
                  this.renameInputText.trim().length > 0 && !this.isMutatingSession
                    ? this.theme().accent
                    : (this.theme().isDark ? '#253041' : '#B8C4D4')
                )
                .borderRadius(10)
                .enabled(this.renameInputText.trim().length > 0 && !this.isMutatingSession)
                .onClick(() => {
                  this.handleConfirmRename();
                })
            }
            .width('100%')
          }
          .width('86%')
          .padding(18)
          .backgroundColor(this.theme().sheetBg)
          .borderRadius(18)
          .border({ width: 1, color: this.theme().border })
        }
        .width('100%')
        .height('100%')
      }

      // Delete Session Confirmation Modal
      if (this.showDeleteConfirmModal && this.activeActionSession !== null) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              if (!this.isMutatingSession) {
                this.showDeleteConfirmModal = false;
              }
            })

          Column({ space: 14 }) {
            Text('删除会话记录')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .width('100%')

            Text(`确定要永久删除会话「${this.activeActionSession.title}」吗？该操作无法撤销。`)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .lineHeight(21)
              .width('100%')

            Row({ space: 10 }) {
              Button('取消')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
                .backgroundColor(this.theme().buttonSecondaryBg)
                .borderRadius(10)
                .enabled(!this.isMutatingSession)
                .onClick(() => {
                  this.showDeleteConfirmModal = false;
                })

              Button(this.isMutatingSession ? '删除中...' : '确认删除')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
                .backgroundColor('#DA3633')
                .borderRadius(10)
                .enabled(!this.isMutatingSession)
                .onClick(() => {
                  this.handleConfirmDeleteSession();
                })
            }
            .width('100%')
          }
          .width('86%')
          .padding(18)
          .backgroundColor(this.theme().sheetBg)
          .borderRadius(18)
          .border({ width: 1, color: this.theme().border })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
