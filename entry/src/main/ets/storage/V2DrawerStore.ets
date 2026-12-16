import { HostStore } from './HostStore';
import { NativeChatRouteParams } from '../services/OrcaModels';

export const V2_DEFAULT_GROUP_ID = 'v2-default';
export const V2_DEFAULT_GROUP_NAME = '默认分组';

export interface V2CustomGroup {
  id: string;
  name: string;
}

export interface V2HostDrawerMeta {
  pinnedSessionKeys: Record<string, number>;
  pinnedGroupIds: Record<string, number>;
  renamedGroups: Record<string, string>;
  hiddenGroupIds: string[];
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
    customGroups: [],
    sessionGroupOverrides: {},
    expandedGroupIds: [],
    recentExpanded: true,
    groupsExpanded: true
  };
}

/**
 * Persists V2 drawer preferences per host (pinned sessions/groups, custom groups,
 * group renames, hidden groups, custom session-to-group bindings, and active host selection).
 */
export class V2DrawerStore {
  private static instance: V2DrawerStore | null = null;
  private metaCache: Map<string, V2HostDrawerMeta> = new Map();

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
    const cached = this.metaCache.get(hostId);
    if (cached) {
      return cached;
    }
    const fallback = emptyDrawerMeta();
    try {
      const raw = HostStore.getInstance().getV2StateJson(`drawer_${hostId}`);
      if (raw && raw.length > 2) {
        const parsed = JSON.parse(raw) as Partial<V2HostDrawerMeta>;
        const hydrated: V2HostDrawerMeta = {
          pinnedSessionKeys: parsed.pinnedSessionKeys ?? {},
          pinnedGroupIds: parsed.pinnedGroupIds ?? {},
          renamedGroups: parsed.renamedGroups ?? {},
          hiddenGroupIds: Array.isArray(parsed.hiddenGroupIds) ? parsed.hiddenGroupIds : [],
          customGroups: Array.isArray(parsed.customGroups) ? parsed.customGroups : [],
          sessionGroupOverrides: parsed.sessionGroupOverrides ?? {},
          expandedGroupIds: Array.isArray(parsed.expandedGroupIds) ? parsed.expandedGroupIds : [],
          recentExpanded: parsed.recentExpanded !== false,
          groupsExpanded: parsed.groupsExpanded !== false
        };
        this.metaCache.set(hostId, hydrated);
        return hydrated;
      }
    } catch {
      // ignore invalid JSON
    }
    this.metaCache.set(hostId, fallback);
    return fallback;
  }

  saveHostMeta(hostId: string, meta: V2HostDrawerMeta): void {
    if (hostId.length === 0) {
      return;
    }
    this.metaCache.set(hostId, meta);
    HostStore.getInstance().setV2StateJson(`drawer_${hostId}`, JSON.stringify(meta)).catch(() => {});
  }

  clearHostMeta(hostId: string): void {
    if (hostId.length === 0) {
      return;
    }
    this.metaCache.delete(hostId);
    HostStore.getInstance().setV2StateJson(`drawer_${hostId}`, '').catch(() => {});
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

  hideGroup(hostId: string, groupId: string): void {
    const meta = this.getHostMeta(hostId);
    if (!meta.hiddenGroupIds.includes(groupId)) {
      meta.hiddenGroupIds.push(groupId);
    }
    this.saveHostMeta(hostId, meta);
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
