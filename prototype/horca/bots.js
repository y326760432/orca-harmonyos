'use strict';

window.horcaBots = (() => {
  const catalogs = {
    mac: [
      { id: 'project-review', name: '项目审阅', agent: 'DeepSeek Harness', home: 'bot-review-home', reply: '已看过当前分支，可以继续核对会话入口。' },
      { id: 'notes', name: '会议记录', agent: 'Qwen Code', home: 'bot-notes-home', reply: '今天要整理哪次会议的记录？' },
      { id: 'weekly', name: '周报助手', agent: 'DeepSeek Harness', home: '' }
    ],
    windows: [
      { id: 'build', name: '构建助手', agent: 'DeepSeek Harness', home: 'bot-build-home', reply: '我可以帮你查看 Windows 主机上的构建记录。' },
      { id: 'project-review', name: '项目审阅', agent: 'Qwen Code', home: 'bot-review-windows-home', reply: '这是 Windows 主机上项目审阅的主会话。' }
    ]
  };
  const mark = `<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="7" width="16" height="12" rx="4"/><path d="M12 3v4M2 12v3m20-3v3M9 12h.01M15 12h.01m-5 3h4"/></svg>`;
  let expanded = false;
  let currentHost = '';
  let connection = '';
  let phase = 'idle';
  let bots = [];
  let request = 0;
  let redraw;

  function refreshFocus() {
    redraw();
    document.querySelector('#v2-drawer [data-action="bots-toggle"]')?.focus({ preventScroll: true });
  }

  function load(retry = false) {
    const scenario = retry ? 'ready' : params.get('bots') || 'ready';
    const host = currentHost;
    const token = ++request;
    phase = 'loading';
    bots = [];
    setTimeout(() => {
      if (token !== request || !expanded || host !== currentHost) return;
      bots = catalogs[host] || [];
      if (scenario === 'long') {
        bots = bots.concat(Array.from({ length: 24 }, (_, index) => ({
          id: `demo-${index + 1}`, home: `bot-demo-${index + 1}-home`,
          name: `项目助手 ${index + 1}`, agent: 'DeepSeek Harness', reply: '这是用于审核滚动的示例主会话。'
        })));
      }
      phase = ['empty', 'disabled', 'error', 'offline'].includes(scenario) ? scenario : bots.length ? 'ready' : 'empty';
      redraw();
    }, scenario === 'loading' ? 1750 : 330);
  }

  function rows(host) {
    return bots.map(bot => {
      const active = route.page === 'chat' && route.hostId === host && route.sessionId === bot.home;
      const label = `<span class="bots-label grow"><span class="ellipsis v2-sess-title">${escapeHtml(bot.name)}</span>
        ${bot.home ? '' : '<small>暂无主会话</small>'}</span>`;
      return bot.home
        ? `<button type="button" class="v2-entry bots-row" data-action="bots-chat" ${valueAttribute(bot.id)} aria-current="${active}">
            ${label}${renderSessionAgent(bot.agent)}</button>`
        : `<div class="v2-entry bots-row" aria-disabled="true">${label}${renderSessionAgent(bot.agent)}</div>`;
    }).join('');
  }

  function state() {
    if (phase === 'loading') {
      return `<div class="bots-state" role="status">${spinner(true)}<span>正在读取 Bots…</span></div>`;
    }
    const text = {
      offline: '主机离线，暂时无法连接',
      error: '无法读取 Bots',
      empty: '暂无 Bot',
      disabled: '主机尚未启用 Bots'
    }[phase];
    const action = phase === 'offline' || phase === 'error' ? '重试' : '刷新';
    return `<div class="bots-state"><span role="status">${text}</span>${button(action, 'bots-retry', 'v2-more')}</div>`;
  }

  function drawerTree(host, workspacePhase, update, chevron) {
    redraw = update;
    if (host !== currentHost || workspacePhase !== connection) {
      currentHost = host;
      connection = workspacePhase;
      request++;
      bots = [];
      phase = 'idle';
    }
    if (!host) return '';
    if (expanded && phase === 'idle') {
      if (connection === 'ready') load();
      else phase = connection === 'loading' ? 'loading' : 'offline';
    }
    return `<section class="bots-tree" aria-label="Bots">
      <button class="v2-entry bots-drawer-link" type="button" data-action="bots-toggle" ${valueAttribute(host)}
        aria-expanded="${expanded}" aria-controls="v2-bots-children">
        ${mark}<span class="grow">Bots</span>${chevron}</button>
      <div id="v2-bots-children" class="v2-group-items" ${expanded ? '' : 'hidden'}>
        ${expanded ? phase === 'ready' ? rows(host) : state() : ''}</div></section>`;
  }

  function openChat(id) {
    if (!expanded || phase !== 'ready' || connection !== 'ready' || route.hostId !== currentHost) return;
    const bot = bots.find(entry => entry.id === id);
    if (!bot?.home) return;
    const workspace = getWorkspace(currentHost);
    const next = { page: 'chat', hostId: currentHost, sessionId: bot.home };
    if (!workspace.sessions[bot.home]) {
      workspace.sessions[bot.home] = {
        title: bot.name, agent: bot.agent, kind: 'chat', status: 'idle', updated: '刚刚',
        botName: bot.name, botHomeFor: bot.id
      };
      getConversation(next).messages.push({ type: 'assistant', text: bot.reply, time: '14:20' });
    }
    navigate(next);
  }

  function previewSideChat() {
    const bot = catalogs.mac[0];
    const workspace = getWorkspace('mac');
    if (workspace.phase !== 'ready') return;
    const next = { page: 'chat', hostId: 'mac', sessionId: 'bot-review-side' };
    workspace.sessions[next.sessionId] = {
      title: '核对发布清单', botName: bot.name, agent: bot.agent, kind: 'chat', status: 'idle', updated: '刚刚'
    };
    getConversation(next).messages.push({ type: 'assistant', text: '我已整理待核对的发布项。', time: '14:23' });
    prepareRoute(next);
  }

  function init() {
    Object.assign(actions, {
      'bots-toggle': host => {
        if (host !== currentHost) return;
        expanded = !expanded;
        request++;
        bots = [];
        phase = 'idle';
        refreshFocus();
      },
      'bots-chat': openChat,
      'bots-retry': () => {
        if (!expanded) return;
        if (connection === 'ready') {
          load(true);
          refreshFocus();
        } else {
          actions['v2-reconnect']();
        }
      }
    });
  }

  return { drawerTree, init, previewSideChat };
})();
