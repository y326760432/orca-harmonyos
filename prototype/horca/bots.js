'use strict';

window.horcaBots = (() => {
  const examples = [
    { id: 'project-review', name: '项目审阅', agent: 'Codex', home: 'bot-review-home', chats: [
      { id: 'bot-review-harmony', title: '核对 HarmonyOS 1.0.1 的改动', time: '今天 14:20', reply: '已梳理当前分支的改动，可以继续核对会话入口。' },
      { id: 'bot-review-notify', title: '检查通知跳转', time: '昨天', reply: '已复核通知携带的会话 ID。' }
    ] },
    { id: 'notes', name: '会议记录', agent: 'Claude', home: 'bot-notes-home', chats: [] },
    { id: 'weekly', name: '周报助手', agent: 'Codex', home: '', paused: true, chats: [] }
  ];
  const mark = `<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="7" width="16" height="12" rx="4"/><path d="M12 3v4M2 12v3m20-3v3M9 12h.01M15 12h.01m-5 3h4"/></svg>`;
  let view;

  function drawerButton(hostId) {
    return `<button class="bots-drawer-link" type="button" data-action="bots-open" ${valueAttribute(hostId)} aria-haspopup="dialog">
      ${mark}<span class="grow">Bots</span>${symbol('right')}</button>`;
  }

  function botRows() {
    return examples.map(bot => `<button type="button" class="bots-row" data-action="bots-select" ${valueAttribute(bot.id)}>
      <span class="bots-avatar" aria-hidden="true">${bot.name[0]}</span>
      <span class="bots-label grow"><strong>${escapeHtml(bot.name)}</strong><small>${escapeHtml(bot.agent)}${bot.paused ? ' · 已暂停' : ''}</small></span>
      ${symbol('right')}</button>`).join('');
  }

  function botChats(bot) {
    const home = bot.home ? `<button type="button" class="bots-row bots-home" data-action="bots-chat" ${valueAttribute(bot.home)}>
      <span class="bots-avatar">${mark}</span><span class="bots-label grow"><strong>主会话</strong><small>${escapeHtml(bot.agent)}</small></span>${symbol('right')}</button>`
      : '<p class="bots-empty">此 Bot 尚无主会话，请在电脑端打开后刷新。</p>';
    const chats = bot.chats.map(chat => `<button type="button" class="bots-row" data-action="bots-chat" ${valueAttribute(chat.id)}>
      <span class="bots-label grow"><strong>${escapeHtml(chat.title)}</strong><small>${escapeHtml(chat.time)}</small></span>${symbol('right')}</button>`).join('');
    return `<div class="bots-card">${home}</div><section class="bots-history" aria-label="历史会话"><h3>历史会话</h3>
      ${chats ? `<div class="bots-card">${chats}</div>` : '<p class="bots-empty">暂无历史会话</p>'}</section>`;
  }

  function renderBots() {
    const { host, bot, phase } = view;
    const title = bot ? escapeHtml(bot.name) : 'Bots';
    let body;
    if (phase === 'loading') {
      body = `<div class="bots-state" role="status">${spinner(true)}<p>${bot ? '正在读取 Bot 会话…' : '正在读取 Bots…'}</p></div>`;
    } else if (phase === 'error' || phase === 'offline') {
      body = `<div class="bots-state"><p role="alert">${phase === 'offline' ? '主机离线，暂时无法连接' : bot ? '无法读取 Bot 会话' : '无法读取 Bots'}</p>${button('重试', 'bots-retry', 'md')}</div>`;
    } else if (phase === 'empty' || phase === 'disabled') {
      body = `<div class="bots-state">${mark}<strong>${phase === 'empty' ? '暂无 Bot' : '主机尚未启用 Bots'}</strong>
        <p>${phase === 'empty' ? '在电脑端 Orca 创建 Bot 后刷新。' : '在电脑端 Orca 的设置中启用 Bots 后刷新。'}</p>${button('刷新', 'bots-retry', 'md')}</div>`;
    } else {
      body = bot ? botChats(bot) : `<div class="bots-card">${botRows()}</div>`;
    }
    openSheet('bots', `<section class="sheet bots-sheet">
      <header class="row spread">
        ${bot ? `<button type="button" class="btn icon round v2-sheet-close" data-action="bots-back" aria-label="返回 Bots">${symbol('right')}</button>` : ''}
        <div class="grow"><h2 id="overlay-title">${title}</h2><p>${escapeHtml(host.name)}</p></div>${sheetCloseButton()}
      </header>
      <div class="bots-content" aria-busy="${phase === 'loading'}">${body}</div>
    </section>`);
  }

  function load(bot, scenario) {
    view = { host: view.host, bot, phase: 'loading' };
    const request = view;
    renderBots();
    setTimeout(() => {
      if (view !== request || sheet !== 'bots') return;
      request.phase = scenario === 'loading' ? 'ready' : scenario;
      renderBots();
    }, scenario === 'loading' ? 1750 : 240);
  }

  function open(hostId, initialBot = '') {
    const host = hosts.find(entry => entry.id === hostId);
    if (!host) return;
    const scenario = params.get('bots') || (hostId === 'mac' ? 'ready' : 'empty');
    view = { host, bot: examples.find(bot => bot.id === initialBot), phase: scenario };
    if (scenario === 'loading') load(view.bot, scenario);
    else renderBots();
  }

  function openChat(id) {
    const { host, bot } = view;
    const isHome = id === bot.home;
    const entry = isHome ? { title: `${bot.name} · 主会话`, reply: '你好，今天想一起处理哪项工作？' } : bot.chats.find(chat => chat.id === id);
    if (!entry) return;
    const workspace = getWorkspace(host.id);
    const route = { page: 'chat', hostId: host.id, sessionId: id };
    if (!workspace.sessions[id]) {
      workspace.sessions[id] = { title: entry.title, agent: bot.agent, kind: 'chat', status: 'idle', updated: '刚刚' };
      getConversation(route).messages.push({ type: 'assistant', text: entry.reply, time: '14:20' });
    }
    navigate(route);
  }

  function init() {
    Object.assign(actions, {
      'bots-open': hostId => open(hostId),
      'bots-select': id => load(examples.find(bot => bot.id === id), params.get('bots') === 'chat-error' ? 'error' : 'ready'),
      'bots-chat': openChat,
      'bots-back': () => open(view.host.id),
      'bots-retry': () => load(view.bot, view.host.id === 'mac' ? 'ready' : 'empty')
    });
  }

  return { drawerButton, init, open };
})();
