'use strict';

window.initOrcaPrototypeV2 = function initOrcaPrototypeV2() {
  const device = document.querySelector('.device-v2');
  const drawer = document.getElementById('v2-drawer');
  const scrim = document.getElementById('v2-scrim');
  const edge = document.getElementById('v2-edge');
  const preparedHosts = new Set();
  const preferences = new Map();
  const lastSessionByHost = new Map();
  // Per-session title-capsule completion indicator: { phase: 'working' | 'done' | 'leaving', timers: number[] }
  const capsuleStatusMap = new Map();
  const sharedNavigate = navigate;
  const sharedRender = render;
  const sharedChatView = views.chat;
  const sharedUpdateSession = updateSession;
  const defaultGroupId = 'v2-default';
  const defaultGroupName = '默认分组';
  let hostId = route.hostId || hosts[0]?.id || '';
  let drawerOpen = false;
  let keepDrawerOnNavigate = false;
  let activity = 0;
  let menuTarget;
  let hostToRemove;
  let newSessionSetup;
  let swipe;
  let requestedDrawerSide = 'left';
  let drawerClosing;
  const connectionReview = params.get('review') === 'connection';
  const hiddenDemo = window.horca && params.get('hidden');
  let hiddenView;
  let simulateRestoreError = hiddenDemo === 'restore-error';

  const symbols = {
    menu: '<path d="M4 7h16M4 12h12M4 17h8"/>',
    monitor: '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M8 21h8m-4-4v4"/>',
    monitorNotched: '<path d="M13 4.5H6a3 3 0 0 0-3 3v6a3 3 0 0 0 3 3h12a3 3 0 0 0 3-3v-2"/><path d="M12 16.5v2.8M8.5 19.5h7"/>',
    chevron: '<path d="m5 8.5 7 7 7-7"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    newChat: `<path d="M6 3.25h12a3.5 3.5 0 0 1 3.5 3.5v8.5a3.5 3.5 0 0 1-3.5 3.5h-6.5l-5 2.75v-2.75H6a3.5 3.5 0 0 1-3.5-3.5v-8.5A3.5 3.5 0 0 1 6 3.25Z"/>
      <path d="M12 6.5v9M7.5 11h9" stroke-width="1.8"/>`,
    settings: `<path d="M10.4 2.6h3.2l.5 2.5a7.2 7.2 0 0 1 1.2.5l2.1-1.4 2.4 2.4-1.4 2.1a7.2 7.2 0 0 1 .5 1.2l2.5.5v3.2l-2.5.5a7.2 7.2 0 0 1-.5 1.2l1.4 2.1-2.4 2.4-2.1-1.4a7.2 7.2 0 0 1-1.2.5l-.5 2.5h-3.2l-.5-2.5a7.2 7.2 0 0 1-1.2-.5l-2.1 1.4-2.4-2.4 1.4-2.1a7.2 7.2 0 0 1-.5-1.2l-2.5-.5v-3.2l2.5-.5a7.2 7.2 0 0 1 .5-1.2l-1.4-2.1 2.4-2.4 2.1 1.4a7.2 7.2 0 0 1 1.2-.5z"/>
      <circle cx="12" cy="12" r="3"/>`,
    pin: '<path d="m10 4 10 10m-8-8-4 4-4 2 8 8 2-4 4-4m-8 4-6 6"/>',
    edit: '<path d="m5 17-.8 3.8L8 20 20 8l-3-3zM15 7l3 3"/>',
    eyeOff: '<path d="M3 3l18 18M10.5 5.5A10.5 10.5 0 0 1 12 5.4c5.3 0 8.7 4.1 9.5 6.6a11 11 0 0 1-2.2 3.3M6.1 7.1A11 11 0 0 0 2.5 12c.8 2.5 4.2 6.6 9.5 6.6a10 10 0 0 0 4-.8M9.8 9.8a3.1 3.1 0 0 0 4.4 4.4"/>',
    conversation: '<path d="M20 11.5a7.5 7.5 0 0 1-7.5 7.5H5l1.5-3A7.5 7.5 0 1 1 20 11.5Z"/>',
    trash: '<path d="M4 7h16m-13 0 1 13h8l1-13M9 7V4h6v3m-5 4v5m4-5v5"/>',
    check: '<path d="m7.5 12.5 3 3 6-6.5"/>',
    alert: '<path d="M12 7.5v5.5"/><circle cx="12" cy="16.5" r="0.9" fill="currentColor" stroke="none"/>'
  };

  function icon(name) {
    if (name === 'folder') return glyph(name);
    return `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${symbols[name]}</svg>`;
  }

  function hostStatusMeta(state) {
    if (state === 'offline') return { label: '主机已断开 / 离线', cls: 'is-offline' };
    if (state === 'connecting') return { label: '主机连接中 / 重连中', cls: 'is-connecting' };
    if (state === 'working') return { label: '主机在线 · Agent 运行中', cls: 'is-working' };
    return { label: '主机在线', cls: 'is-online' };
  }

  function hostStatusIcon(state, sizeClass = '') {
    const meta = hostStatusMeta(state);
    const ring = state === 'working'
      ? '<circle class="v2-host-badge-ring" cx="18.8" cy="5.8" r="4.6"/>'
      : '';
    return `<span class="v2-host-status-icon ${meta.cls} ${sizeClass}" role="img" aria-label="${meta.label}" title="${meta.label}">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        ${symbols.monitorNotched}
        ${ring}
        <circle class="v2-host-badge-dot" cx="18.8" cy="5.8" r="3.1" stroke="none"/>
      </svg>
    </span>`;
  }

  function workspaceFor(id = hostId) {
    const workspace = getWorkspace(id);
    if (preparedHosts.has(id)) return workspace;
    preparedHosts.add(id);
    if (params.get('scenario') === 'no-sessions') {
      workspace.sessions = {};
      workspace.groups.forEach(group => { group.sessions = []; });
      return workspace;
    }
    if (id === 'mac') {
      const examples = [
        { id: 'v2-build', title: '整理构建产物', group: 'harmony', agent: 'DeepSeek Harness', unread: true, preview: '已整理本次构建的输出文件。' },
        { id: 'v2-layout', title: '校对工作区布局', group: 'workspace', agent: 'Qwen Code', unread: false, preview: '已记录窄屏布局的核对结果。' }
      ];
      for (const example of examples) {
        const { id: sessionId, title, group, agent, unread, preview } = example;
        workspace.sessions[sessionId] = { title, agent, preview, kind: 'chat', status: 'idle', unread, updated: '昨天', activityAt: ++activity };
        workspace.groups.find(item => item.id === group).sessions.push(sessionId);
        getConversation({ hostId: id, sessionId }).messages.push({ type: 'assistant', text: preview, time: '16:02' });
      }
      if (hiddenDemo && hiddenDemo !== 'empty') {
        const project = workspace.groups.find(group => group.id === 'harmony');
        project.drawerHidden = true;
        project.sessions.push('chinese-greeting');
        workspace.groups.push({ id: 'greeting-worktree', name: 'orca-harmonyos · Chat greeting', sessions: [], drawerHidden: true });
        workspace.sessions['chinese-greeting'] = { title: 'Chinese Greeting', agent: 'DeepSeek Harness', kind: 'chat', status: 'idle', updated: '刚刚' };
        getConversation({ hostId: id, sessionId: 'chinese-greeting' }).messages.push({ type: 'assistant', text: '你好！', time: '21:21' });
        workspace.sessions['v2-build'].drawerHidden = true;
      }
    }
    const order = id === 'windows' ? ['failed', 'review', 'codex', 'terminal', 'running', 'svg-demo']
      : ['terminal', 'failed', 'review', 'v2-build', 'running', 'codex', 'svg-demo'];
    for (const sessionId of order) {
      const session = workspace.sessions[sessionId];
      if (session) session.activityAt = ++activity;
    }
    if (workspace.sessions['chinese-greeting']) workspace.sessions['chinese-greeting'].activityAt = ++activity;
    return workspace;
  }

  function drawerPreferences() {
    if (!preferences.has(hostId)) preferences.set(hostId, { recent: true, groups: true, more: false });
    return preferences.get(hostId);
  }

  function recentEntries(workspace, prioritizePinned = true) {
    return Object.entries(workspace.sessions)
      .filter(([, session]) => !session.draftGroupId && !session.drawerHidden)
      .sort(([, a], [, b]) => (prioritizePinned ? (b.drawerPinned || 0) - (a.drawerPinned || 0) : 0) || (b.activityAt || 0) - (a.activityAt || 0));
  }

  function sessionGroup(workspace, id) {
    const draftGroupId = workspace.sessions[id]?.draftGroupId;
    return workspace.groups.find(group => draftGroupId ? group.id === draftGroupId : group.sessions.includes(id));
  }

  function defaultGroup(workspace) {
    let group = workspace.groups.find(item => item.id === defaultGroupId);
    if (!group) {
      group = { id: defaultGroupId, name: defaultGroupName, path: '', branch: '', sessions: [] };
      workspace.groups.push(group);
    }
    return group;
  }

  function landing(id) {
    if (!hosts.some(host => host.id === id)) return { page: 'hosts' };
    const workspace = workspaceFor(id);
    const remembered = lastSessionByHost.get(id);
    if (remembered && workspace.sessions[remembered]) {
      workspace.sessions[remembered].unread = false;
      return { page: 'chat', hostId: id, sessionId: remembered };
    }
    const entry = workspace.phase === 'ready' && recentEntries(workspace, false)[0];
    if (!entry) return { page: 'workspace', hostId: id };
    entry[1].unread = false;
    return { page: 'chat', hostId: id, sessionId: entry[0] };
  }

  function drawerButton() {
    return `<button class="btn icon round v2-toggle" type="button" data-action="v2-open-drawer" aria-label="打开会话抽屉" aria-controls="v2-drawer" aria-expanded="${drawerOpen}">${icon('menu')}</button>`;
  }

  function capsuleKey(targetHostId, targetSessionId) {
    return `${targetHostId}::${targetSessionId}`;
  }

  function clearCapsuleTimers(entry) {
    if (!entry) return;
    for (const timerId of entry.timers) clearTimeout(timerId);
    entry.timers = [];
  }

  function syncCapsuleIndicatorState(targetHostId, targetSessionId, isWorking, isErrorOrLoading, cancelled = false) {
    const key = capsuleKey(targetHostId, targetSessionId);
    let entry = capsuleStatusMap.get(key);
    if (isErrorOrLoading) {
      if (entry) {
        clearCapsuleTimers(entry);
        capsuleStatusMap.delete(key);
      }
      return '';
    }
    if (isWorking) {
      if (!entry) {
        entry = { phase: 'working', timers: [] };
        capsuleStatusMap.set(key, entry);
      } else {
        clearCapsuleTimers(entry);
        entry.phase = 'working';
      }
      return 'working';
    }
    if (entry?.phase === 'working') {
      clearCapsuleTimers(entry);
      if (cancelled) {
        capsuleStatusMap.delete(key);
        return '';
      }
      entry.phase = 'done';
      const leaveTimer = setTimeout(() => {
        const cur = capsuleStatusMap.get(key);
        if (!cur || cur.phase !== 'done') return;
        cur.phase = 'leaving';
        if (route.page === 'chat' && route.hostId === targetHostId && route.sessionId === targetSessionId) {
          const el = app.querySelector('.v2-capsule-status');
          if (el) el.classList.add('is-leaving');
        }
        const removeTimer = setTimeout(() => {
          const latest = capsuleStatusMap.get(key);
          if (!latest || latest.phase !== 'leaving') return;
          capsuleStatusMap.delete(key);
          if (route.page === 'chat' && route.hostId === targetHostId && route.sessionId === targetSessionId) {
            app.querySelector('.v2-capsule-status')?.remove();
          }
        }, 360);
        cur.timers.push(removeTimer);
      }, 1800);
      entry.timers.push(leaveTimer);
      return 'done';
    }
    return entry ? entry.phase : '';
  }

  function renderCapsuleStatusIndicator(phase) {
    if (phase === 'working') {
      return `<span class="v2-capsule-status is-working" role="status" aria-label="Agent 执行中" title="Agent 执行中（原型中点击可模拟完成）" data-action="v2-demo-complete">
        <span class="v2-breath-lamp" aria-hidden="true">
          <i class="v2-breath-halo"></i>
          <i class="v2-breath-ring"></i>
          <i class="v2-breath-core"></i>
        </span>
      </span>`;
    }
    if (phase === 'done' || phase === 'leaving') {
      return `<span class="v2-capsule-status is-done${phase === 'leaving' ? ' is-leaving' : ''}" role="status" aria-label="Agent 已完成" title="已完成">
        <span class="v2-done-badge" aria-hidden="true">${icon('check')}</span>
      </span>`;
    }
    return '';
  }

  function renderCapsuleAgentIcon(session) {
    if (!session || session.kind === 'terminal') return '';
    const key = sessionAgentKey(session.agent || '');
    if (!Object.hasOwn(agents, key)) return '';
    const { title, icon: iconSrc } = agents[key];
    const label = escapeHtml(title);
    return `<span class="v2-capsule-agent" role="img" aria-label="当前 Agent ${label}" title="当前 Agent：${label}">
      <img class="${key === 'codex' ? 'codex-logo' : ''}" src="${iconSrc}" alt=""></span>`;
  }

  function renderChatHeader({ session, chat, terminalControl, workspacePhase }) {
    const group = sessionGroup(workspaceFor(route.hostId), route.sessionId);
    const hostName = escapeHtml(activeHost().name);
    const title = escapeHtml(session.botName || session.title);
    const contextName = escapeHtml(session.botHomeFor ? '主聊天' :
      session.botName ? session.title : group?.drawerName || group?.name || defaultGroupName);
    const contextLabel = session.botName ? '会话' : '分组';
    const scenario = params.get('scenario');
    let hostState = 'online';
    if (workspacePhase === 'error' || (!connectionReview && chat.phase === 'error')) {
      hostState = 'offline';
    } else if (scenario === 'reconnecting' || workspacePhase === 'loading' || (!connectionReview && chat.phase === 'loading')) {
      hostState = 'connecting';
    } else if (chat.working) {
      hostState = 'working';
    }
    const meta = hostStatusMeta(hostState);
    const isUnavailable = chat.phase === 'error' || chat.phase === 'loading' || workspacePhase !== 'ready';
    const capsulePhase = syncCapsuleIndicatorState(
      route.hostId,
      route.sessionId,
      Boolean(chat.working),
      isUnavailable,
      Boolean(chat.v2Cancelled)
    );
    if (!chat.working && chat.v2Cancelled) chat.v2Cancelled = false;
    const capsuleAgent = renderCapsuleAgentIcon(session);
    const capsuleStatus = renderCapsuleStatusIndicator(capsulePhase);
    const trailing = capsuleAgent || capsuleStatus
      ? `<span class="v2-capsule-trailing">${capsuleAgent}${capsuleStatus}</span>`
      : '';
    const newChat = session.botHomeFor ? '' : `<button class="btn icon round v2-chat-new" type="button"
      data-action="v2-new-in-current-group" aria-label="在当前分组新建会话" title="新建会话"
      ${workspacePhase === 'ready' ? '' : 'disabled'}>${icon('newChat')}</button>`;
    return `<header class="topbar compact-bar v2-chat-header">
      ${drawerButton()}
      <div class="v2-chat-title-capsule" role="button" tabindex="0" data-action="v2-location" aria-label="任务运行设置，主机 ${hostName}（${meta.label}），${contextLabel} ${contextName}，Agent ${escapeHtml(session.agent || '')}" aria-haspopup="dialog">
        <div class="v2-chat-title-group">
          <h1 class="ellipsis" title="${title}">${title}</h1>
          <div class="row v2-chat-context">
            <span class="v2-chat-location" title="${hostName} · ${meta.label}">${hostStatusIcon(hostState)}<span class="ellipsis">${hostName}</span></span>
            <span class="v2-chat-divider" aria-hidden="true"></span>
            <span class="v2-chat-group ellipsis" title="${contextLabel} ${contextName}">${contextName}</span>
          </div>
        </div>
        ${trailing}
      </div>
      ${terminalControl || newChat ? `<div class="row v2-chat-actions">${terminalControl}${newChat}</div>` : ''}
    </header>`;
  }

  function renderHome() {
    const host = hosts.find(item => item.id === route.hostId);
    if (window.horca) return window.horca.home(drawerButton(), host, host && workspaceFor(host.id).phase);
    const header = `<header class="topbar compact-bar">${drawerButton()}<h1 class="grow ellipsis">${host ? escapeHtml(host.name) : 'Orca'}</h1></header>`;
    if (!host) return `${header}<div class="center-state"><h2>连接你的桌面主机</h2><p class="muted">配对后即可打开这台主机上的会话。</p>${button('配对主机', 'pair', 'primary lg')}</div>`;
    const { phase } = workspaceFor(host.id);
    if (phase === 'loading') return `${header}${loading('正在连接主机…')}`;
    if (phase === 'error') return `${header}<div class="center-state"><h2>主机当前离线</h2><p class="error">暂时无法同步会话，请重新连接。</p><div class="row v2-home-actions">
      ${button('重新连接', 'v2-reconnect', 'blue md')}${button('选择其他主机', 'v2-host-picker', 'md')}</div></div>`;
    return `${header}<div class="center-state"><h2>暂无会话</h2>${button('新建会话', 'v2-new-session', 'blue lg')}</div>`;
  }

  function renderSessionStatusBadge(session) {
    if (session.status === 'working') {
      return '<span class="v2-sess-status is-working" role="img" aria-label="进行中" title="进行中"><i class="v2-sess-spinner"></i></span>';
    }
    if (session.status === 'attention') {
      return `<span class="v2-sess-status is-attention" role="img" aria-label="待确认" title="待确认">${icon('alert')}</span>`;
    }
    if (session.status === 'error') {
      return `<span class="v2-sess-status is-error" role="img" aria-label="异常" title="异常">${icon('alert')}</span>`;
    }
    if (session.unread) {
      return `<span class="v2-sess-status is-done-unread" role="img" aria-label="已完成（未读）" title="已完成（未读）">${icon('check')}</span>`;
    }
    return '';
  }

  function sessionRow(id, session) {
    const isCurrent = route.page === 'chat' && route.sessionId === id;
    const isDoneUnread = session.status !== 'working' && session.status !== 'attention' && session.status !== 'error' && Boolean(session.unread);
    const statusBadge = renderSessionStatusBadge(session);
    const pinBadge = session.drawerPinned ? `<span class="v2-pin" aria-label="已置顶">${icon('pin')}</span>` : '';
    const agentBadge = renderSessionAgent(session.agent);
    const trailing = `${statusBadge}${pinBadge}${agentBadge}`;
    return `<button class="v2-entry${isDoneUnread ? ' is-unread' : ''}" type="button" data-action="open-session" data-kind="session" ${valueAttribute(id)} aria-current="${isCurrent}" aria-keyshortcuts="Shift+F10">
      <span class="grow ellipsis v2-sess-title">${escapeHtml(session.title)}</span>
      ${trailing ? `<span class="v2-sess-trailing">${trailing}</span>` : ''}</button>`;
  }

  function groupRow(group, workspace) {
    const ids = group.sessions.filter(id => workspace.sessions[id] && !workspace.sessions[id].drawerHidden)
      .sort((a, b) => (workspace.sessions[b]?.drawerPinned || 0) - (workspace.sessions[a]?.drawerPinned || 0) ||
      (workspace.sessions[b]?.activityAt || 0) - (workspace.sessions[a]?.activityAt || 0));
    return `<button class="v2-entry" type="button" data-action="v2-group-toggle" data-kind="group" ${valueAttribute(group.id)} aria-expanded="${Boolean(group.drawerExpanded)}" aria-keyshortcuts="Shift+F10">
      ${icon('folder')}<span class="grow ellipsis">${escapeHtml(group.drawerName || group.name)}</span>${group.drawerPinned ? `<span class="v2-pin" aria-label="已置顶">${icon('pin')}</span>` : ''}${icon('chevron')}</button>
      ${group.drawerExpanded ? `<div class="v2-group-items">${ids.map(id => sessionRow(id, workspace.sessions[id])).join('') || '<p class="v2-empty-note">此分组暂无会话</p>'}</div>` : ''}`;
  }

  function sectionToggle(key, title, expanded) {
    return `<button class="v2-section-toggle" type="button" data-action="v2-section-toggle" ${valueAttribute(key)} aria-expanded="${expanded}"><span>${title}</span>${icon('chevron')}</button>`;
  }

  function hiddenItems(workspace) {
    return {
      groups: workspace.groups.filter(group => group.drawerHidden),
      sessions: Object.entries(workspace.sessions).filter(([, session]) => session.drawerHidden)
    };
  }

  function hiddenDrawerButton(workspace) {
    if (!window.horca) return '';
    const { groups, sessions } = hiddenItems(workspace);
    const total = groups.length + sessions.length;
    return `<button type="button" class="v2-hidden-entry" data-action="v2-hidden" aria-haspopup="dialog">
      ${icon('eyeOff')}<span>已隐藏</span>${total ? `<span class="v2-hidden-count">${total}</span>` : ''}</button>`;
  }

  function drawDrawer({ reset = false } = {}) {
    if (!drawerOpen) return;
    const offset = reset ? 0 : (drawer.querySelector('.v2-drawer-scroll')?.scrollTop ?? 0);
    const host = hosts.find(item => item.id === hostId);
    const workspace = host ? workspaceFor() : null;
    const online = workspace?.phase === 'ready';
    const entries = online ? recentEntries(workspace) : [];
    const groups = online ? workspace.groups.filter(group => !group.drawerHidden && (group.id !== defaultGroupId || group.sessions.length))
      .sort((a, b) => (b.drawerPinned || 0) - (a.drawerPinned || 0)) : [];
    const state = drawerPreferences();
    const drawerHostState = !host
      ? 'offline'
      : workspace?.phase === 'loading'
        ? 'connecting'
        : online
          ? 'online'
          : 'offline';
    drawer.innerHTML = `<header class="v2-drawer-top"><div class="row">
      <button class="v2-host-trigger" type="button" data-action="v2-host-picker" aria-label="选择主机" aria-haspopup="dialog">
        ${hostStatusIcon(drawerHostState, 'is-lg')}<span class="grow"><strong class="ellipsis">${escapeHtml(host?.name || '选择主机')}</strong>
        <span class="v2-host-caption">${host ? online ? (host.relay ? 'Cloud Relay · 在线' : '局域网 · 在线') : workspace?.phase === 'loading' ? '连接中…' : '离线' : '未配对'}</span></span>${icon('chevron')}</button>
      <button class="v2-mini" type="button" data-action="settings" aria-label="设置">${icon('settings')}</button>
      </div><button class="v2-new" type="button" data-action="v2-drawer-new-session" aria-haspopup="dialog" ${online ? '' : 'disabled'}>${icon('plus')}新建会话</button></header>
      <div class="v2-drawer-scroll scroll">
      ${window.horcaBots?.drawerTree(host?.id || '', workspace?.phase, drawDrawer, icon('chevron')) || ''}
      ${workspace ? online ? `
      <section class="v2-drawer-section" aria-label="最近会话"><div class="v2-section-head">${sectionToggle('recent', '最近', state.recent)}</div>
      ${state.recent ? `${entries.slice(0, state.more ? entries.length : 5).map(([id, session]) => sessionRow(id, session)).join('') || '<p class="v2-empty-note">暂无会话</p>'}
      ${entries.length > 5 ? button(state.more ? '收起' : '查看更多', 'v2-more', 'v2-more') : ''}` : ''}</section>
      <section class="v2-drawer-section" aria-label="分组"><div class="v2-section-head">${sectionToggle('groups', '分组', state.groups)}
        <div class="v2-group-actions">${hiddenDrawerButton(workspace)}<button type="button" class="v2-mini" data-action="v2-add-group" aria-label="新增分组">${icon('plus')}</button></div></div>
      ${state.groups ? groups.map(group => groupRow(group, workspace)).join('') || '<p class="v2-empty-note">暂无分组</p>' : ''}</section>`
      : `<p class="v2-empty-note">${workspace.phase === 'loading' ? '正在连接主机…' : '主机离线，暂时无法加载会话'}</p>${hiddenDrawerButton(workspace)}`
      : '<p class="v2-empty-note">配对主机后，这里会显示会话和分组。</p>'}</div>`;
    drawer.querySelector('.v2-drawer-scroll').scrollTop = offset;
  }

  function placeHeaderActions() {
    const toggle = app.querySelector('.v2-toggle');
    if (!toggle) return;
    const header = toggle.parentElement;
    const chatActions = header.querySelector('.v2-chat-actions');
    const newChat = chatActions?.querySelector('.v2-chat-new');
    const focused = document.activeElement;
    if (device.dataset.drawerSide === 'right') {
      if (header.lastElementChild !== toggle) header.append(toggle);
      if (chatActions && header.firstElementChild !== chatActions) header.prepend(chatActions);
      if (newChat && chatActions.firstElementChild !== newChat) chatActions.prepend(newChat);
    } else {
      if (header.firstElementChild !== toggle) header.prepend(toggle);
      if (chatActions && header.lastElementChild !== chatActions) header.append(chatActions);
      if (newChat && chatActions.lastElementChild !== newChat) chatActions.append(newChat);
    }
    if (focused !== document.activeElement && header.contains(focused)) focused.focus({ preventScroll: true });
  }

  function headerSwapItems() {
    const header = app.querySelector('.v2-toggle')?.parentElement;
    if (!header) return [];
    return [...header.children].flatMap(item => item.classList.contains('v2-chat-actions') ? [...item.children] : [item]);
  }

  // FLIP: measure before and after the reorder, then slide every header item from its old spot.
  function animateHeaderSwap(before) {
    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
    before.forEach((left, item) => {
      if (!item.isConnected) return;
      const dx = left - item.getBoundingClientRect().left;
      if (Math.abs(dx) < 1) return;
      item.getAnimations().forEach(animation => animation.cancel());
      if (reduce) {
        item.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 240, easing: 'ease-out' });
        return;
      }
      const crossing = Math.abs(dx) > 80;
      item.animate([
        { transform: `translateX(${dx}px)`, opacity: 1 },
        ...(crossing ? [{ transform: `translateX(${dx * 0.5}px) scale(.82)`, opacity: .35, offset: .5 }] : []),
        { transform: 'none', opacity: 1 }
      ], { duration: crossing ? 600 : 500, easing: 'cubic-bezier(.4, 0, .2, 1)' });
    });
  }

  function applyDrawerSide() {
    if (drawerOpen || drawerClosing || swipe || device.dataset.drawerSide === requestedDrawerSide) return;
    // Wait until a page with the drawer button is visible, so the swap is seen when returning from settings.
    if (!app.querySelector('.v2-toggle')) return;
    const before = new Map(headerSwapItems().map(item => [item, item.getBoundingClientRect().left]));
    device.dataset.drawerSide = requestedDrawerSide;
    placeHeaderActions();
    animateHeaderSwap(before);
  }

  function setDrawer(open, restoreFocus = true) {
    if (drawerOpen === open) return;
    drawerOpen = open;
    device.classList.toggle('drawer-open', open);
    app.inert = open;
    drawer.inert = !open;
    drawer.setAttribute('aria-hidden', String(!open));
    scrim.setAttribute('aria-hidden', String(!open));
    const trigger = app.querySelector('[data-action="v2-open-drawer"]');
    trigger?.setAttribute('aria-expanded', String(open));
    if (open) {
      drawDrawer();
      drawer.querySelector('.v2-host-trigger')?.focus({ preventScroll: true });
    } else {
      if (restoreFocus) trigger?.focus({ preventScroll: true });
      const closing = Promise.allSettled(drawer.getAnimations().map(animation => animation.finished));
      drawerClosing = closing;
      closing.then(() => {
        if (drawerClosing !== closing) return;
        drawerClosing = undefined;
        applyDrawerSide();
      });
    }
  }

  function withinDrawer(next, replace = false) {
    keepDrawerOnNavigate = true;
    try { navigate(next, replace); } finally { keepDrawerOnNavigate = false; }
  }

  function pickHost(id) {
    if (!hosts.some(host => host.id === id)) return;
    if (id === hostId) {
      closeSheet();
      if (workspaceFor(id).phase === 'error') reconnect();
      return;
    }
    hostId = id;
    withinDrawer(landing(id), true);
    drawDrawer({ reset: true });
    drawer.querySelector('.v2-host-trigger')?.focus({ preventScroll: true });
  }

  function showHosts(managing = false) {
    const cards = hosts.map(host => {
      const online = workspaceFor(host.id).phase === 'ready';
      return `<button type="button" class="row v2-host-row" data-action="${managing ? 'v2-remove-host' : 'v2-pick-host'}" ${valueAttribute(host.id)} ${managing ? '' : `aria-pressed="${host.id === hostId}"`}>
        ${icon('monitor')}<span class="grow"><strong class="ellipsis">${escapeHtml(host.name)}</strong>
        <small class="v2-host-state ${online ? 'success-mark' : 'muted'}">${online ? '在线' : '离线'}</small></span>
        ${managing ? '<span class="v2-danger">移除</span>' : host.id === hostId ? '<span class="success-mark" aria-label="已选中">✓</span>' : ''}</button>`;
    }).join('');
    openSheet('v2-hosts', `<section class="sheet v2-host-sheet">${sheetHeader(managing ? '管理已配对主机' : '选择主机', '', '关闭')}
      ${cards ? `<div class="v2-host-list">${cards}</div>` : '<p class="muted">暂无已配对主机</p>'}
      <div class="row">${button('配对主机', 'pair', 'primary lg grow')}${cards ? button(managing ? '返回选择' : '管理主机', managing ? 'v2-host-picker' : 'v2-manage-hosts', 'lg grow') : ''}</div></section>`);
  }

  function showRemoveHost(id) {
    const host = hosts.find(item => item.id === id);
    if (!host) return;
    hostToRemove = id;
    openSheet('v2-confirm', `<section class="session-modal"><h2 id="overlay-title">移除主机</h2>
      <p>移除此设备上的「${escapeHtml(host.name)}」配对记录。再次连接时需要重新配对。</p>
      <div class="choice-row">${button('取消', 'v2-manage-hosts')}${button('确认移除', 'v2-confirm-remove-host', 'delete-confirm')}</div></section>`);
  }

  function removeHost() {
    const position = hosts.findIndex(host => host.id === hostToRemove);
    if (position < 0) return;
    const [removed] = hosts.splice(position, 1);
    lastSessionByHost.delete(removed.id);
    hostToRemove = undefined;
    if (removed.id === hostId) {
      hostId = hosts[0]?.id || '';
      withinDrawer(landing(hostId), true);
    }
    showHosts(true);
    toast('已移除主机');
  }

  function startSession(groupId, setup, replace = false) {
    if (!hostId) return;
    const workspace = workspaceFor();
    if (workspace.phase !== 'ready') return;
    const group = workspace.groups.find(item => item.id === groupId && !item.drawerHidden) || defaultGroup(workspace);
    const sessionId = `session-${++sequence}`;
    workspace.sessions[sessionId] = {
      title: '新会话', kind: 'chat', agent: agents[setup?.agentId || 'dsh'].title,
      status: 'idle', draftGroupId: group.id
    };
    if (setup) {
      const chat = getConversation({ hostId, sessionId });
      chat.modelId = setup.model?.id || '';
      chat.modelLabel = setup.model?.label || '默认模型';
      chat.modelEffort = setup.effort || '';
    }
    navigate({ page: 'chat', hostId, sessionId }, replace);
  }

  function startInCurrentGroup() {
    if (route.page === 'chat') startSession(sessionGroup(workspaceFor(route.hostId), route.sessionId)?.id);
  }

  function editableDraft() {
    if (route.page !== 'chat') return;
    const session = workspaceFor(route.hostId).sessions[route.sessionId];
    if (!session?.draftGroupId) return;
    const chat = getConversation();
    if (!chat.sending && !chat.modelLoading) return session;
  }

  function currentChatSession() {
    if (route.page !== 'chat') return null;
    const session = workspaceFor(route.hostId).sessions[route.sessionId];
    return session && session.kind !== 'terminal' ? session : null;
  }

  function locationRow(label, value, action, leading = '') {
    const content = `<span>${label}</span><span class="v2-location-value">${leading}<strong class="ellipsis">${escapeHtml(value)}</strong></span>`;
    return action
      ? `<button type="button" class="v2-location-row" data-action="${action}">${content}<span class="v2-chevron" aria-hidden="true">›</span></button>`
      : `<div class="v2-location-row">${content}</div>`;
  }

  function selectableGroups(workspace) {
    return [defaultGroup(workspace), ...workspace.groups.filter(group => group.id !== defaultGroupId && !group.drawerHidden)];
  }

  function newSessionGroupLabel(group) {
    return group.id === defaultGroupId ? `~（${defaultGroupName}）` : group.drawerName || group.name;
  }

  function openNewSessionSetup() {
    const host = hosts.find(item => item.id === hostId);
    if (!host || workspaceFor(hostId).phase !== 'ready') return;
    newSessionSetup = {
      host, groupId: defaultGroupId, agentId: host.defaultAgentId,
      model: null, models: [], effort: '', request: 0, phase: 'loading'
    };
    loadNewSessionModels();
  }

  function loadNewSessionModels() {
    const setup = newSessionSetup;
    const request = ++setup.request;
    setup.phase = 'loading';
    showNewSessionSetup();
    setTimeout(() => {
      if (newSessionSetup !== setup || request !== setup.request || !sheet.startsWith('v2-new-')) return;
      const scenario = params.get('scenario');
      if (scenario === 'new-session-error' && request === 1) {
        setup.phase = 'error';
      } else {
        setup.models = scenario === 'model-empty' ? [] : demoModelsByAgent[setup.agentId];
        const preferredId = setup.model?.id || (params.get('newModel') || setup.host.defaultModelIds[setup.agentId]);
        setup.model = setup.models.find(model => model.id === preferredId)
          || setup.models.find(model => model.badge === '默认') || null;
        setup.effort = resolveEffortForModel(setup.model, setup.effort);
        setup.phase = 'ready';
      }
      if (sheet === 'v2-new-setup') showNewSessionSetup();
    }, params.get('scenario') === 'new-session-loading' ? 2000 : 300);
  }

  function showNewSessionSetup() {
    const setup = newSessionSetup;
    const groups = selectableGroups(workspaceFor(setup.host.id));
    const group = groups.find(item => item.id === setup.groupId) || groups[0];
    const agent = agents[setup.agentId];
    const ready = setup.phase === 'ready';
    let modelLabel = setup.model?.label || '桌面默认模型';
    if (setup.phase === 'loading') modelLabel = '正在读取模型…';
    if (setup.phase === 'error') modelLabel = '读取失败';
    const efforts = ready ? modelEffortsOf(setup.model) : [];
    const effortRow = efforts.length > 0
      ? locationRow('思考强度', effortDisplayLabel(setup.effort || resolveEffortForModel(setup.model, '')), 'v2-new-efforts')
      : '';
    openSheet('v2-new-setup', `<section class="sheet v2-location-sheet">
      ${sheetHeader('新建会话', '', '关闭')}
      <div class="v2-host-list">
        ${locationRow('分组', newSessionGroupLabel(group), 'v2-new-groups')}
        ${locationRow('Agent', agent.title, 'v2-new-agents', renderSessionAgent(agent.title))}
        ${locationRow('模型', modelLabel, ready && setup.models.length > 0 && 'v2-new-models')}
        ${effortRow}
      </div>
      ${setup.phase === 'error' ? `<div class="row spread"><p class="error" role="alert">暂时无法读取桌面端模型。</p>${button('重试', 'v2-new-retry', 'sm blue-soft')}</div>` : ''}
      ${button('开始会话', 'v2-new-confirm', 'lg primary fill', ready ? '' : 'disabled')}
    </section>`);
  }

  function showNewSessionGroups() {
    const { host, groupId } = newSessionSetup;
    const options = selectableGroups(workspaceFor(host.id)).map(group =>
      locationOption('v2-new-set-group', group.id, icon('folder'), newSessionGroupLabel(group), group.id === groupId));
    showLocationOptions('v2-new-groups', '选择分组', options.join(''), { backAction: 'v2-new-setup' });
  }

  function showNewSessionAgents() {
    const options = Object.entries(agents).map(([id, agent]) =>
      locationOption('v2-new-set-agent', id, renderSessionAgent(agent.title), agent.title, id === newSessionSetup.agentId));
    showLocationOptions('v2-new-agents', '选择 Agent', options.join(''), { backAction: 'v2-new-setup' });
  }

  function showNewSessionModels() {
    const { models, model } = newSessionSetup;
    const options = models.map(item => locationOption('v2-new-set-model', item.id, '', item.label, item.id === model?.id));
    showLocationOptions('v2-new-models', '选择模型', options.join(''), { backAction: 'v2-new-setup' });
  }

  function showNewSessionEfforts() {
    const { model, effort } = newSessionSetup;
    const efforts = modelEffortsOf(model);
    const active = resolveEffortForModel(model, effort);
    const options = efforts.map(level =>
      locationOption('v2-new-set-effort', level, '', effortDisplayLabel(level), level === active));
    showLocationOptions('v2-new-efforts', '选择思考强度', options.join(''), { backAction: 'v2-new-setup' });
  }

  function setNewSessionGroup(id) {
    if (newSessionSetup.groupId === id) { showNewSessionSetup(); return; }
    newSessionSetup.groupId = id;
    loadNewSessionModels();
  }

  function setNewSessionAgent(id) {
    if (newSessionSetup.agentId === id) { showNewSessionSetup(); return; }
    newSessionSetup.agentId = id;
    newSessionSetup.model = null;
    newSessionSetup.effort = '';
    loadNewSessionModels();
  }

  function setNewSessionModel(id) {
    newSessionSetup.model = newSessionSetup.models.find(model => model.id === id);
    newSessionSetup.effort = resolveEffortForModel(newSessionSetup.model, newSessionSetup.effort);
    showNewSessionSetup();
  }

  function setNewSessionEffort(level) {
    newSessionSetup.effort = resolveEffortForModel(newSessionSetup.model, level);
    showNewSessionSetup();
  }

  function confirmNewSession() {
    const setup = newSessionSetup;
    if (setup?.phase !== 'ready' || setup.host.id !== hostId) return;
    newSessionSetup = undefined;
    startSession(setup.groupId, setup);
  }

  function showLocation() {
    if (route.page !== 'chat') return;
    const workspace = workspaceFor(route.hostId);
    const session = workspace.sessions[route.sessionId];
    const group = sessionGroup(workspace, route.sessionId);
    const editable = editableDraft();
    const canSwitchAgent = Boolean(session && session.kind !== 'terminal');
    openSheet('v2-location', `<section class="sheet v2-location-sheet">
      ${sheetHeader('任务运行设置', '', '关闭')}
      <div class="v2-host-list">
        ${locationRow('主机', activeHost().name, editable && 'v2-location-hosts')}
        ${locationRow('分组', group?.drawerName || group?.name || defaultGroupName, editable && 'v2-location-groups')}
        ${canSwitchAgent ? locationRow('Agent', session.agent, 'v2-location-agents', renderSessionAgent(session.agent)) : ''}
      </div>
    </section>`);
  }

  function locationOption(action, id, mark, label, selected, caption = '', disabled = false) {
    return `<button type="button" class="row v2-host-row" data-action="${action}" ${valueAttribute(id)} aria-pressed="${selected}" ${disabled ? 'disabled' : ''}>
      ${mark}<span class="grow"><strong class="ellipsis">${escapeHtml(label)}</strong>${caption ? `<small class="muted ellipsis">${escapeHtml(caption)}</small>` : ''}</span>
      ${selected ? '<span class="success-mark" aria-hidden="true">✓</span>' : ''}</button>`;
  }

  function showLocationOptions(type, title, options, { backAction = 'v2-location', footer = '' } = {}) {
    openSheet(type, `<section class="sheet v2-host-sheet v2-location-sheet">
      <header class="row spread">${button('返回', backAction, 'sm')}<h2 id="overlay-title">${title}</h2>${sheetCloseButton()}</header>
      <div class="v2-host-list">${options}</div>${footer}</section>`);
  }

  function showLocationHosts() {
    if (!editableDraft()) return;
    const options = hosts.map(host => {
      const online = workspaceFor(host.id).phase === 'ready';
      return locationOption('v2-set-host', host.id, icon('monitor'), host.name, host.id === route.hostId, online ? '在线' : '离线', !online);
    });
    showLocationOptions('v2-location-hosts', '选择主机', options.join(''));
  }

  function showLocationGroups() {
    const session = editableDraft();
    if (!session) return;
    const workspace = workspaceFor(route.hostId);
    const groups = selectableGroups(workspace);
    const options = groups.map(group => locationOption('v2-set-group', group.id, icon('folder'), group.drawerName || group.name, group.id === session.draftGroupId));
    showLocationOptions('v2-location-groups', '选择分组', options.join(''), { footer: button('新建分组', 'v2-create-group', 'lg blue-soft fill') });
  }

  function showLocationAgents() {
    const session = currentChatSession();
    if (!session) return;
    const options = Object.entries(agents).map(([key, agent]) => locationOption('v2-set-agent', key, renderSessionAgent(agent.title), agent.title, agent.title === session.agent, agent.summary));
    showLocationOptions('v2-location-agents', '选择 Agent', options.join(''));
  }

  function setDraftHost(id) {
    const session = editableDraft();
    if (!session || !hosts.some(host => host.id === id)) return;
    if (id === route.hostId) { showLocation(); return; }
    const workspace = workspaceFor(id);
    if (workspace.phase !== 'ready') return;
    const { hostId: previousHost, sessionId } = route;
    const previousKey = `${previousHost}/${sessionId}`;
    conversations.set(`${id}/${sessionId}`, getConversation());
    conversations.delete(previousKey);
    delete workspaceFor(previousHost).sessions[sessionId];
    workspace.sessions[sessionId] = session;
    session.draftGroupId = defaultGroup(workspace).id;
    navigate({ page: 'chat', hostId: id, sessionId }, true);
    app.querySelector('[data-action="v2-location"]')?.focus({ preventScroll: true });
    showLocation();
  }

  function setDraftGroup(id) {
    const session = editableDraft();
    const group = workspaceFor(route.hostId).groups.find(item => item.id === id && !item.drawerHidden);
    if (!session || !group) return;
    session.draftGroupId = group.id;
    render({ keep: true });
    showLocation();
  }

  function setDraftAgent(key) {
    const session = currentChatSession();
    if (!session || !Object.hasOwn(agents, key)) return;
    const previousTitle = session.agent;
    if (previousTitle !== agents[key].title) {
      session.agent = agents[key].title;
      const [model] = demoModelsByAgent[key] || demoModelsByAgent.dsh;
      const chat = getConversation();
      Object.assign(chat, { modelId: model.id, modelLabel: model.label, modelEffort: model.defaultEffort || '' });
      if (!session.draftGroupId && chat.messages.length > 0) {
        chat.messages.push({ role: 'system', text: `已切换 Agent：${previousTitle} → ${agents[key].title}（下条消息起生效）` });
      }
      render({ keep: true });
      announce(`已切换为 ${agents[key].title}`);
    }
    showLocation();
  }

  function showCreateGroup() {
    if (!editableDraft()) return;
    openSheet('v2-location-create-group', `<form class="session-modal" id="v2-group-create">
      <h2 id="overlay-title">新建分组</h2>
      <input name="name" class="input" required maxlength="80" aria-label="分组名称" placeholder="分组名称" autofocus>
      <p class="error" role="alert" hidden></p>
      <div class="choice-row">${button('取消', 'v2-location-groups')}${button('创建', '', 'blue', 'disabled')}</div>
    </form>`);
  }

  function createDraftGroup(form) {
    if (!editableDraft()) return;
    const name = form.elements.name.value.trim();
    if (!name) return;
    const workspace = workspaceFor(route.hostId);
    if (workspace.groups.some(group => !group.drawerHidden && (group.drawerName || group.name) === name)) {
      const error = form.querySelector('[role="alert"]');
      error.textContent = '该主机下已存在同名分组。';
      error.hidden = false;
      form.elements.name.focus();
      return;
    }
    const id = `v2-group-${++sequence}`;
    workspace.groups.push({ id, name, path: '', branch: '', sessions: [] });
    drawerPreferences().groups = true;
    setDraftGroup(id);
  }

  function openContext(row) {
    if (!drawerOpen || overlay.open || !row.isConnected) return;
    const id = row.dataset.value;
    const workspace = workspaceFor();
    const group = row.dataset.kind === 'group' ? workspace.groups.find(item => item.id === id) : undefined;
    const session = group ? undefined : workspace.sessions[id];
    if (!group && !session) return;
    const item = group || session;
    menuTarget = { id, group: Boolean(group), hostId };
    row.focus({ preventScroll: true });
    const options = [
      ...(group ? [['新建会话', 'v2-new-session', 'plus', id]] : []),
      [item.drawerPinned ? '取消置顶' : '置顶', 'v2-pin', 'pin'],
      ...(group?.id === defaultGroupId ? [] : [['重命名', 'v2-rename', 'edit']]),
      ...(window.horca && (session || group.id !== defaultGroupId)
        ? [[group ? '隐藏分组' : '隐藏会话', 'v2-hide-item', 'eyeOff']]
        : []),
      ...(!window.horca && group && group.id !== defaultGroupId
        ? [['移除分组', 'v2-remove-group', 'trash']]
        : session
          ? [[session.kind === 'terminal' ? '关闭终端' : '删除会话', 'v2-delete-session', 'trash']]
          : [])
    ];
    const root = device.getBoundingClientRect();
    const anchor = row.getBoundingClientRect();
    const height = options.length * 40 + 10;
    const below = anchor.bottom - root.top + 5;
    const top = below + height + 24 < root.height ? below : Math.max(36, anchor.top - root.top - height - 5);
    const left = Math.max(10, anchor.right - root.left - 164);
    openSheet('v2-context', `<section class="v2-context" style="left:${left}px;top:${top}px">
      <h2 id="overlay-title" hidden>${escapeHtml(item.drawerName || item.name || item.title)}</h2>
      ${options.map(([label, act, symbol, value]) => `<button type="button" data-action="${act}" ${value ? valueAttribute(value) : ''} class="${symbol === 'trash' ? 'v2-danger' : ''}">${icon(symbol)}${label}</button>`).join('')}</section>`);
  }

  function contextItem() {
    const workspace = workspaceFor(menuTarget.hostId);
    return menuTarget.group ? workspace.groups.find(group => group.id === menuTarget.id) : workspace.sessions[menuTarget.id];
  }

  function pinContextItem() {
    const item = contextItem();
    item.drawerPinned = item.drawerPinned ? 0 : ++activity;
    closeSheet();
    drawDrawer();
    toast(item.drawerPinned ? '已置顶' : '已取消置顶');
  }

  function setSessionAction() {
    const { id, hostId: targetHost } = menuTarget;
    sessionAction = { id, hostId: targetHost, name: contextItem().title, busy: false };
  }

  function renameContextItem() {
    if (!menuTarget.group) {
      setSessionAction();
      showSessionRename();
      return;
    }
    const group = contextItem();
    openSheet('v2-confirm', `<form class="session-modal" id="v2-group-rename"><h2 id="overlay-title">重命名分组</h2>
      <input name="name" class="input" required maxlength="80" aria-label="分组名称" value="${escapeHtml(group.drawerName || group.name)}" autofocus>
      <div class="choice-row">${button('取消', 'dismiss')}${button('保存', '', 'blue')}</div></form>`);
  }

  function removeGroup(confirm = false) {
    const group = contextItem();
    if (confirm) {
      group.drawerHidden = true;
      closeSheet();
      drawDrawer();
      toast('已移除分组');
      return;
    }
    openSheet('v2-confirm', `<section class="session-modal"><h2 id="overlay-title">移除分组</h2>
      <p>从抽屉移除「${escapeHtml(group.drawerName || group.name)}」。该分组下的会话仍可在「最近」中打开。</p>
      <div class="choice-row">${button('取消', 'dismiss')}${button('移除分组', 'v2-confirm-remove-group', 'delete-confirm')}</div></section>`);
  }

  function hideContextItem(confirm = false) {
    const item = contextItem();
    const isGroup = menuTarget.group;
    if (isGroup && !confirm) {
      openSheet('v2-confirm', `<section class="session-modal"><h2 id="overlay-title">隐藏分组？</h2>
        <p>「${escapeHtml(item.drawerName || item.name)}」将从抽屉的分组列表中隐藏。仍可从「最近」打开此分组的会话。</p>
        <div class="choice-row">${button('取消', 'dismiss')}${button('隐藏分组', 'v2-confirm-hide-group', 'primary')}</div></section>`);
      return;
    }
    item.drawerHidden = true;
    closeSheet();
    drawDrawer();
    drawer.querySelector('[data-action="v2-hidden"]')?.focus({ preventScroll: true });
    toast(isGroup ? '已隐藏分组，可在「已隐藏」中恢复' : '已隐藏会话，可在「已隐藏」中恢复');
  }

  function openHidden(kind = 'groups') {
    if (!hosts.some(host => host.id === hostId)) return;
    hiddenView = { hostId, kind, phase: 'ready', failedId: null, notice: '' };
    if (hiddenDemo === 'loading' || hiddenDemo === 'read-error') {
      loadHidden(hiddenDemo === 'read-error');
    } else renderHidden();
  }

  function loadHidden(fail = false) {
    const view = hiddenView;
    view.phase = 'loading';
    renderHidden();
    setTimeout(() => {
      if (hiddenView !== view || sheet !== 'v2-hidden') return;
      view.phase = fail ? 'error' : 'ready';
      renderHidden();
    }, hiddenDemo === 'loading' ? 1800 : 550);
  }

  function renderHidden() {
    const { kind, phase, failedId, notice } = hiddenView;
    const host = hosts.find(item => item.id === hiddenView.hostId);
    const workspace = workspaceFor(host.id);
    const items = hiddenItems(workspace);
    const groups = kind === 'groups';
    const rows = groups ? items.groups.map(group => [group.id, group]) : items.sessions;
    const tabs = [['groups', '分组'], ['sessions', '会话']].map(([key, label]) =>
      `<button type="button" class="v2-hidden-tab" data-action="v2-hidden-kind" ${valueAttribute(key)} aria-pressed="${kind === key}">
        ${label}${phase === 'ready' ? ` <span class="v2-hidden-count">${items[key].length}</span>` : ''}</button>`).join('');
    const list = rows.map(([id, item]) => {
      const group = groups ? item : sessionGroup(workspace, id);
      const name = groups ? item.drawerName || item.name : item.title;
      const location = groups ? (group.branch ? `工作树 ${group.branch}` : '')
        : `${group?.drawerName || group?.name || defaultGroupName}${group?.drawerHidden ? '（已隐藏）' : ''}`;
      const failed = id === failedId;
      return `<li class="v2-hidden-row">
        <span class="v2-hidden-mark">${icon(groups ? 'folder' : 'conversation')}</span>
        <span class="v2-hidden-label"><strong title="${escapeHtml(name)}">${escapeHtml(name)}</strong>
          ${location ? `<small>${escapeHtml(location)}</small>` : ''}
          ${failed ? '<small class="error" role="alert">保存失败，请重试。</small>' : ''}</span>
        ${button(failed ? '重试' : '取消隐藏', 'v2-unhide', 'v2-unhide', `${valueAttribute(id)} aria-label="${failed ? '重试取消隐藏' : '取消隐藏'} ${escapeHtml(name)}"`)}
      </li>`;
    }).join('');
    let content = list ? `<ul class="v2-hidden-list">${list}</ul>` : `<div class="v2-hidden-state">${icon(groups ? 'folder' : 'conversation')}<p>没有隐藏的${groups ? '分组' : '会话'}</p></div>`;
    if (phase === 'loading') content = `<div class="v2-hidden-state" role="status">${spinner(true)}<p>正在读取隐藏记录…</p></div>`;
    if (phase === 'error') content = `<div class="v2-hidden-state"><p role="alert">无法读取本机隐藏记录</p>${button('重试', 'v2-hidden-retry', 'v2-unhide')}</div>`;
    const scrollTop = overlay.querySelector('.v2-hidden-content')?.scrollTop ?? 0;
    openSheet('v2-hidden', `<section class="sheet v2-hidden-sheet">
      ${sheetHeader('已隐藏', host.name, '关闭')}
      <div class="v2-hidden-tabs" role="group" aria-label="隐藏类型">${tabs}</div>
      <div class="v2-hidden-content" aria-busy="${phase === 'loading'}">${content}</div>
      ${notice ? `<p class="v2-hidden-notice" role="status">${icon('check')}${notice}</p>` : ''}
    </section>`);
    overlay.querySelector('.v2-hidden-content').scrollTop = scrollTop;
  }

  function setHiddenKind(kind) {
    hiddenView.kind = kind;
    hiddenView.failedId = null;
    hiddenView.notice = '';
    renderHidden();
    overlay.querySelector('.v2-hidden-content').scrollTop = 0;
    overlay.querySelector('.v2-hidden-tab[aria-pressed="true"]').focus({ preventScroll: true });
  }

  function unhideItem(id) {
    const workspace = workspaceFor(hiddenView.hostId);
    const isGroup = hiddenView.kind === 'groups';
    const item = isGroup ? workspace.groups.find(group => group.id === id) : workspace.sessions[id];
    if (!item?.drawerHidden || hiddenView.phase !== 'ready') return;
    if (simulateRestoreError) {
      simulateRestoreError = false;
      hiddenView.failedId = id;
      hiddenView.notice = '';
      renderHidden();
      overlay.querySelector(`.v2-unhide[data-value="${CSS.escape(id)}"]`)?.focus({ preventScroll: true });
      return;
    }
    item.drawerHidden = false;
    if (isGroup) {
      item.drawerExpanded = true;
      drawerPreferences().groups = true;
    }
    hiddenView.failedId = null;
    hiddenView.notice = isGroup ? '已取消隐藏分组'
      : sessionGroup(workspace, id)?.drawerHidden ? '会话已回到「最近」，所属分组仍隐藏' : '已取消隐藏会话';
    drawDrawer();
    sheetTrigger = drawer.querySelector('[data-action="v2-hidden"]');
    renderHidden();
    (overlay.querySelector('.v2-unhide') || overlay.querySelector('.v2-hidden-tab[aria-pressed="true"]'))?.focus({ preventScroll: true });
  }

  function reconnect(fail = false) {
    const id = route.hostId;
    if (!id) return;
    const workspace = workspaceFor(id);
    if (workspace.phase === 'loading') return;
    workspace.phase = 'loading';
    render({ keep: true });
    setTimeout(() => {
      workspace.phase = fail ? 'error' : 'ready';
      if (route.hostId !== id) return;
      if (connectionReview && !fail && route.page === 'chat') {
        const target = route;
        const chat = getConversation(target);
        if (chat.phase === 'ready') {
          chat.phase = 'loading';
          setTimeout(() => {
            chat.phase = 'ready';
            if (chatIsOpen(target)) render({ keep: true });
          }, 1800);
        }
      }
      if (route.page === 'workspace' && !fail) withinDrawer(landing(id), true);
      else if (route.page === 'chat' || route.page === 'workspace') render({ keep: true });
    }, 720);
  }

  views.chat = () => sharedChatView(renderChatHeader);
  views.hosts = views.workspace = renderHome;
  render = options => {
    if (route.page === 'chat') {
      const current = workspaceFor(route.hostId).sessions[route.sessionId];
      if (current && !current.draftGroupId) lastSessionByHost.set(route.hostId, route.sessionId);
    }
    sharedRender(options);
    placeHeaderActions();
    if (sheet.startsWith('v2-location')) sheetTrigger = app.querySelector('[data-action="v2-location"]');
    drawDrawer();
    applyDrawerSide();
  };
  navigate = (next, replace) => {
    if (next.hostId) hostId = next.hostId;
    if (!keepDrawerOnNavigate) setDrawer(false, false);
    sharedNavigate(next.page === 'workspace' ? landing(next.hostId) : next, replace);
  };
  updateSession = (target, changes) => {
    sharedUpdateSession(target, changes);
    const workspace = workspaceFor(target.hostId);
    const session = workspace.sessions[target.sessionId];
    if (session && Object.hasOwn(changes, 'updated')) {
      session.activityAt = ++activity;
      if (session.draftGroupId) {
        const group = sessionGroup(workspace, target.sessionId) || defaultGroup(workspace);
        group.sessions.unshift(target.sessionId);
        group.drawerExpanded = true;
        session.title = Array.from(changes.preview.replace(/\s+/g, ' ')).slice(0, 36).join('') || session.title;
        delete session.draftGroupId;
        if (sheet === 'v2-location' && chatIsOpen(target)) showLocation();
      }
    }
    drawDrawer();
  };
  refreshSessionList = (workspace, focusId) => {
    if (route.page === 'chat' && route.hostId === hostId && !workspace.sessions[route.sessionId]) withinDrawer(landing(hostId), true);
    else render({ keep: true });
    if (focusId) drawer.querySelector(`[data-kind="session"][data-value="${focusId}"]`)?.focus({ preventScroll: true });
  };
  Object.assign(actions, {
    'v2-open-drawer': () => setDrawer(true),
    'v2-close-drawer': () => setDrawer(false),
    'v2-host-picker': () => showHosts(),
    'v2-manage-hosts': () => showHosts(true),
    'v2-pick-host': pickHost,
    'v2-remove-host': showRemoveHost,
    'v2-confirm-remove-host': removeHost,
    'v2-drawer-new-session': openNewSessionSetup,
    'v2-new-setup': showNewSessionSetup,
    'v2-new-groups': showNewSessionGroups,
    'v2-new-agents': showNewSessionAgents,
    'v2-new-models': showNewSessionModels,
    'v2-new-efforts': showNewSessionEfforts,
    'v2-new-set-group': setNewSessionGroup,
    'v2-new-set-agent': setNewSessionAgent,
    'v2-new-set-model': setNewSessionModel,
    'v2-new-set-effort': setNewSessionEffort,
    'v2-new-retry': loadNewSessionModels,
    'v2-new-confirm': confirmNewSession,
    'v2-new-session': groupId => startSession(groupId),
    'v2-open-paired-draft': id => {
      hostId = id;
      startSession(undefined, undefined, true);
    },
    'v2-new-in-current-group': startInCurrentGroup,
    'v2-location': showLocation,
    'v2-location-hosts': showLocationHosts,
    'v2-location-groups': showLocationGroups,
    'v2-location-agents': showLocationAgents,
    'v2-set-host': setDraftHost,
    'v2-set-group': setDraftGroup,
    'v2-set-agent': setDraftAgent,
    'v2-create-group': showCreateGroup,
    'v2-add-group': () => { drawerPreferences().groups = true; newProject(); },
    'v2-section-toggle': key => { const state = drawerPreferences(); state[key] = !state[key]; drawDrawer(); },
    'v2-more': () => { const state = drawerPreferences(); state.more = !state.more; drawDrawer(); },
    'v2-group-toggle': id => {
      const group = workspaceFor().groups.find(item => item.id === id);
      group.drawerExpanded = !group.drawerExpanded;
      drawDrawer();
      drawer.querySelector(`[data-kind="group"][data-value="${id}"]`)?.focus({ preventScroll: true });
    },
    'v2-pin': pinContextItem,
    'v2-rename': renameContextItem,
    'v2-delete-session': () => { setSessionAction(); showSessionDelete(); },
    'v2-remove-group': () => removeGroup(),
    'v2-confirm-remove-group': () => removeGroup(true),
    'v2-hide-item': () => hideContextItem(),
    'v2-confirm-hide-group': () => hideContextItem(true),
    'v2-hidden': openHidden,
    'v2-hidden-kind': setHiddenKind,
    'v2-hidden-retry': () => loadHidden(),
    'v2-unhide': unhideItem,
    'v2-reconnect': () => reconnect(),
    'v2-demo-complete': () => {
      if (route.page !== 'chat') return;
      const chat = getConversation();
      if (!chat.working) return;
      chat.working = false;
      chat.turn += 1;
      chat.messages.push({ type: 'assistant', text: '已完成当前任务检查并同步最新结果。', time: currentTime() });
      updateSession(route, { status: 'idle', preview: '已完成当前任务检查并同步最新结果。', updated: '刚刚' });
      render({ bottom: true });
    }
  });

  overlay.addEventListener('input', event => {
    const form = event.target.form;
    if (form?.id !== 'v2-group-create') return;
    form.querySelector('button[type="submit"]').disabled = !event.target.value.trim();
    form.querySelector('[role="alert"]').hidden = true;
  });

  overlay.addEventListener('submit', event => {
    if (event.target.id === 'v2-group-create') {
      event.preventDefault();
      createDraftGroup(event.target);
      return;
    }
    if (event.target.id !== 'v2-group-rename') return;
    event.preventDefault();
    const input = event.target.elements.name;
    const title = input.value.trim();
    if (!title) { input.focus(); return; }
    contextItem().drawerName = title;
    closeSheet();
    drawDrawer();
    toast('已重命名分组');
  });

  drawer.addEventListener('pointerdown', event => {
    if (event.button !== 0 || !event.isPrimary) return;
    const row = event.target.closest('[data-kind]');
    const direction = device.dataset.drawerSide === 'right' ? 1 : -1;
    swipe = { id: event.pointerId, x: event.clientX, y: event.clientY, direction, open: false };
    if (!row) return;
    const timer = setTimeout(() => {
      if (!drawerOpen || overlay.open || !row.isConnected) return;
      suppressLongPressClick = true;
      openContext(row);
    }, 500);
    sessionPress = { timer, id: event.pointerId, x: event.clientX, y: event.clientY };
  });
  edge.addEventListener('pointerdown', event => {
    if (event.button !== 0 || !event.isPrimary || !app.querySelector('.v2-toggle')) return;
    const direction = device.dataset.drawerSide === 'right' ? -1 : 1;
    swipe = { id: event.pointerId, x: event.clientX, y: event.clientY, direction, open: true };
  });
  document.addEventListener('pointerup', event => {
    if (swipe?.id !== event.pointerId) return;
    const { x, y, direction, open } = swipe;
    swipe = undefined;
    const dx = (event.clientX - x) * direction;
    if (!overlay.open && dx > 48 && dx > Math.abs(event.clientY - y) * 1.25) {
      suppressLongPressClick = true;
      setDrawer(open);
    }
    applyDrawerSide();
  });
  document.addEventListener('pointercancel', event => {
    if (swipe?.id !== event.pointerId) return;
    swipe = undefined;
    applyDrawerSide();
  });
  drawer.addEventListener('contextmenu', event => {
    const row = event.target.closest('[data-kind]');
    if (row) { event.preventDefault(); openContext(row); }
  });
  drawer.addEventListener('keydown', event => {
    const row = event.target.closest('[data-kind]');
    if (row && (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10'))) {
      event.preventDefault();
      openContext(row);
    }
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && drawerOpen && !overlay.open && !event.defaultPrevented) {
      event.preventDefault();
      setDrawer(false);
    }
  });
  window.addEventListener('popstate', () => {
    if (route.hostId) hostId = route.hostId;
    setDrawer(false, false);
    if (route.page === 'workspace' || route.page === 'hosts' && hosts.length) navigate(landing(hostId), true);
  });

  if (hostId) {
    const workspace = workspaceFor();
    if (route.page === 'hosts' || route.page === 'workspace' || route.sessionId && !workspace.sessions[route.sessionId]) prepareRoute(landing(hostId));
  }
  if (params.get('review') === 'resume' || connectionReview) {
    document.getElementById('v2-resume-review').hidden = false;
    document.body.classList.add('v2-resume-preview');
    document.getElementById('v2-resume').addEventListener('click', () => reconnect());
    document.getElementById('v2-resume-offline').addEventListener('click', () => reconnect(true));
  }
  const grip = params.get('grip');
  if (grip !== null) {
    const select = document.getElementById('v2-grip');
    const states = ['left', 'right', 'both', 'unknown'];
    select.value = states.includes(grip) ? grip : 'unknown';
    const updateGrip = () => {
      requestedDrawerSide = smartGripSupported && smartGripEnabled && select.value === 'right' ? 'right' : 'left';
      applyDrawerSide();
    };
    document.addEventListener('orca-smart-grip-change', updateGrip);
    document.getElementById('v2-grip-review').hidden = false;
    document.body.classList.add('v2-grip-preview');
    select.addEventListener('change', updateGrip);
    updateGrip();
  }
};
