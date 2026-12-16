import { HostStore } from './HostStore';
import { NativeChatRouteParams } from '../services/OrcaModels';

export const V2_DEFAULT_GROUP_ID = 'v2-default';
export const V2_DEFAULT_GROUP_NAME = '默认分组';

export interface V2CustomGroup {
  id: string;
  name: string;
}

export interface V2HiddenSession {
  id: string;
  title: string;
  groupId: string;
  groupName: string;
}

export interface V2HostDrawerMeta {
  pinnedSessionKeys: Record<string, number>;
  pinnedGroupIds: Record<string, number>;
  renamedGroups: Record<string, string>;
  hiddenGroupIds: string[];
  hiddenSessions: V2HiddenSession[];
  customGroups: V2CustomGroup[];
  sessionGroupOverrides: Record<string, string>;
  expandedGroupIds: string[];
  recentExpanded: boolean;
  groupsExpanded: boolean;
}

function emptyDrawerMeta(): V2HostDrawerMeta {
  return {
    pinnedSessionKeys: {},
    pinnedGroupIds: {},
    renamedGroups: {},
    hiddenGroupIds: [],
    hiddenSessions: [],
    customGroups: [],
    sessionGroupOverrides: {},
    expandedGroupIds: [],
    recentExpanded: true,
    groupsExpanded: true
  };
}

/**
 * Persists V2 drawer preferences per host (pinned sessions/groups, custom groups,
 * group renames, hidden items, custom session-to-group bindings, and active host selection).
 */
export class V2DrawerStore {
  private static instance: V2DrawerStore | null = null;
  private metaCache: Map<string, V2HostDrawerMeta> = new Map();
  private pendingMetaWrites: Map<string, Promise<void>> = new Map();

  static getInstance(): V2DrawerStore {
    if (!V2DrawerStore.instance) {
      V2DrawerStore.instance = new V2DrawerStore();
    }
    return V2DrawerStore.instance;
  }

  getLastSelectedHostId(): string {
    try {
      const val = HostStore.getInstance().getV2StateJson('last_host_id');
      return val ? val.trim() : '';
    } catch {
      return '';
    }
  }

  setLastSelectedHostId(hostId: string): void {
    if (hostId.length === 0) {
      return;
    }
    HostStore.getInstance().setV2StateJson('last_host_id', hostId).catch(() => {});
  }

  getLastOpenedSession(hostId: string): NativeChatRouteParams | null {
    try {
      const raw = HostStore.getInstance().getV2StateJson(`last_session_${hostId}`);
      if (raw) {
        const session = JSON.parse(raw) as NativeChatRouteParams | null;
        if (session && session.hostId === hostId && (session.sessionId || session.terminalHandle)) {
          return session;
        }
      }
    } catch {
      // Ignore invalid or unavailable local state.
    }
    return null;
  }

  setLastOpenedSession(session: NativeChatRouteParams): void {
    if (session.hostId && (session.sessionId || session.terminalHandle)) {
      HostStore.getInstance().setV2StateJson(`last_session_${session.hostId}`, JSON.stringify(session)).catch(() => {});
    }
  }

  forgetLastOpenedSession(hostId: string, sessionIds: string[], terminalHandle: string = ''): void {
    const session = this.getLastOpenedSession(hostId);
    if (session && (sessionIds.includes(session.sessionId) ||
      (terminalHandle.length > 0 && session.terminalHandle === terminalHandle))) {
      HostStore.getInstance().setV2StateJson(`last_session_${hostId}`, '').catch(() => {});
    }
  }

  getHostMeta(hostId: string): V2HostDrawerMeta {
    if (hostId.length === 0) {
      return emptyDrawerMeta();
    }
    try {
      return this.readHostMeta(hostId);
    } catch {
      return emptyDrawerMeta();
    }
  }

  readHostMeta(hostId: string): V2HostDrawerMeta {
    const cached = this.metaCache.get(hostId);
    if (cached) {
      return cached;
    }
    const raw = HostStore.getInstance().getV2StateJson(`drawer_${hostId}`, true);
    const parsed = raw ? JSON.parse(raw) as Partial<V2HostDrawerMeta> : emptyDrawerMeta();
    const hydrated: V2HostDrawerMeta = {
      pinnedSessionKeys: parsed.pinnedSessionKeys ?? {},
      pinnedGroupIds: parsed.pinnedGroupIds ?? {},
      renamedGroups: parsed.renamedGroups ?? {},
      hiddenGroupIds: Array.isArray(parsed.hiddenGroupIds)
        ? parsed.hiddenGroupIds.filter((id: string) => typeof id === 'string' && id.length > 0) : [],
      hiddenSessions: Array.isArray(parsed.hiddenSessions) ? parsed.hiddenSessions.filter((record: V2HiddenSession) =>
        record && typeof record.id === 'string' && typeof record.title === 'string') : [],
      customGroups: Array.isArray(parsed.customGroups) ? parsed.customGroups : [],
      sessionGroupOverrides: parsed.sessionGroupOverrides ?? {},
      expandedGroupIds: Array.isArray(parsed.expandedGroupIds) ? parsed.expandedGroupIds : [],
      recentExpanded: parsed.recentExpanded !== false,
      groupsExpanded: parsed.groupsExpanded !== false
    };
    this.metaCache.set(hostId, hydrated);
    return hydrated;
  }

  async loadHostMeta(hostId: string): Promise<V2HostDrawerMeta> {
    await this.pendingMetaWrites.get(hostId)?.catch(() => {});
    return this.readHostMeta(hostId);
  }

  private enqueueMetaWrite(hostId: string, write: () => Promise<void>): Promise<void> {
    const previous = this.pendingMetaWrites.get(hostId) ?? Promise.resolve();
    const next = previous.catch(() => {}).then(write);
    this.pendingMetaWrites.set(hostId, next);
    return next.finally(() => {
      if (this.pendingMetaWrites.get(hostId) === next) {
        this.pendingMetaWrites.delete(hostId);
      }
    });
  }

  saveHostMeta(hostId: string, meta: V2HostDrawerMeta): void {
    if (hostId.length === 0) {
      return;
    }
    this.metaCache.set(hostId, meta);
    this.enqueueMetaWrite(hostId, async () => {
      const latest = this.metaCache.get(hostId);
      if (latest) {
        await HostStore.getInstance().setV2StateJson(`drawer_${hostId}`, JSON.stringify(latest));
      }
    }).catch(() => {});
  }

  clearHostMeta(hostId: string): void {
    if (hostId.length === 0) {
      return;
    }
    this.metaCache.delete(hostId);
    this.enqueueMetaWrite(hostId, () => HostStore.getInstance().setV2StateJson(`drawer_${hostId}`, '')).catch(() => {});
    HostStore.getInstance().setV2StateJson(`last_session_${hostId}`, '').catch(() => {});
  }

  isSessionPinned(meta: V2HostDrawerMeta, sessionKey: string): boolean {
    const v = meta.pinnedSessionKeys[sessionKey];
    return typeof v === 'number' && v > 0;
  }

  getSessionPinOrder(meta: V2HostDrawerMeta, sessionKey: string): number {
    const v = meta.pinnedSessionKeys[sessionKey];
    return typeof v === 'number' && v > 0 ? v : 0;
  }

  toggleSessionPin(hostId: string, sessionKey: string): boolean {
    const meta = this.getHostMeta(hostId);
    const pinned = this.isSessionPinned(meta, sessionKey);
    if (pinned) {
      meta.pinnedSessionKeys[sessionKey] = 0;
    } else {
      meta.pinnedSessionKeys[sessionKey] = Date.now();
    }
    this.saveHostMeta(hostId, meta);
    return !pinned;
  }

  isGroupPinned(meta: V2HostDrawerMeta, groupId: string): boolean {
    const v = meta.pinnedGroupIds[groupId];
    return typeof v === 'number' && v > 0;
  }

  getGroupPinOrder(meta: V2HostDrawerMeta, groupId: string): number {
    const v = meta.pinnedGroupIds[groupId];
    return typeof v === 'number' && v > 0 ? v : 0;
  }

  toggleGroupPin(hostId: string, groupId: string): boolean {
    const meta = this.getHostMeta(hostId);
    const pinned = this.isGroupPinned(meta, groupId);
    if (pinned) {
      meta.pinnedGroupIds[groupId] = 0;
    } else {
      meta.pinnedGroupIds[groupId] = Date.now();
    }
    this.saveHostMeta(hostId, meta);
    return !pinned;
  }

  renameGroup(hostId: string, groupId: string, newName: string): void {
    const meta = this.getHostMeta(hostId);
    const trimmed = newName.trim();
    if (trimmed.length === 0) {
      return;
    }
    meta.renamedGroups[groupId] = trimmed;
    for (let i = 0; i < meta.customGroups.length; i++) {
      if (meta.customGroups[i].id === groupId) {
        meta.customGroups[i].name = trimmed;
        break;
      }
    }
    this.saveHostMeta(hostId, meta);
  }

  private saveVisibilityChange(hostId: string, update: (meta: V2HostDrawerMeta) => void): Promise<void> {
    return this.enqueueMetaWrite(hostId, async () => {
      const current = this.readHostMeta(hostId);
      const next: V2HostDrawerMeta = {
        pinnedSessionKeys: current.pinnedSessionKeys,
        pinnedGroupIds: current.pinnedGroupIds,
        renamedGroups: current.renamedGroups,
        hiddenGroupIds: current.hiddenGroupIds,
        hiddenSessions: current.hiddenSessions,
        customGroups: current.customGroups,
        sessionGroupOverrides: current.sessionGroupOverrides,
        expandedGroupIds: current.expandedGroupIds,
        recentExpanded: current.recentExpanded,
        groupsExpanded: current.groupsExpanded
      };
      update(next);
      await HostStore.getInstance().setV2StateJson(`drawer_${hostId}`, JSON.stringify(next));
      if (this.metaCache.get(hostId) === current) {
        // Preserve any other preference edits made while the write was in flight.
        update(current);
      }
    });
  }

  setGroupHidden(hostId: string, groupId: string, hidden: boolean): Promise<void> {
    if (groupId === V2_DEFAULT_GROUP_ID) {
      return Promise.resolve();
    }
    return this.saveVisibilityChange(hostId, (meta: V2HostDrawerMeta) => {
      meta.hiddenGroupIds = meta.hiddenGroupIds.filter((id: string) => id !== groupId);
      if (hidden) {
        meta.hiddenGroupIds.push(groupId);
      } else {
        if (!meta.expandedGroupIds.includes(groupId)) {
          meta.expandedGroupIds = meta.expandedGroupIds.concat([groupId]);
        }
        meta.groupsExpanded = true;
      }
    });
  }

  setSessionHidden(hostId: string, id: string, hiddenSession?: V2HiddenSession): Promise<void> {
    return this.saveVisibilityChange(hostId, (meta: V2HostDrawerMeta) => {
      meta.hiddenSessions = meta.hiddenSessions.filter((session: V2HiddenSession) => session.id !== id);
      if (hiddenSession) {
        meta.hiddenSessions.push(hiddenSession);
      }
    });
  }

  addCustomGroup(hostId: string, name: string): V2CustomGroup {
    const meta = this.getHostMeta(hostId);
    const trimmed = name.trim();
    const grp: V2CustomGroup = {
      id: `v2-group-${Date.now().toString(36)}_${Math.floor(Math.random() * 1000)}`,
      name: trimmed
    };
    meta.customGroups.push(grp);
    meta.groupsExpanded = true;
    this.saveHostMeta(hostId, meta);
    return grp;
  }

  setSessionGroupOverride(hostId: string, sessionKey: string, sessionId: string, groupId: string): void {
    const meta = this.getHostMeta(hostId);
    if (sessionKey.length > 0) {
      meta.sessionGroupOverrides[sessionKey] = groupId;
    }
    if (sessionId.length > 0) {
      meta.sessionGroupOverrides[sessionId] = groupId;
    }
    if (!meta.expandedGroupIds.includes(groupId)) {
      meta.expandedGroupIds.push(groupId);
    }
    this.saveHostMeta(hostId, meta);
  }

  getSessionGroupOverride(meta: V2HostDrawerMeta, sessionKey: string, sessionId: string): string {
    if (sessionId.length > 0) {
      const byId = meta.sessionGroupOverrides[sessionId];
      if (typeof byId === 'string' && byId.length > 0) {
        return byId;
      }
    }
    if (sessionKey.length > 0) {
      const byKey = meta.sessionGroupOverrides[sessionKey];
      if (typeof byKey === 'string' && byKey.length > 0) {
        return byKey;
      }
    }
    return '';
  }

  toggleGroupExpanded(hostId: string, groupId: string): boolean {
    const meta = this.getHostMeta(hostId);
    const idx = meta.expandedGroupIds.indexOf(groupId);
    let expanded = false;
    if (idx >= 0) {
      meta.expandedGroupIds.splice(idx, 1);
      expanded = false;
    } else {
      meta.expandedGroupIds.push(groupId);
      expanded = true;
    }
    this.saveHostMeta(hostId, meta);
    return expanded;
  }

  setGroupExpanded(hostId: string, groupId: string, expanded: boolean): void {
    const meta = this.getHostMeta(hostId);
    const idx = meta.expandedGroupIds.indexOf(groupId);
    if (expanded && idx < 0) {
      meta.expandedGroupIds.push(groupId);
      this.saveHostMeta(hostId, meta);
    } else if (!expanded && idx >= 0) {
      meta.expandedGroupIds.splice(idx, 1);
      this.saveHostMeta(hostId, meta);
    }
  }
}
