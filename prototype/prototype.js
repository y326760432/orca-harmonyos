'use strict';

const app = document.getElementById('app');
const overlay = document.getElementById('overlay');
const toastRegion = document.getElementById('toast');
const notificationBanner = document.getElementById('notification-banner');
const appName = app.getAttribute('aria-label') || 'Orca';
const params = new URLSearchParams(location.search);
const notificationPreview = params.get('notify');
const notificationStorageKey = 'orca-ui-notification-settings';
const notificationSettings = loadNotificationSettings();
const smartGripStorageKey = 'orca-ui-smart-grip';
const smartGripSupported = params.get('grip') !== 'unsupported';
let smartGripEnabled = loadSmartGripEnabled();
const hosts = params.get('scenario') === 'empty' ? [] : demoHosts.slice();
const workspaceStates = new Map();
const conversations = new Map();
const viewPositions = new Map();
const chatTablePositions = new Map();
const attachmentsById = new Map();
const openDetails = new Set();
const terminalScroll = new Map();
const chatHistoryObserver = new ResizeObserver(entries => {
  const stream = entries[0]?.target.closest('.stream');
  if (stream) updateChatBottomButton(stream);
});
const statuses = { working: '进行中', attention: '待确认', idle: '空闲', sleeping: '休眠', error: '异常' };
const filters = { all: '全部', chat: '对话', terminal: '终端', active: '进行中' };
const sessionOperationLabels = {
  rename: { success: '已重命名会话', failure: '重命名失败' },
  delete: { success: '已删除会话', failure: '删除失败' }
};
let sequence = 0;
let toastTimer;
let sheet = '';
let sheetTrigger;
let projectForm;
let directoryBrowser;
let createSession;
let sessionAction;
let sessionPress;
let suppressLongPressClick = false;
let cacheStatus = '';
const usageScenario = params.get('usage');
const USAGE_DISPLAY_MODE_KEY = 'orca-prototype-usage-display-mode';
function resolveInitialUsageDisplayMode() {
  const param = params.get('usageMode');
  if (param === 'used' || param === 'remaining') return param;
  try {
    const saved = localStorage.getItem(USAGE_DISPLAY_MODE_KEY);
    if (saved === 'used' || saved === 'remaining') return saved;
  } catch {}
  return 'remaining';
}
let usageDisplayMode = resolveInitialUsageDisplayMode();
let usagePhase = ['loading', 'error', 'empty', 'offline'].includes(usageScenario) ? usageScenario : 'ready';
let usageRefreshTimer;
const usageActiveAccounts = new Map();
let usageSwitchPending = '';
let usageSwitchFailed = '';
let usageSwitchFailureSimulated = false;
let usagePull;
const usagePullThreshold = 84;
let notificationHint = '';
let pendingNotificationPermission;
let notificationBannerTimer;
let swipeOpen = '';
let swipeStart;
let ignoreHostClickUntil = 0;
let voiceMode = false;
let voiceGranted = params.get('voice') === 'denied' ? false : params.get('voice') === 'prompt' ? false : true;
let voicePress;
let voiceSeq = 0;
let modelSheetBusy = false;
let modelSheetLoading = params.get('scenario') === 'model-loading';
let pair = newPair();
function defaultPreviewState() {
  return {
    source: false,
    wrap: params.get('codeWrap') === '1',
    loading: params.get('codeState') === 'loading'
  };
}
let previewState = defaultPreviewState();
const fileDownloadScenario = params.get('fileDownload');
const initialDocumentPhase = ['loading', 'error', 'missing', 'empty', 'unsupported'].includes(fileDownloadScenario)
  ? fileDownloadScenario : 'ready';
const workbookSheets = { summary: '销售汇总', detail: '销售明细' };
const documentPreviewIds = ['workbook', 'reportPdf', 'reportDocx'];
let documentView = { phase: initialDocumentPhase, sheet: 'summary', offsets: {} };
const videoReviewScenario = params.get('videoReview');
const videoPreviewIds = ['videoMain', 'videoChapter1', 'videoEmpty', 'videoUnsupported'];
const videoPlaybackRates = [0.75, 1, 1.25, 1.5, 2];
const videoCachedIds = new Set();
let videoDownloadTimer = 0;
let videoPlaybackTimer = 0;
function initialVideoPhaseFor(fileId) {
  const file = demoFiles[fileId];
  if (videoReviewScenario === 'loading') return 'loading';
  if (videoReviewScenario === 'missing') return 'missing';
  if (videoReviewScenario === 'error') return 'error';
  if (videoReviewScenario === 'empty' || file?.empty) return 'empty';
  if (videoReviewScenario === 'unsupported' || file?.unsupported) return 'unsupported';
  return 'ready';
}
function defaultVideoState(fileId = 'videoMain') {
  const phase = initialVideoPhaseFor(fileId);
  return {
    fileId,
    phase,
    progress: phase === 'loading' ? 42 : (phase === 'ready' || phase === 'unsupported' ? 100 : 0),
    playing: phase === 'ready',
    currentTime: phase === 'ready' ? 14 : 0,
    muted: Boolean(demoFiles[fileId]?.silent),
    rate: 1,
    landscape: params.get('videoLandscape') === '1',
    chromeVisible: true,
    savingGallery: false,
    saveGalleryFailedOnce: false,
    saveFileFailedOnce: false
  };
}
let videoView = defaultVideoState('videoMain');
const initialSvgState = ['loading', 'error', 'empty'].includes(params.get('svg')) ? params.get('svg') : 'ready';
const inlineSvgStates = { visual: initialSvgState, svg: initialSvgState };
let route = routeFromLocation();
let depth = 0;

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>'"]/g, character => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', "'": '&#39;', '"': '&quot;' })[character]);
}

function button(label, action, classes = '', attributes = '') {
  const binding = action ? `type="button" data-action="${action}"` : 'type="submit"';
  return `<button ${binding} class="btn ${classes}" ${attributes}>${escapeHtml(label)}</button>`;
}

function valueAttribute(value) {
  return `data-value="${escapeHtml(value)}"`;
}

function backButton(text = '‹') {
  return button(text, 'back', text === '‹' ? 'icon round back' : '', 'aria-label="返回"');
}

function spinner(small = false) {
  return `<span class="spinner${small ? ' small' : ''}" aria-hidden="true"></span>`;
}

function loading(text) {
  return `<div class="center-state" role="status">${spinner()}<p class="muted">${escapeHtml(text)}</p></div>`;
}

function panelHeader(title, classes = 'plain-bar') {
  return `<header class="topbar ${classes}">${backButton('返回')}<h1>${title}</h1></header>`;
}

function settingsHeader(title) {
  return `<header class="topbar settings-bar">
    <button class="btn icon round settings-glass-back" type="button" data-action="back" aria-label="返回">
      ${glyph('chevron')}
    </button>
    <h1>${title}</h1>
  </header>`;
}

function sheetCloseButton() {
  return `<button type="button" class="btn icon round v2-sheet-close" data-action="dismiss" aria-label="关闭">${glyph('close')}</button>`;
}

function sheetHeader(title, subtitle = '', cancel = '取消') {
  const dismiss = !cancel ? '' : (cancel === '关闭' && overlay.closest('.device-v2') ? sheetCloseButton() : button(cancel, 'dismiss', 'sm'));
  return `<header class="row spread"><div class="grow"><h2 id="overlay-title">${title}</h2>
    ${subtitle ? `<p class="muted">${escapeHtml(subtitle)}</p>` : ''}</div>${dismiss}</header>`;
}

function toast(message) {
  clearTimeout(toastTimer);
  if (overlay.open && toastRegion.parentElement !== overlay) overlay.append(toastRegion);
  toastRegion.textContent = message;
  toastTimer = setTimeout(() => { toastRegion.textContent = ''; }, 1900);
}

async function copyText(value, message = '已复制到剪贴板') {
  try {
    await navigator.clipboard.writeText(value);
  } catch {
    const temp = document.createElement('textarea');
    temp.value = value;
    temp.style.cssText = 'position:fixed;opacity:0';
    app.append(temp);
    temp.select();
    const copied = document.execCommand('copy');
    temp.remove();
    if (!copied) {
      toast('复制失败，请选中文字后复制');
      return;
    }
  }
  toast(message);
}

function savedTheme() {
  try { return localStorage.getItem('orca-ui-theme'); } catch { return null; }
}

function setTheme(theme) {
  document.documentElement.dataset.theme = theme;
  try { localStorage.setItem('orca-ui-theme', theme); } catch { /* Keep the theme in this tab. */ }
}

function isMarkdownTablePreview(sessionId, fileId) {
  return sessionId === 'markdown-table' && fileId?.startsWith('table-');
}

function routeFromLocation() {
  const [page, hostId, sessionId, fileId] = location.hash.slice(1).split('/');
  if (page === 'settings' || page === 'pair' || page === 'usage' || page === 'proxy') return { page };
  if (['workspace', 'chat', 'preview'].includes(page) && hosts.some(host => host.id === hostId)) {
    if (page === 'workspace') return { page, hostId };
    const workspace = getWorkspace(hostId);
    if (!Object.hasOwn(workspace.sessions, sessionId)) return { page: 'workspace', hostId };
    if (page === 'preview' && (Object.hasOwn(demoFiles, fileId) || isMarkdownTablePreview(sessionId, fileId))) {
      return { page, hostId, sessionId, fileId };
    }
    return { page: 'chat', hostId, sessionId };
  }
  return { page: 'hosts' };
}

function routePath(target = route) {
  return [target.page, target.hostId, target.sessionId, target.fileId].filter(Boolean).join('/');
}

function rememberView() {
  const scroll = app.querySelector('[data-scroll]');
  if (scroll) viewPositions.set(routePath(), scroll.scrollTop);
  app.querySelectorAll('[data-chat-table]').forEach(table => {
    chatTablePositions.set(`${routePath()}/${table.dataset.chatTable}`, table.scrollLeft);
  });
}

function prepareRoute(next) {
  stopVideoTimers();
  if (next.page === 'pair' && route.page !== 'pair') pair = newPair();
  if (next.page === 'preview' && routePath(next) !== routePath()) {
    previewState = defaultPreviewState();
    documentView = { phase: initialDocumentPhase, sheet: 'summary', offsets: {} };
    if (videoPreviewIds.includes(next.fileId)) {
      videoView = defaultVideoState(next.fileId);
    }
  }
  if (next.page === 'settings' && route.page !== 'settings') notificationHint = '';
  route = next;
}

function navigate(next, replace = false) {
  rememberView();
  if (overlay.open) closeSheet();
  prepareRoute(next);
  if (!replace) depth += 1;
  history[replace ? 'replaceState' : 'pushState']({ orcaDepth: depth }, '', `#${routePath()}`);
  render({ restore: true });
}

function goBack() {
  if (overlay.open) {
    dismissSheet();
    return;
  }
  if (depth > 0) {
    history.back();
    return;
  }
  const { page, hostId, sessionId } = route;
  if (page === 'preview') navigate({ page: 'chat', hostId, sessionId }, true);
  else if (page === 'usage' || page === 'proxy') navigate({ page: 'settings' }, true);
  else if (page === 'chat') navigate({ page: 'workspace', hostId }, true);
  else if (page !== 'hosts') navigate({ page: 'hosts' }, true);
}

window.addEventListener('popstate', () => {
  rememberView();
  if (overlay.open) closeSheet();
  const next = routeFromLocation();
  depth = history.state?.orcaDepth ?? 0;
  prepareRoute(next);
  render({ restore: true });
});

function activeHost() {
  return hosts.find(host => host.id === route.hostId);
}

function getWorkspace(hostId = route.hostId) {
  if (!workspaceStates.has(hostId)) {
    const host = hosts.find(item => item.id === hostId);
    const groups = demoGroups.map(group => ({ ...group, path: joinPath(host.root, group.name), sessions: group.sessions.slice() }));
    const sessions = Object.fromEntries(Object.entries(demoSessions).map(([id, session]) => [id, { kind: 'chat', ...session }]));
    const phase = params.get('scenario') === 'offline' ? 'error' : 'ready';
    workspaceStates.set(hostId, { groups, sessions, query: '', filter: 'all', phase, refreshing: false, logs: false });
  }
  return workspaceStates.get(hostId);
}

function getConversation(target = route) {
  const key = `${target.hostId}/${target.sessionId}`;
  if (!conversations.has(key)) {
    const session = getWorkspace(target.hostId).sessions[target.sessionId];
    const agentKey = sessionAgentKey(session.agent);
    const defaultModel = (demoModelsByAgent[agentKey] || demoModelsByAgent.dsh)[0];
    const askDemo = params.get('asyncAsk');
    const asyncAsk = target.sessionId === 'async-question' && askDemo !== 'empty'
      ? {
        questions: askDemo === 'multiple' ? demoAsyncQuestions : demoAsyncQuestions.slice(0, 1),
        phase: 'ready',
        failNext: params.get('asyncDelivery') === 'error'
      } : undefined;
    conversations.set(key, {
      phase: session.status === 'error' ? 'error' : 'ready', working: session.status === 'working',
      older: target.sessionId === 'codex', olderLoaded: false, raw: false, draft: '', pending: [], messages: [],
      terminal: [], approval: '', answers: { pages: [], pace: '', other: '' }, questionDone: false,
      singleAnswer: '', statusHint: '', sending: false, turn: 0, asyncAsk,
      modelId: defaultModel.id, modelLabel: defaultModel.label, modelEffort: defaultModel.defaultEffort || '', modelLoading: false
    });
  }
  return conversations.get(key);
}

function render({ restore = false, bottom = false, keep = false } = {}) {
  const previous = app.querySelector('[data-scroll]');
  const previousTop = previous?.scrollTop ?? 0;
  chatHistoryObserver.disconnect();
  app.innerHTML = views[route.page]();
  app.dataset.page = route.page;
  if (route.page === 'chat') {
    updateComposer();
    const askForm = app.querySelector('#async-question-form');
    if (askForm) updateAsyncQuestionForm(askForm, getConversation().asyncAsk);
  }
  const current = app.querySelector('[data-scroll]');
  const position = restore ? viewPositions.get(routePath()) : undefined;
  if (current) {
    if (bottom) current.scrollTop = current.scrollHeight;
    else if (position !== undefined) current.scrollTop = position;
    else if (keep) current.scrollTop = previousTop;
    else if (route.page === 'chat') current.scrollTop = current.scrollHeight;
    else if (route.page === 'preview') scrollToLine();
    if (route.page === 'usage') current.classList.toggle('is-at-top', current.scrollTop <= 0);
    if (current.parentElement.matches('.chat-history')) {
      updateChatBottomButton(current);
      chatHistoryObserver.observe(current);
      chatHistoryObserver.observe(current.querySelector('.messages'));
    }
  }
  if (restore) {
    app.querySelectorAll('[data-chat-table]').forEach(table => {
      table.scrollLeft = chatTablePositions.get(`${routePath()}/${table.dataset.chatTable}`) ?? 0;
    });
  }
}

function renderHosts() {
  const cards = hosts.map(host => {
    const revealed = swipeOpen === host.id;
    return `<div class="swipe-row${revealed ? ' is-open' : ''}">
      <button type="button" class="host-card card row" data-action="host" ${valueAttribute(host.id)}>
        <span class="grow"><span class="row"><i class="dot"></i><strong class="ellipsis">${escapeHtml(host.name)}</strong></span>
          <span class="endpoint muted ellipsis">${escapeHtml(host.endpoint)}</span>
          <span class="row tags"><span class="chip blue">Ed25519</span>${host.relay ? '<span class="chip green">Cloud Relay 已就绪</span>' : ''}</span>
        </span><small class="muted">${host.last}</small>
      </button>${revealed ? `<button type="button" class="delete-host" data-action="delete-host" ${valueAttribute(host.id)}>删除</button>` : ''}</div>`;
  }).join('');
  return `<header class="topbar home-bar"><div class="grow"><h1>Orca</h1><p>HarmonyOS 客户端</p></div>
    ${button('设置', 'settings')}${button('+ 配对', 'pair', 'primary')}</header>
    ${cards ? `<section class="plain-body scroll host-list" data-scroll aria-label="已配对主机">${cards}</section>` : `<div class="scroll stack">
      <section class="host-empty card"><h2>未配对桌面主机</h2><p class="muted">在桌面端 Orca 中打开「Settings → Mobile」，扫码或粘贴配对码即可通过端到端加密（E2EE v2）连接工作区。</p>
      ${button('扫码或粘贴配对码', 'pair', 'primary xl fill')}</section></div>`}`;
}

function renderSettings() {
  const theme = document.documentElement.dataset.theme;
  return `${settingsHeader('设置')}
    <div class="plain-body scroll stack settings-content" data-scroll>
      <section class="card settings-card"><h2>外观主题</h2><div class="choice-row">
        ${['dark', 'light'].map(value => button(value === 'dark' ? '深色模式' : '浅色模式', 'theme', `md${value === theme ? ' primary' : ''}`, `${valueAttribute(value)} aria-pressed="${value === theme}"`)).join('')}
      </div></section>
      ${window.initOrcaPrototypeV2 ? renderSmartGripSettings() : ''}
      <button class="card settings-usage-entry" type="button" data-action="open-usage">
        <span class="grow"><strong>账号与用量</strong><small>Agent 账号切换、额度与余额</small></span>
        ${glyph('chevron', 'usage-entry-chevron')}
      </button>
      ${renderNotificationSettings()}
      <section class="card settings-card"><h2>本地缓存管理</h2>
        ${button('清除本地缓存', 'clear-cache', 'danger md fill')}${cacheStatus ? `<span class="info" role="status">${cacheStatus}</span>` : ''}
      </section>
      <section class="card settings-card settings-protocol"><h2>协议与版本</h2><p>加密协议：Orca E2EE v2 (X25519 + HKDF-SHA256 + XSalsa20-Poly1305)</p>
        <p>设备认证：Ed25519 Device Key / Pairing Ticket</p><p>界面引擎：HarmonyOS NEXT 原生 ArkUI 对话界面</p>
      </section>
    </div>`;
}

function usageDate(timestamp) {
  return new Intl.DateTimeFormat('zh-CN', {
    month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
  }).format(timestamp);
}

function usageUpdatedAt(timestamp) {
  const date = new Date(timestamp);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  return `${date.getFullYear()}-${month}-${day} ${hour}:${minute}`;
}

function formatUsagePercent(value) {
  const clamped = Math.min(100, Math.max(0, value));
  const rounded = Math.round(clamped * 10) / 10;
  return Number.isInteger(rounded) ? String(rounded) : rounded.toFixed(1);
}

function renderUsageWindow(window) {
  const used = Math.min(100, Math.max(0, window.used));
  const isRemaining = usageDisplayMode === 'remaining';
  const displayValue = isRemaining ? Math.max(0, 100 - used) : used;
  const labelPrefix = isRemaining ? '剩余' : '已用';
  const percentText = formatUsagePercent(displayValue);
  const levelClass = used >= 80 ? 'is-near-limit' : used >= 50 ? 'is-medium' : 'is-healthy';
  return `<div class="usage-window">
    <div class="row spread"><span>${escapeHtml(window.label)}</span><strong class="${used >= 80 ? 'is-near-limit' : ''}">${labelPrefix} ${percentText}%</strong></div>
    <span class="usage-track" aria-hidden="true"><i class="${levelClass}" style="width:${displayValue}%"></i></span>
    ${window.resetsAt ? `<small>重置于 ${usageDate(window.resetsAt)}</small>` : ''}
  </div>`;
}

function renderUsageAccount(account, key, current, canSwitch) {
  const switching = usageSwitchPending === key;
  const failed = usageSwitchFailed === key;
  const switchText = switching ? '切换中' : failed ? '重试' : '切换';
  return `<div class="usage-account" data-usage-account="${key}">
    <div class="row usage-account-header"><strong class="grow">${escapeHtml(account.label)}</strong>
      ${account.plan ? `<span class="usage-plan">${escapeHtml(account.plan)}</span>` : ''}
      ${current ? '<span class="usage-current">当前</span>' : ''}
      ${canSwitch && !current ? button(switchText, 'switch-usage-account', 'sm usage-switch-btn',
        `${valueAttribute(key)} aria-label="${escapeHtml(switchText + ' ' + account.label)}"
          ${usagePhase === 'offline' || usageSwitchPending || usageRefreshTimer ? 'disabled' : ''}`) : ''}
    </div>
    ${failed ? '<p class="usage-switch-error" role="alert">账号切换失败，请重试。</p>' : ''}
    ${account.message ? `<p class="usage-account-note">${escapeHtml(account.message)}</p>` : ''}
    ${(account.groups || []).map(group => `<div class="usage-window-group">
      ${group.label ? `<h3>${escapeHtml(group.label)}</h3>` : ''}
      ${group.windows.map(renderUsageWindow).join('')}
    </div>`).join('')}
    ${(account.balances || []).map(balance => `<div class="row spread usage-balance"><span>可用余额</span><strong>${
      escapeHtml(new Intl.NumberFormat('zh-CN', { style: 'currency', currency: balance.currency }).format(balance.amount))
    }</strong></div>`).join('')}
  </div>`;
}

function renderUsageProvider(provider, providerIndex) {
  const currentIndex = usageActiveAccounts.get(providerIndex) ?? provider.accounts.findIndex(account => account.current);
  const canSwitch = Boolean(provider.switchScope && provider.accounts.length > 1);
  return `<section class="card usage-provider">
    <header class="row usage-provider-header">
      ${provider.icon ? `<img src="${agents[provider.icon].icon}" alt="" class="${provider.icon === 'codex' ? 'codex-logo' : ''}">` : ''}
      <h2 class="grow">${escapeHtml(provider.name)}</h2>
      ${canSwitch ? `<small class="usage-switch-scope">${escapeHtml(provider.switchScope)}</small>` : ''}
    </header>
    ${provider.accounts.map((account, index) =>
      renderUsageAccount(account, `${providerIndex}:${index}`, currentIndex === index, canSwitch)).join('')}
  </section>`;
}

function switchUsageAccount(key) {
  if (usagePhase !== 'ready' || usageSwitchPending || usageRefreshTimer) return;
  const [providerIndex, accountIndex] = key.split(':').map(Number);
  const provider = demoUsageSnapshot.providers[providerIndex];
  if (!provider?.switchScope || !provider.accounts[accountIndex]) return;
  const currentIndex = usageActiveAccounts.get(providerIndex) ?? provider.accounts.findIndex(account => account.current);
  if (currentIndex === accountIndex) return;
  usageSwitchPending = key;
  usageSwitchFailed = '';
  render({ keep: true });
  setTimeout(() => {
    usageSwitchPending = '';
    const fail = usageScenario === 'switch-error' && !usageSwitchFailureSimulated;
    if (fail) {
      usageSwitchFailureSimulated = true;
      usageSwitchFailed = key;
    } else {
      usageActiveAccounts.set(providerIndex, accountIndex);
    }
    if (route.page !== 'usage') return;
    render({ keep: true });
    if (!fail) toast('账号已切换');
  }, 600);
}

function renderAgentUsage() {
  const busy = usagePhase === 'loading' || Boolean(usageRefreshTimer);
  const showingRefresh = busy && usagePhase !== 'loading';
  const showModeToggle = (usagePhase === 'ready' || usagePhase === 'offline') && demoUsageSnapshot.providers.length > 0;
  const source = `<div class="usage-source">
    <strong class="ellipsis">${escapeHtml(demoUsageSnapshot.hostName)}</strong>
    ${showModeToggle ? `<div class="usage-mode-switch" role="group" aria-label="额度显示方式">
      <button type="button" data-action="set-usage-mode" data-value="remaining" aria-pressed="${usageDisplayMode === 'remaining'}">剩余</button>
      <button type="button" data-action="set-usage-mode" data-value="used" aria-pressed="${usageDisplayMode === 'used'}">已用</button>
    </div>` : ''}
  </div>`;
  let content;
  if (usagePhase === 'loading') {
    content = `<div class="usage-state" role="status">${spinner(true)}<span>正在读取账号用量…</span></div>`;
  } else if (usagePhase === 'error') {
    content = `<div class="card usage-state" role="status"><strong>无法读取账号用量</strong><span>请检查主机连接后重试。</span>${button('重试', 'refresh-usage', 'primary md')}</div>`;
  } else if (usagePhase === 'empty') {
    content = '<div class="card usage-state" role="status"><strong>暂无已配置的 Agent 账号</strong><span>在主机的 Orca 设置中添加账号后，可在此查看用量。</span></div>';
  } else {
    content = `${usagePhase === 'offline' ? '<p class="usage-offline" role="status">主机离线，显示上次读取的数据。</p>' : ''}
      ${demoUsageSnapshot.providers.map(renderUsageProvider).join('')}
      <footer class="usage-updated">更新于 <time datetime="${new Date(demoUsageSnapshot.capturedAt).toISOString()}">${usageUpdatedAt(demoUsageSnapshot.capturedAt)}</time></footer>`;
  }
  return `${settingsHeader('账号与用量')}<div class="plain-body scroll usage-content" data-scroll role="region" tabindex="0"
    aria-label="账号与用量，下拉或按 Enter 刷新" aria-keyshortcuts="Enter" aria-busy="${busy}">
    <div class="usage-refresh-status${showingRefresh ? ' is-refreshing' : ''}" role="status">
      ${showingRefresh ? `${spinner(true)}<span>正在刷新用量…</span>` : `${glyph('chevron')}<span class="usage-refresh-label"></span>`}
    </div>
    ${source}${content}
  </div>`;
}

function refreshAgentUsage() {
  if (usageRefreshTimer || usageSwitchPending) return;
  if (usagePhase === 'error') usagePhase = 'loading';
  usageRefreshTimer = setTimeout(() => {
    usageRefreshTimer = undefined;
    if (usagePhase === 'loading') usagePhase = 'ready';
    if (route.page === 'usage') render({ keep: true });
  }, usageScenario === 'loading' ? 1600 : 520);
  if (route.page === 'usage') render({ keep: true });
}

function beginUsagePull(target, input, id, x, y) {
  const scroller = target.closest('.usage-content');
  if (!scroller || scroller.scrollTop > 0 || usageRefreshTimer || usageSwitchPending || usagePhase === 'loading' ||
    target.closest('button, a, summary')) return;
  usagePull = { scroller, input, id, x, y, distance: 0 };
}

function moveUsagePull(input, id, x, y, event) {
  if (usagePull?.input !== input || usagePull.id !== id) return;
  const { scroller } = usagePull;
  const distance = y - usagePull.y;
  if (!scroller.isConnected || scroller.scrollTop > 0 ||
    (!usagePull.distance && (distance < -5 || Math.abs(x - usagePull.x) > Math.max(8, distance)))) {
    finishUsagePull(false);
    return;
  }
  if (distance < 5 && !usagePull.distance) return;
  if (event.cancelable) event.preventDefault();
  const indicator = scroller.querySelector('.usage-refresh-status');
  const label = indicator.querySelector('.usage-refresh-label');
  usagePull.distance = Math.max(0, distance);
  const ready = distance >= usagePullThreshold;
  indicator.style.height = `${Math.min(65, usagePull.distance * .62)}px`;
  indicator.classList.toggle('is-ready', ready);
  scroller.classList.add('is-pulling');
  const message = ready ? '松开刷新' : '下拉刷新';
  if (label.textContent !== message) label.textContent = message;
}

function finishUsagePull(released) {
  if (!usagePull) return;
  const { scroller, distance } = usagePull;
  usagePull = undefined;
  const indicator = scroller.querySelector('.usage-refresh-status');
  indicator.style.removeProperty('height');
  indicator.classList.remove('is-ready');
  indicator.querySelector('.usage-refresh-label').textContent = '';
  scroller.classList.remove('is-pulling');
  if (released && scroller.isConnected && distance >= usagePullThreshold) refreshAgentUsage();
}

app.addEventListener('touchstart', event => {
  if (event.touches.length !== 1) {
    finishUsagePull(false);
    return;
  }
  const touch = event.touches[0];
  beginUsagePull(event.target, 'touch', touch.identifier, touch.clientX, touch.clientY);
}, { passive: true });
app.addEventListener('touchmove', event => {
  if (usagePull?.input !== 'touch') return;
  const touch = Array.from(event.changedTouches).find(item => item.identifier === usagePull.id);
  if (touch) moveUsagePull('touch', touch.identifier, touch.clientX, touch.clientY, event);
}, { passive: false });
app.addEventListener('touchend', event => {
  if (usagePull?.input === 'touch' && Array.from(event.changedTouches).some(item => item.identifier === usagePull.id)) {
    finishUsagePull(true);
  }
});
app.addEventListener('touchcancel', () => {
  if (usagePull?.input === 'touch') finishUsagePull(false);
});
app.addEventListener('pointerdown', event => {
  if (event.pointerType === 'mouse' && event.button === 0) {
    beginUsagePull(event.target, 'mouse', event.pointerId, event.clientX, event.clientY);
  }
});
app.addEventListener('scroll', event => {
  if (event.target.matches('.usage-content')) {
    event.target.classList.toggle('is-at-top', event.target.scrollTop <= 0);
  }
  if (event.target.matches('.chat-history > .stream')) updateChatBottomButton(event.target);
}, true);
document.addEventListener('pointermove', event => {
  if (event.pointerType === 'mouse') moveUsagePull('mouse', event.pointerId, event.clientX, event.clientY, event);
});
document.addEventListener('pointerup', event => {
  if (usagePull?.input === 'mouse' && usagePull.id === event.pointerId) finishUsagePull(true);
});
document.addEventListener('pointercancel', event => {
  if (usagePull?.input === 'mouse' && usagePull.id === event.pointerId) finishUsagePull(false);
});
app.addEventListener('keydown', event => {
  if (event.key === 'Enter' && event.target.matches('.usage-content')) {
    event.preventDefault();
    refreshAgentUsage();
  }
});

function loadSmartGripEnabled() {
  try { return localStorage.getItem(smartGripStorageKey) !== 'off'; } catch { return true; }
}

function renderSmartGripSettings() {
  return `<div class="card settings-card">
    ${renderSettingsSwitch('smart-grip', '智感握姿', smartGripSupported && smartGripEnabled, !smartGripSupported)}
  </div>`;
}

function toggleSmartGrip() {
  smartGripEnabled = !smartGripEnabled;
  try { localStorage.setItem(smartGripStorageKey, smartGripEnabled ? 'on' : 'off'); } catch { /* Keep this tab's setting. */ }
  renderNotificationFeedback('smart-grip');
  toast(smartGripEnabled ? '已开启智感握姿' : '已关闭智感握姿，按钮固定在左侧');
  document.dispatchEvent(new CustomEvent('orca-smart-grip-change'));
}

function loadNotificationSettings() {
  const defaults = { enabled: true, keepAlive: true, granted: false };
  if (notificationPreview === 'granted') return { ...defaults, granted: true };
  if (notificationPreview === 'ungranted') return defaults;
  try {
    const saved = JSON.parse(localStorage.getItem(notificationStorageKey));
    return { enabled: saved?.enabled !== false, keepAlive: saved?.keepAlive !== false, granted: saved?.granted === true };
  } catch { return defaults; }
}

function saveNotificationSettings() {
  if (notificationPreview === 'granted' || notificationPreview === 'ungranted') return;
  try { localStorage.setItem(notificationStorageKey, JSON.stringify(notificationSettings)); } catch { /* Keep this tab's settings. */ }
}

function renderSettingsSwitch(name, title, checked, disabled = false) {
  return `<div class="row settings-switch-row"><span class="grow" id="${name}-title">${title}</span>
    <button type="button" class="notification-switch" role="switch" data-action="${name}" aria-checked="${checked}"
      aria-labelledby="${name}-title" ${disabled ? 'disabled' : ''}></button></div>`;
}

function renderNotificationSettings() {
  const { enabled, keepAlive, granted } = notificationSettings;
  return `<section class="card settings-card notification-settings" aria-labelledby="notification-settings-title">
    <header class="row notification-heading"><h2 class="grow" id="notification-settings-title">任务通知与后台提醒</h2>
      ${granted ? '<span class="notification-permission">系统通知已开启</span>' : '<button type="button" class="notification-permission" data-action="authorize-notifications" aria-label="未授权，申请系统通知权限">未授权</button>'}</header>
    ${renderSettingsSwitch('task-notifications', '任务完成 / 需确认本地推送', enabled)}
    <hr class="notification-divider">
    ${renderSettingsSwitch('background-keep-alive', '按需后台保活监听', keepAlive, !enabled)}
    <div class="row notification-buttons">
      ${granted ? '' : button('授权通知权限', 'authorize-notifications', 'blue')}
      ${button('发送测试通知', 'test-notification', 'blue-soft')}
    </div>${notificationHint ? `<p class="info" role="status">${notificationHint}</p>` : ''}
  </section>`;
}

function renderNotificationFeedback(focusAction) {
  render({ keep: true });
  app.querySelector(`[data-action="${focusAction}"]`)?.focus({ preventScroll: true });
}

function requestNotificationPermission(intent) {
  if (notificationSettings.granted) {
    finishNotificationPermission(intent, true);
    return;
  }
  pendingNotificationPermission = intent;
  openSheet('notification-permission', `<section class="permission-modal">
    <h2 id="overlay-title">允许 ${appName} 发送通知？</h2><div class="choice-row">
    ${button('不允许', 'resolve-notification-permission', 'md', valueAttribute('deny'))}
    ${button('允许', 'resolve-notification-permission', 'blue md', valueAttribute('allow'))}</div></section>`);
}

function resolveNotificationPermission(granted) {
  const intent = pendingNotificationPermission;
  closeSheet();
  finishNotificationPermission(intent, granted);
}

function finishNotificationPermission(intent, granted) {
  notificationSettings.granted = granted;
  saveNotificationSettings();
  if (intent === 'enable') {
    notificationHint = granted ? '已开启任务完成与确认提醒' : `系统通知权限未开启，请在手机「设置 → 通知 → ${appName}」中允许横幅与提醒`;
    renderNotificationFeedback('task-notifications');
  } else if (intent === 'test') {
    notificationHint = granted ? '测试通知已发送，请查看顶部横幅或通知栏' : `发送失败：请先在系统设置中允许 ${appName} 发送通知`;
    renderNotificationFeedback('test-notification');
    if (granted) showTestNotificationBanner();
    toast(granted ? '测试通知已发送' : '通知权限未开启');
  } else {
    notificationHint = granted ? '系统通知权限已开启' : `请前往手机「设置 → 通知 → ${appName}」手动开启允许通知与横幅`;
    renderNotificationFeedback(granted ? 'test-notification' : 'authorize-notifications');
    toast(granted ? '通知权限已授权' : '未获得系统通知权限');
  }
}

function toggleTaskNotifications() {
  notificationSettings.enabled = !notificationSettings.enabled;
  saveNotificationSettings();
  if (notificationSettings.enabled) {
    renderNotificationFeedback('task-notifications');
    requestNotificationPermission('enable');
  } else {
    notificationHint = '已关闭本地通知提醒';
    renderNotificationFeedback('task-notifications');
  }
}

function toggleBackgroundKeepAlive() {
  notificationSettings.keepAlive = !notificationSettings.keepAlive;
  saveNotificationSettings();
  renderNotificationFeedback('background-keep-alive');
  toast(notificationSettings.keepAlive ? '已开启按需后台保活' : '已关闭后台保活');
}

function dismissNotificationBanner() {
  clearTimeout(notificationBannerTimer);
  notificationBanner.replaceChildren();
}

function showTestNotificationBanner() {
  clearTimeout(notificationBannerTimer);
  notificationBanner.innerHTML = `<button type="button" data-action="dismiss-notification-banner" aria-label="关闭 ${appName} 测试通知">
    <small>${appName} · 已完成</small><strong>${appName} 本地通知已开启</strong>
    <span>当 Agent 完成任务或需要你手动确认时，你将第一时间收到此类横幅提醒。</span></button>`;
  notificationBannerTimer = setTimeout(dismissNotificationBanner, 4500);
}

function newPair() {
  return { code: '', endpoint: '', busy: false, status: '', error: '', logs: [] };
}

function renderPair() {
  return `${panelHeader('配对桌面主机')}
    <div class="scroll plain-body" data-scroll>
      <form id="pair-form" class="pair-form stack">
        <div class="choice-row">${button('扫码配对 (真机)', 'scan', 'primary lg')}${button('粘贴剪贴板', 'paste', 'lg')}</div>
        <label class="field">配对码 / orca://pair 链接<textarea id="pair-code" class="input" placeholder="粘贴桌面 Orca → Settings → Mobile 中的配对码或 orca://pair?code=...">${escapeHtml(pair.code)}</textarea></label>
        <label class="field endpoint-label">自定义 Endpoint（可选，模拟器联调本机可填 ws://&lt;宿主机IP&gt;:6768）
          <input id="pair-endpoint" class="input" value="${escapeHtml(pair.endpoint)}" placeholder="留空则使用配对码内默认地址"></label>
        ${button(pair.busy ? '正在连接与握手...' : '连接并配对', '', 'green xl fill', `id="pair-submit"${pair.busy || !pair.code.trim() ? ' disabled' : ''}`)}
        ${pair.status ? `<p class="info" role="status">${pair.status}</p>` : ''}
        ${pair.error ? `<p class="error" role="alert">${pair.error}</p>` : ''}
        ${pair.logs.length ? `<div class="logs"><small class="muted">握手日志</small><pre>${pair.logs.join('\n')}</pre></div>` : ''}
      </form>
    </div>`;
}

function submitPair() {
  if (!pair.code.trim() || pair.busy) return;
  const attempt = pair;
  attempt.busy = true;
  attempt.status = '正在解析配对码...';
  attempt.error = '';
  attempt.logs = ['[09:41:02] 正在解析配对信息'];
  const validCode = /^(?:orca:\/\/pair\?code=)?ORCA-DEMO$/i.test(attempt.code.trim());
  let validEndpoint = true;
  if (attempt.endpoint.trim()) {
    try { validEndpoint = ['ws:', 'wss:'].includes(new URL(attempt.endpoint.trim()).protocol); } catch { validEndpoint = false; }
  }
  render({ keep: true });
  setTimeout(() => {
    if (route.page !== 'pair' || pair !== attempt) return;
    if (!validCode || !validEndpoint) {
      attempt.busy = false;
      attempt.status = '';
      attempt.error = validCode ? '配对失败：Endpoint 应使用 ws:// 或 wss://' : '配对失败：无法解析配对码';
      attempt.logs.push('[09:41:03] 配对终止');
      render({ keep: true });
      return;
    }
    attempt.status = '正在建立加密连接...';
    attempt.logs.push('[09:41:03] WebSocket 已连接', '[09:41:03] E2EE v2 握手完成');
    render({ keep: true });
    setTimeout(() => {
      if (route.page !== 'pair' || pair !== attempt) return;
      if (attempt.scanned && params.get('pairing') === 'error') {
        attempt.busy = false;
        attempt.error = '配对未完成，请重新扫码。';
        render({ keep: true });
        return;
      }
      const pairedHost = demoHosts[0];
      if (!hosts.some(host => host.id === pairedHost.id)) hosts.unshift(pairedHost);
      if (attempt.scanned && actions['v2-open-paired-draft']) {
        actions['v2-open-paired-draft'](pairedHost.id);
      } else {
        navigate({ page: 'workspace', hostId: pairedHost.id }, true);
      }
    }, 450);
  }, 500);
}

function renderWorkspace() {
  const host = activeHost();
  const workspace = getWorkspace();
  const ready = workspace.phase === 'ready';
  const connection = ready ? `已连接 · ${host.relay ? 'Cloud Relay' : '局域网'}` : workspace.phase === 'loading' ? '连接中...' : '已断开';
  const header = `<header class="topbar">${backButton()}<div class="grow"><h1 class="ellipsis">${host.name}</h1>
    <p class="row"><i class="dot tiny ${ready ? '' : 'state-attention'}"></i>${connection}</p></div>
    ${ready ? button('+ 项目', 'add-project', 'green-soft round') : ''}
    <button class="btn icon round" type="button" data-action="refresh-workspace" aria-label="刷新" ${workspace.refreshing ? 'disabled' : ''}>${workspace.refreshing ? spinner(true) : '↻'}</button></header>`;
  if (workspace.phase === 'error') return `${header}<div class="center-state"><h2>连接桌面主机失败</h2><p class="error">桌面主机连接已断开，请检查网络。</p>${button('重新连接', 'refresh-workspace', 'primary lg')}</div>`;
  if (!ready) return `${header}<div class="center-state">${spinner()}<p class="muted">正在建立加密连接...</p>
    ${button(workspace.logs ? '隐藏日志' : '查看连接日志', 'connection-logs', 'sm')}
    ${workspace.logs ? '<div class="logs"><pre>[09:41:02] 正在连接桌面主机\n[09:41:03] 正在同步工作区</pre></div>' : ''}</div>`;
  return `${header}<div class="host-tools">
    <input id="workspace-search" class="input search" value="${escapeHtml(workspace.query)}" placeholder="搜索工作区、分支或会话..." aria-label="搜索工作区、分支或会话">
    <div id="workspace-filters" class="row filters" aria-label="会话筛选">${renderFilters(workspace)}</div>
    </div><section id="workspaces" class="scroll workspaces" data-scroll aria-label="工作区和会话">${renderGroups(workspace)}</section>`;
}

function renderFilters(workspace) {
  const sessions = workspace.groups.flatMap(group => group.sessions.map(id => workspace.sessions[id]));
  const unread = sessions.filter(session => session.unread).length;
  const pills = Object.entries(filters).map(([key, label]) => {
    const text = key === 'all' ? `${label} (${sessions.length})` : label;
    return `<button type="button" class="filter" aria-pressed="${workspace.filter === key}" data-action="filter" ${valueAttribute(key)}>${text}</button>`;
  }).join('');
  return pills + (unread ? `<button type="button" class="filter mark-all-read" data-action="mark-all-read">全部已读 (${unread})</button>` : '');
}

function renderGroups(workspace) {
  const query = workspace.query.trim().toLowerCase();
  const result = workspace.groups.map(group => {
    const groupMatches = [group.name, group.branch].some(value => value.toLowerCase().includes(query));
    const sessions = group.sessions.filter(id => {
      const session = workspace.sessions[id];
      const mode = workspace.filter;
      if (mode === 'active' && !['working', 'attention'].includes(session.status)) return false;
      if (['chat', 'terminal'].includes(mode) && session.kind !== mode) return false;
      const agentTitle = agents[sessionAgentKey(session.agent)]?.title ?? '';
      return groupMatches || [session.title, session.preview, session.agent, agentTitle].some(value => value.toLowerCase().includes(query));
    });
    if (!sessions.length && !(workspace.filter === 'all' && groupMatches)) return '';
    return `<article class="card worktree"><header class="row group-bar">
      <button type="button" class="row grow group-toggle" data-action="toggle-group" ${valueAttribute(group.id)} aria-expanded="${!group.collapsed}">
        <span class="muted">${group.collapsed ? '▸' : '▾'}</span><span class="grow"><span class="row"><strong class="ellipsis">${escapeHtml(group.name)}</strong>
          ${group.branch ? `<span class="chip blue">${escapeHtml(group.branch)}</span>` : ''}</span><span class="muted ellipsis path">${escapeHtml(group.path)}</span></span></button>
      ${button('+ 新建', 'new-session', 'sm green-soft', `${valueAttribute(group.id)} aria-label="在 ${escapeHtml(group.name)} 新建会话"`)}</header>
      ${group.collapsed ? '' : sessions.length ? `<div class="sessions">${sessions.map(id => renderSession(id, workspace.sessions[id])).join('')}</div>`
        : '<p class="muted group-empty">当前工作区还没有打开的会话，点右上角「+ 新建」开始对话</p>'}
      </article>`;
  }).join('');
  return result || `<div class="center-state"><h2 class="secondary-text">暂无匹配的会话</h2><p class="muted">点击右上角「+ 项目」添加工作区，或点刷新图标同步最新会话列表。</p>
    ${button('+ 新增项目', 'add-project', 'blue md')}</div>`;
}

function renderSession(id, session) {
  const terminal = session.kind === 'terminal';
  const stateClass = `state-${session.status}`;
  return `<button type="button" class="session${session.unread ? ' is-unread' : ''}" data-action="open-session" ${valueAttribute(id)} aria-keyshortcuts="Shift+F10">
    <span class="row"><i class="dot ${stateClass}"></i><strong class="grow ellipsis">${escapeHtml(session.title)}</strong>
      ${session.unread ? '<span class="session-unread">未读</span>' : ''}<time class="muted">${session.updated}</time></span>
    ${session.preview ? `<span class="preview muted">${escapeHtml(session.preview)}</span>` : ''}
    <span class="row tags"><span class="chip ${terminal ? 'purple' : 'blue'}">${terminal ? '终端对话' : '原生对话'}</span>
    ${renderSessionAgent(session.agent)}<span class="state ${stateClass}">${statuses[session.status]}</span></span>
  </button>`;
}

function sessionAgentKey(name) {
  const type = name.trim().toLowerCase();
  if (type === 'dsh' || type === 'deepseek' || type === 'deepseek harness' || type === 'deepseek-harness') return 'dsh';
  if (type === 'qwen' || type === 'qwen code' || type === 'qwen-code') return 'qwen';
  if (type === 'kimi') return 'kimi';
  if (type === 'ant' || type === 'agy' || type === 'antigravity' || type === 'codex') return 'dsh';
  return type;
}

function renderSessionAgent(name) {
  const key = sessionAgentKey(name);
  if (!Object.hasOwn(agents, key)) return '';
  const { title, icon } = agents[key];
  const label = escapeHtml(title);
  return `<span class="chip session-agent" role="img" aria-label="${label}" title="${label}">
    <img class="${key === 'codex' ? 'codex-logo' : ''}" src="${icon}" alt=""></span>`;
}

function refreshSessionList(workspace, focusId) {
  const filterBar = app.querySelector('#workspace-filters');
  const filterScroll = filterBar.scrollLeft;
  filterBar.innerHTML = renderFilters(workspace);
  filterBar.scrollLeft = filterScroll;
  app.querySelector('#workspaces').innerHTML = renderGroups(workspace);
  const focus = focusId && app.querySelector(`.session[data-value="${focusId}"]`);
  (focus || filterBar.querySelector('[aria-pressed="true"]'))?.focus({ preventScroll: true });
}

function refreshWorkspace() {
  const hostId = route.hostId;
  const workspace = getWorkspace();
  if (workspace.refreshing) return;
  if (workspace.phase === 'error') workspace.phase = 'loading';
  workspace.refreshing = true;
  render({ keep: true });
  setTimeout(() => {
    workspace.refreshing = false;
    workspace.phase = 'ready';
    if (route.page === 'workspace' && route.hostId === hostId) render({ keep: true });
  }, 750);
}

function updateChatBottomButton(stream) {
  const button = stream.parentElement.querySelector('.chat-jump-bottom');
  const atBottom = stream.scrollHeight - stream.clientHeight - stream.scrollTop <= 2;
  if (atBottom && document.activeElement === button) stream.focus({ preventScroll: true });
  button.hidden = atBottom;
}

function jumpToChatBottom() {
  const stream = app.querySelector('.chat-history > .stream');
  if (!stream) return;
  stream.scrollTo({
    top: stream.scrollHeight,
    behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth'
  });
}

function renderChat(renderHeader) {
  const workspace = getWorkspace();
  const session = workspace.sessions[route.sessionId];
  const group = workspace.groups.find(item => item.sessions.includes(route.sessionId));
  const chat = getConversation();
  const terminal = session.kind === 'terminal';
  const terminalControl = terminal ? button(chat.raw ? '对话' : '终端', 'terminal-mode', 'sm purple') : '';
  const status = chat.phase === 'error' ? '连接断开 · 重连中' : chat.working ? 'Agent 思考中...' : `${group?.name || '工作区'} · ${group?.branch || session.agent}`;
  const header = renderHeader ? renderHeader({ session, group, chat, terminalControl, workspacePhase: workspace.phase }) : `<header class="topbar compact-bar">${backButton()}<div class="grow"><h1 class="ellipsis">${escapeHtml(session.title)}</h1>
    <p class="row"><i class="dot tiny ${chat.phase === 'error' ? 'state-error' : chat.working ? '' : 'state-chat'}"></i><span class="ellipsis">${escapeHtml(status)}</span></p></div>
    ${terminalControl}</header>`;
  let body;
  if (chat.phase === 'loading') body = loading('正在同步会话内容...');
  else if (chat.phase === 'error') body = `<div class="center-state"><h2>无法加载会话</h2><p class="error">连接已断开，无法同步会话内容</p>${button('重试', 'retry-chat', 'primary md')}</div>`;
  else if (terminal && chat.raw) body = `<pre class="scroll terminal-raw" data-scroll>${escapeHtml(['Orca terminal · workspace', '$ build', 'BUILD SUCCESSFUL', ...chat.terminal, '$'].join('\n'))}</pre>`;
  else {
    const showJumpControl = window.horca && !terminal;
    body = `<section class="scroll stream" data-scroll aria-label="消息记录"${showJumpControl ? ' id="chat-history-stream" tabindex="-1"' : ''}>
      <div class="messages">${renderConversation(chat, terminal)}</div></section>`;
    if (showJumpControl) {
      body = `<div class="chat-history">${body}
        <button type="button" class="chat-jump-bottom" data-action="jump-chat-bottom" aria-label="滑到最底部"
          aria-controls="chat-history-stream" hidden><span>${glyph('arrow-down')}</span></button></div>`;
    }
  }
  const quick = terminal && chat.phase === 'ready' ? `<div class="quick-actions" aria-label="终端快捷键">${Object.entries(terminalActions).map(([key, [label]]) =>
    button(label, 'terminal-key', `sm${key === 'interrupt' ? ' danger' : ''}`, valueAttribute(key))).join('')}</div>` : '';
  const ask = window.horca && chat.phase === 'ready' && chat.asyncAsk ? renderAsyncQuestion(chat.asyncAsk) : '';
  return `${header}${body}${quick}${ask}${renderComposer(chat, terminal)}`;
}

function details(key) {
  const groupKey = `${route.hostId}/${route.sessionId}/${key}`;
  return `data-detail="${groupKey}" ${openDetails.has(groupKey) ? 'open' : ''}`;
}

function renderConversation(chat, terminal) {
  let initial = '';
  if (route.sessionId === 'svg-demo') {
    initial = `${userMessage({ text: '设计一个鹈鹕骑车的svg动画', time: '21:44' })}
      ${svgProcessCard()}
      ${assistant(svgDemoMessage(), '21:52')}`;
  } else if (route.sessionId === 'async-question') {
    initial = `${userMessage({ text: '请检查点击通知后打开会话的逻辑。', time: '22:21' })}
      ${assistant('<p>已修复通知漏读会话 ID 的问题。还需要确认找不到目标会话时的处理方式。</p>', '22:24')}`;
  } else if (route.sessionId === 'markdown-table') {
    initial = assistant(markdownTableReview(), '08:15');
  } else if (route.sessionId === 'codex' && videoReviewScenario) {
    initial = `${userMessage({ text: '把《5分钟读懂美元指数》横屏 16:9 成片和第 1 章发给我预览。', time: '22:11' })}
      ${assistant(`<p>已按 <strong>16:9 横屏（<code>1920 × 1080</code>）</strong>重新构图并渲染完成静音完整成片与分章视频。</p>
      <p><strong>横屏 16:9 交付物</strong>（<code>/Users/yegenchang/Movies/Orca/美元指数/五分钟成片_横屏16比9版/</code>）</p>
      <ul>
        <li><strong>主成片</strong>：${linkToFile('videoMain', '美元指数_5分钟科普_横屏16比9_v01.mp4')}（<code>1920×1080</code> / <code>30fps</code> / <code>300s</code> / <code>30 MB</code>）</li>
        <li><strong>第 1 章</strong>：${linkToFile('videoChapter1', '第1章_开场与定义_00-43_横屏_v01.mp4')}（<code>43.0s</code> / <code>4.5 MB</code>）</li>
      </ul>
      <div class="document-list">${videoCard('videoMain')}</div>`, '22:13')}`;
  } else if (route.sessionId === 'codex' && fileDownloadScenario) {
    initial = `${userMessage({ text: '把销售明细、报告和说明文件发给我。', time: '09:40' })}
      ${assistant(`<div class="document-list">${documentPreviewIds.map(documentCard).join('')}</div>
      <p>${linkToFile('html', '查看 HTML 报告')}</p>`, '09:41')}`;
  } else if (route.sessionId === 'codex') {
    initial = `${chat.older ? button(chat.older === 'loading' ? '正在加载...' : '加载更早消息', 'older', 'sm blue-soft history', chat.older === 'loading' ? 'disabled' : '') : ''}
      ${chat.olderLoaded ? assistant('<p>我会先检查项目中的文档和源文件。</p>', '09:36') : ''}
      ${userMessage({ text: '帮我检查当前文件预览的交互。', time: '09:38' })}
      ${processCard(false)}
      ${assistant(fileReviewMessage(), '09:39')}
      ${userMessage({ text: '附件在会话里也可以点开吗？', time: '09:40', attachments: [exampleAttachment(sampleImage)] })}
      <details class="reasoning collapse" ${details('reasoning')}><summary class="row spread">思考过程（点击展开）<span class="toggle"></span></summary><p>核对图片缩略图、文件附件和消息中的链接行为。</p></details>
      ${assistant(`<p>可以。点图片可全屏查看，点下方附件可打开文件预览。</p>${attachmentChip(exampleAttachment(sampleFile))}`, '09:41')}`;
  } else if (route.sessionId === 'review') {
    initial = `${userMessage({ text: '请整理需要审核的页面和交互。', time: '09:36' })}
      ${assistant('<p>先确认审核范围，再继续整理工作区和会话状态。</p>', '09:37')}
      ${approvalCard(chat)}${singleQuestionCard(chat)}${questionCard(chat)}`;
  } else if (route.sessionId === 'running') {
    initial = `${userMessage({ text: '请梳理工作区列表的交互状态。', time: '09:40' })}${processCard(chat.working)}`;
  } else if (terminal) {
    initial = `${userMessage({ text: 'build', time: '09:27' })}
      ${assistant('<p>构建任务执行完成。</p>', '09:27', false)}${outputCard('initial-output', 'BUILD SUCCESSFUL\n等待下一条指令...')}`;
  } else if (route.sessionId === 'failed') {
    initial = assistant('<p>已重新连接桌面主机，会话同步完成。</p>', '09:41', !terminal);
  }
  if (!initial && !chat.messages.length) initial = window.horca?.welcome() ?? `<div class="empty-chat"><h2>开始一段新对话</h2><p class="muted">在下方输入消息，或点击「+」选择手机里的图片与文件直接发送给桌面端 Agent。</p></div>`;
  const messages = chat.messages.map(item => {
    if (item.type === 'user') return userMessage(item);
    if (item.type === 'output') return outputCard(item.id, item.text);
    return assistant(`<p>${escapeHtml(item.text)}</p>`, item.time, !terminal);
  }).join('');
  const pending = chat.working && (route.sessionId !== 'running' || chat.messages.length)
    ? `<p class="card pending-turn row muted">${spinner(true)}<small>Agent 正在生成回复...</small></p>` : '';
  return `${initial}${messages}${pending}`;
}

function linkToFile(id, label) {
  const { hostId, sessionId } = route;
  return `<a href="#preview/${hostId}/${sessionId}/${id}" data-action="open-file" ${valueAttribute(id)}>${escapeHtml(label)}</a>`;
}

function exampleAttachment(attachment) {
  const id = `sample-${attachment.kind}`;
  if (!attachmentsById.has(id)) attachmentsById.set(id, { id, ...attachment });
  return attachmentsById.get(id);
}

function attachmentChip(attachment) {
  return `<button class="attachment-chip" type="button" data-action="open-attachment" ${valueAttribute(attachment.id)}>
    ${glyph('file')}<span class="grow"><span class="ellipsis">${escapeHtml(attachment.name)}</span><small>${attachment.size}</small></span></button>`;
}

function userMessage(message) {
  const images = (message.attachments || []).filter(item => item.kind === 'image');
  const files = (message.attachments || []).filter(item => item.kind !== 'image');
  const time = `<span class="msg-meta">${message.delivery ? `${message.delivery} · ` : ''}${message.time}</span>`;
  return `<article class="user-turn" aria-label="用户消息">${images.length ? `<div class="image-grid${images.length === 1 ? ' single' : ''}">${images.map(item => `<button class="image-link" type="button" aria-label="预览图片 ${escapeHtml(item.name)}" data-action="open-attachment" ${valueAttribute(item.id)}><img src="${escapeHtml(item.url)}" alt="${escapeHtml(item.name)}"></button>`).join('')}</div>` : ''}
    ${files.length || message.text ? `<div class="bubble">${files.map(attachmentChip).join('')}${message.text ? `<p>${escapeHtml(message.text)}</p>` : ''}${time}</div>` : time}</article>`;
}

function assistant(content, time, showAiLabel = true) {
  return `<article class="assistant" aria-label="Agent 消息"><div class="markdown">${content}</div>
    <footer class="row spread msg-meta"><span class="msg-meta-left"><time>${time}</time>${showAiLabel ? '<span class="ai-msg-tag">内容由 AI 生成</span>' : ''}</span><button class="text-btn" type="button" data-action="copy-message">复制</button></footer></article>`;
}

const markdownTableNames = { 'table-holdings': '持仓分析', 'table-records': '核对记录' };

function markdownTableContent(id) {
  const renderCell = text => escapeHtml(text)
    .replace(/&lt;br[ \t]*\/?&gt;/gi, '<br>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');

  if (id === 'table-holdings') {
    return `<table>
        <colgroup><col class="markdown-table-label"><col></colgroup>
        <thead><tr><th scope="col">持仓</th><th scope="col">相关信息和我的判断</th></tr></thead>
        <tbody>
          <tr><td>${renderCell('**示例光电 600001**<br >40.38 元，**−1.39%**')}</td>
            <td>${renderCell('**先核对公告日期。** 对照公司公告和前一次更新，确认两次披露指向的是同一个项目，再记录实际进展。<br />')}${linkToFile('readme', '示例资料与核对说明')}</td></tr>
          <tr><td>${renderCell('**示例通信 600002**<br/>38.70 元，**+0.55%**')}</td>
            <td><strong>跟进披露。</strong> 后续补充项目投入、交付节奏和客户进展。</td></tr>
        </tbody>
      </table>`;
  }
  return `<table class="markdown-table-wide" style="--markdown-table-columns: 4">
        <thead><tr><th scope="col">日期</th><th scope="col">记录编号</th><th scope="col">状态</th><th scope="col">备注</th></tr></thead>
        <tbody>
          <tr><td>12 月 16 日</td><td>MorningReportDocument202612160001</td><td>已核对</td><td>${renderCell('公告日期已核对<br>项目资料待补充')}</td></tr>
          <tr><td>12 月 17 日</td><td>MorningReportDocument202612170002</td><td>待补充</td><td></td></tr>
        </tbody>
      </table>`;
}

function markdownTable(id, preview = false) {
  const name = markdownTableNames[id];
  const content = `<div class="markdown-table-scroll" role="region" aria-label="${name}" tabindex="0"${preview ? '' : ` data-chat-table="${id}"`}>
    ${markdownTableContent(id)}</div>`;
  if (preview || !window.horca) return content;
  return `<div class="markdown-table-card">
    <div class="markdown-table-toolbar"><span>表格</span>
      <button type="button" class="btn icon markdown-table-expand" data-action="open-file" ${valueAttribute(id)}
        aria-label="全屏查看表格：${name}" title="全屏查看表格">${glyph('expand')}</button>
    </div>${content}</div>`;
}

function markdownTableReview() {
  return `<p>以下是早报分析的示例数据。</p>
    ${markdownTable('table-holdings')}
    <h3>核对记录</h3>
    ${markdownTable('table-records')}`;
}

function svgProcessCard() {
  return `<details class="process" ${details('svg-process')}>
    <summary><span>工作了 7m 53s</span><span class="work-chevron" aria-hidden="true">›</span></summary>
    <div>
      <details class="step" ${details('svg-step-think')}><summary class="row"><i class="dot tiny state-idle"></i><span class="step-name">思考</span><span class="grow ellipsis">设计二连杆逆运动学踩踏与多层海滨视差</span><span class="toggle"></span></summary>
        <div class="step-content"><p>先用 Python 脚本生成二连杆 IK 轨迹，再分别导出交互 HTML 画布与零依赖 SMIL SVG。</p></div></details>
      <details class="step" ${details('svg-step-edit')}><summary class="row"><i class="dot tiny state-working"></i><span class="step-name">修改</span><span class="grow ellipsis mono">build_pelican_svg.py</span><span class="toggle"></span></summary>
        <div class="step-content"><pre>写入 build_pelican_svg.py（248 行）</pre></div></details>
      <details class="step" ${details('svg-step-diff')}><summary class="row"><i class="dot tiny state-working"></i><span class="step-name">变更</span><span class="grow ellipsis mono">pelican-bicycle.svg</span><span class="step-diff-badge">Diff</span><span class="toggle"></span></summary>
        <div class="step-content"><pre>+ &lt;svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 220"&gt;
+   &lt;animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="1.1s" repeatCount="indefinite"/&gt;
+ &lt;/svg&gt;</pre></div></details>
      <details class="step" ${details('svg-step-exec')}><summary class="row"><i class="dot tiny state-working"></i><span class="step-name">执行</span><span class="grow ellipsis mono">python build_pelican_svg.py</span><span class="toggle"></span></summary>
        <div class="step-content"><pre>Generated pelican-bicycle.svg &amp; pelican-bicycle-a7f2.html</pre></div></details>
    </div></details>`;
}

function renderInlineVisualDemo() {
  const state = inlineSvgStates.visual;
  if (state === 'loading') {
    return `<section class="inline-visual-card" aria-label="交互画布加载中">
      <div class="inline-svg-state" role="status">${spinner()}<span>正在加载交互画布...</span></div></section>`;
  }
  if (state === 'error') {
    return `<section class="inline-visual-card" aria-label="交互画布加载失败">
      <button type="button" class="inline-svg-error" data-action="retry-inline-svg" data-value="visual">
        <span class="icon-box" aria-hidden="true">!</span>
        <span class="grow"><strong>海滨鹈鹕骑车 SVG 动画</strong><small>交互画布加载失败 · 点击重试</small></span>
      </button></section>`;
  }
  if (state === 'empty') {
    return `<section class="inline-visual-card" aria-label="交互画布为空">
      <button type="button" class="inline-svg-error is-empty" data-action="open-file" data-value="emptySvg">
        <span class="icon-box" aria-hidden="true">◇</span>
        <span class="grow"><strong>画布内容为空</strong><small>无法渲染画布 · 点击查看源码</small></span>
      </button></section>`;
  }
  return `<section class="inline-visual-card" aria-label="交互画布 海滨鹈鹕骑车 SVG 动画">
    <div class="inline-visual-float-bar"><button type="button" class="inline-visual-float-btn" data-action="open-file" data-value="pelicanVisual">全屏</button></div>
    <iframe class="inline-visual-frame" title="海滨鹈鹕骑车 SVG 动画" sandbox="allow-scripts" srcdoc="${escapeHtml(pelicanVisualHtml)}"></iframe></section>`;
}

function renderInlineSvgDemo() {
  const state = inlineSvgStates.svg;
  if (state === 'loading') {
    return `<div class="inline-svg-card" role="status"><div class="inline-svg-state">${spinner()}<span>正在加载 SVG...</span></div></div>`;
  }
  if (state === 'error') {
    return `<div class="inline-svg-card">
      <button type="button" class="inline-svg-error" data-action="retry-inline-svg" data-value="svg">
        <span class="icon-box" aria-hidden="true">!</span>
        <span class="grow"><strong>pelican-bicycle.svg</strong><small>SVG 加载失败 · 点击重试</small></span>
      </button></div>`;
  }
  if (state === 'empty') {
    return `<div class="inline-svg-card">
      <button type="button" class="inline-svg-error is-empty" data-action="open-file" data-value="emptySvg">
        <span class="icon-box" aria-hidden="true">◇</span>
        <span class="grow"><strong>empty-diagram.svg</strong><small>SVG 内容为空或无法渲染 · 点击查看源码</small></span>
      </button></div>`;
  }
  return `<div class="inline-svg-card">
    <button type="button" class="inline-svg-trigger" data-action="open-file" data-value="pelicanSvg" aria-label="全屏查看 SVG：pelican-bicycle.svg">
      <span class="inline-svg-stage">${pelicanSvgSource}</span>
      <span class="inline-svg-foot"><strong class="ellipsis">pelican-bicycle.svg</strong><span>SVG · 点击全屏</span></span>
    </button></div>`;
}

function svgDemoMessage() {
  return `<p>为你设计了一个<strong>海滨鹈鹕骑复古自行车</strong>的 SVG 动画，包含完整的交互预览与可直接独立使用的纯 SVG 动画文件：</p>
    ${renderInlineVisualDemo()}
    <h3>独立 SVG 文件</h3>
    <ul><li>已导出零依赖纯 SVG 动画文件：${linkToFile('pelicanSvg', 'pelican-bicycle.svg')}（内置原生 SMIL 关键帧动画，直接在消息内自动循环播放）。</li></ul>
    ${renderInlineSvgDemo()}
    <h3>动画设计亮点</h3>
    <ul><li>支持上方交互画布实时暂停/继续与晴朗海风/落日余晖切换。</li>
      <li>点击任意 SVG 卡片或画布右上角「全屏」按钮，可进入全屏预览与源码切换。</li></ul>`;
}

function fileReviewMessage() {
  const sampleSnippet = [
    '// 文件预览支持语法高亮与行号定位',
    'const modes = { markdown: "渲染 / 源码", code: "换行 / 横滚" };',
    'export function openPreview(path: string, line?: number): boolean {',
    '  return path.length > 0 && (line ?? 1) > 0;',
    '}'
  ].join('\n');
  return `<p>已核对文件预览交互，可以直接打开以下示例。</p>
    <ul><li>${linkToFile('readme', 'README.md')}，查看 Markdown 渲染与源码。</li>
      <li>${linkToFile('html', 'preview.html')}，在页面预览和源码间切换。</li>
      <li>${linkToFile('code', 'NativeChatPage.ets:18–22')}，定位并高亮对应代码行。</li></ul>
    <blockquote>从文件预览返回后，仍可继续查看当前会话。</blockquote>
    <div class="code-block"><header><span class="code-lang">ArkTS</span><button class="text-btn" type="button" data-action="copy-code">复制代码</button></header><pre>${highlightCodeBlock(sampleSnippet, 'ets')}</pre></div>
    <p>${linkToFile('missing', 'missing.md')} 可查看文件读取失败时的反馈。</p>`;
}

function outputCard(id, content) {
  return `<details class="output collapse" ${details(id)}><summary class="row spread">输出详情<span class="toggle"></span></summary><pre>${escapeHtml(content)}</pre></details>`;
}

function processCard(running) {
  const title = running ? '正在检查 · NativeChatPage.ets' : '工作了 18s';
  const stepState = running ? 'state-attention' : 'state-working';
  return `<details class="process${running ? ' is-running' : ''}" ${details('process')}><summary>
      ${running ? spinner(true) : ''}<span>${title}</span><span class="work-chevron" aria-hidden="true">›</span></summary>
    <div><details class="step" ${details('process-plan')}><summary class="row"><i class="dot tiny state-idle"></i><span class="step-name">思考</span><span class="grow ellipsis">梳理需要检查的界面</span><span class="toggle"></span></summary>
      <div class="step-content"><p>先查看页面结构，再核对各类文件链接的交互。</p></div></details>
    <details class="step" ${details('process-read')}><summary class="row"><i class="dot tiny state-working"></i><span class="step-name">读取</span><span class="grow ellipsis mono">README.md</span><span class="toggle"></span></summary>
      <div class="step-content"><pre>README.md
已读取文件内容</pre></div></details>
    <details class="step" ${details('process-check')}><summary class="row"><i class="dot tiny ${stepState}"></i><span class="step-name">检查</span><span class="grow ellipsis mono">NativeChatPage.ets</span>${running ? '<span>执行中</span>' : ''}<span class="toggle"></span></summary>
      <div class="step-content"><pre>${running ? '正在查看文件预览入口' : '已核对文件预览入口'}</pre></div></details></div></details>`;
}

function approvalCard(chat) {
  return `<section class="card approval"><h2 class="row"><i class="dot ${chat.approval ? '' : 'state-attention'}"></i>是否允许读取工作区目录？</h2>
    <pre>读取 orca-harmonyos 工作区目录</pre>${chat.approval ? '<p class="resolved">✓ 已确认处理</p>' : `<div class="row approval-options">
      ${button('允许', 'approval', 'green', valueAttribute('accepted'))}${button('拒绝', 'approval', 'danger', valueAttribute('rejected'))}</div>`}</section>`;
}

function questionOption(label, detail, key, selected) {
  return `<button type="button" class="question-option" data-action="question-option" ${valueAttribute(key)} aria-pressed="${selected}">${label}${detail ? `<small>${detail}</small>` : ''}</button>`;
}

function singleQuestionCard(chat) {
  return `<section class="card question"><h2>Agent 提问</h2><p>先审核哪部分？</p>${chat.singleAnswer ? '<p class="resolved">✓ 已回答</p>'
    : `${questionOption('会话界面', '查看消息、输入栏和附件操作', 'single:chat', false)}${questionOption('主机与工作区', '查看配对、搜索与项目管理', 'single:host', false)}`}</section>`;
}

function countAnswers(chat) {
  return Number(chat.answers.pages.length > 0) + Number(Boolean(chat.answers.pace || chat.answers.other.trim()));
}

function questionCard(chat) {
  const count = countAnswers(chat);
  return `<form id="question-form" class="card question"><header class="row spread"><h2>Agent 提问</h2>
    ${chat.questionDone ? '' : `<small class="muted">共 2 题 · <span id="answer-count">已选 ${count}/2</span></small>`}</header>
    ${chat.questionDone ? '<p>确认原型审核范围与顺序</p><p class="resolved">✓ 已回答</p>' : `<fieldset class="question-field"><legend>1. 审核哪些页面？ <span class="chip blue">多选</span></legend>
      ${questionOption('工作区', '', 'pages:workspace', chat.answers.pages.includes('workspace'))}${questionOption('文件预览', '', 'pages:preview', chat.answers.pages.includes('preview'))}</fieldset>
    <fieldset class="question-field"><legend>2. 怎样安排审核？</legend>${questionOption('一起审核', '', 'pace:together', chat.answers.pace === 'together')}
      ${questionOption('分步审核', '', 'pace:split', chat.answers.pace === 'split')}
      <input id="question-other" class="input" aria-label="其他自定义回答" placeholder="其他自定义回答（可选）..." value="${escapeHtml(chat.answers.other)}"></fieldset>
    ${button(`提交回答 (${count}/2)`, '', 'blue md fill', `id="submit-answers"${count < 2 ? ' disabled' : ''}`)}`}</form>`;
}

function renderAsyncQuestion(ask) {
  return `<form id="async-question-form" class="async-question-dock glass" aria-labelledby="async-question-title">
    <h2 id="async-question-title">Agent 提问</h2>
    <div class="async-question-fields">
      ${ask.questions.map(({ title, options }, index) => `<fieldset class="question-field">
        <legend>${escapeHtml(title)}</legend>
        ${options.map(option => `<label class="question-option async-question-option">
          <input name="pick-${index}" type="radio" value="${escapeHtml(option)}"${ask.answers?.[index].choice === option ? ' checked' : ''}>
          <span>${escapeHtml(option)}</span>
        </label>`).join('')}
        <input name="reply-${index}" class="input" placeholder="${options.length ? '补充说明或自填答案' : '输入回答'}"
          aria-label="${options.length ? '补充说明或自填答案' : '输入回答'}" value="${escapeHtml(ask.answers?.[index].text)}">
      </fieldset>`).join('')}
    </div>
    <p class="async-question-status" role="status" hidden></p>
    <button class="btn primary md fill" type="submit" disabled>提交</button>
  </form>`;
}

function hasAsyncAnswer(answer) {
  return Boolean(answer.choice || answer.text.trim());
}

function updateAsyncQuestionForm(form, ask) {
  const status = form.querySelector('.async-question-status');
  const submit = form.querySelector('button[type=submit]');
  const waiting = ask.phase === 'sending' || ask.phase === 'queued';
  const answered = ask.answers?.filter(hasAsyncAnswer).length ?? 0;
  const remaining = ask.questions.length - answered;
  form.querySelectorAll('fieldset').forEach(field => { field.disabled = waiting; });
  status.textContent = {
    ready: ask.questions.length > 1 && remaining ? `还有 ${remaining} 题待回答` : '',
    sending: '正在发送回答…', queued: '等待回答送达…', error: '回答发送失败，请重试。'
  }[ask.phase];
  status.hidden = !status.textContent;
  status.classList.toggle('is-error', ask.phase === 'error');
  submit.textContent = ask.phase === 'error' ? '重试' : '提交';
  submit.disabled = waiting || answered === 0;
}

function inputAsyncQuestion(form) {
  const ask = getConversation().asyncAsk;
  const data = new FormData(form);
  ask.answers = ask.questions.map((_, index) => ({
    choice: data.get(`pick-${index}`) || '',
    text: data.get(`reply-${index}`) || ''
  }));
  updateAsyncQuestionForm(form, ask);
}

function submitAsyncQuestion(form) {
  const target = route;
  const chat = getConversation(target);
  const ask = chat.asyncAsk;
  if (form.querySelector('button[type=submit]').disabled) return;
  const firstUnanswered = ask.answers.findIndex(answer => !hasAsyncAnswer(answer));
  if (firstUnanswered >= 0) {
    form.querySelectorAll('fieldset')[firstUnanswered].querySelector('input').focus();
    return;
  }
  const queued = params.get('asyncDelivery') === 'queued';
  ask.phase = queued ? 'queued' : 'sending';
  updateAsyncQuestionForm(form, ask);
  setTimeout(() => {
    if (chat.asyncAsk !== ask) return;
    if (ask.failNext) {
      ask.failNext = false;
      ask.phase = 'error';
      const currentForm = chatIsOpen(target) && app.querySelector('#async-question-form');
      if (currentForm) updateAsyncQuestionForm(currentForm, ask);
      return;
    }
    const reply = ask.questions.map(({ title }, index) => {
      const answer = ask.answers[index];
      return `> ${title}\n\n${[answer.choice, answer.text.trim()].filter(Boolean).join('\n')}`;
    }).join('\n\n');
    chat.asyncAsk = undefined;
    chat.messages.push({ type: 'user', text: reply, time: currentTime() });
    if (chatIsOpen(target)) render({ bottom: true });
  }, queued ? 2300 : 700);
}

function renderComposer(chat, terminal) {
  const ready = chat.phase === 'ready';
  const disabled = !ready || chat.sending;
  const recording = Boolean(voicePress?.active);
  const cancelling = Boolean(voicePress?.cancelling);
  const hud = recording ? `<div class="voice-hud${cancelling ? ' is-cancelling' : ''}" role="status" aria-live="polite">
    <div class="voice-hud-head"><span class="voice-waves" aria-hidden="true"><i></i><i></i><i></i><i></i></span>
      <span class="grow">${cancelling ? '松开手指，取消发送' : '华为系统语音识别 · 正在聆听'}</span></div>
    <p class="voice-transcript">${escapeHtml(voicePress.transcript || '请开始说话...')}</p>
    <p class="voice-hint">${cancelling ? '已上滑至取消区域' : '松开发送 · 上滑取消'}</p></div>` : '';
  const tray = chat.pending.length ? `<div class="attachment-tray" aria-label="待发送附件">${chat.pending.map(item => `<div class="attachment-chip">${item.kind === 'image' ? `<img src="${escapeHtml(item.url)}" alt="">` : glyph('file')}<span class="grow"><span class="ellipsis">${escapeHtml(item.name)}</span><small>${item.uploading ? '上传中 45%' : item.size}</small></span>
    <button class="remove" type="button" data-action="remove-attachment" ${valueAttribute(item.id)} aria-label="移除 ${escapeHtml(item.name)}" ${chat.sending ? 'disabled' : ''}>✕</button></div>`).join('')}</div>` : '';
  if (voiceMode) {
    return `<footer class="composer">${hud}${tray}${chat.statusHint ? `<p class="info send-feedback" role="status">${chat.statusHint}</p>` : ''}
      <div class="composer-card is-voice${recording ? ' is-recording' : ''}${cancelling ? ' is-cancelling' : ''}" id="composer-form" data-terminal="${terminal}">
        <button type="button" class="composer-icon-btn" data-action="toggle-voice-mode" aria-label="切换文字输入" ${recording ? 'disabled' : ''}>${glyph('keyboard')}</button>
        <button type="button" class="voice-hold-btn" id="voice-hold-btn" ${disabled ? 'disabled' : ''}>${cancelling ? '松开取消' : recording ? '松开发送' : '按住说话'}</button>
        <button type="button" class="composer-icon-btn" data-action="attachments" aria-label="添加附件" ${disabled || recording ? 'disabled' : ''}>${glyph('plus')}</button>
      </div></footer>`;
  }
  return `<footer class="composer">${chat.statusHint ? `<p class="info send-feedback" role="status">${chat.statusHint}</p>` : ''}
    <form class="composer-card" id="composer-form" data-terminal="${terminal}">${tray}
      <textarea rows="1" id="chat-input" aria-label="${terminal ? '终端指令' : '消息'}" placeholder="${terminal ? '输入终端指令...' : '发消息...'}">${escapeHtml(chat.draft)}</textarea>
      <div class="composer-bar">
        <div class="composer-tools">
          <button type="button" class="composer-icon-btn" data-action="toggle-voice-mode" aria-label="切换语音输入" ${disabled ? 'disabled' : ''}>${glyph('voice')}</button>
          ${terminal ? '' : (() => {
            const effortShort = effortDisplayLabel(chat.modelEffort);
            const aria = effortShort ? `切换模型与思考强度，当前 ${chat.modelLabel}，思考强度 ${effortShort}` : `切换模型，当前 ${chat.modelLabel}`;
            return `<button type="button" class="model-trigger" data-action="open-models" aria-label="${escapeHtml(aria)}" ${disabled || chat.modelLoading ? 'disabled' : ''}>${glyph('bolt')}<span class="ellipsis">${escapeHtml(chat.modelLoading ? '切换中...' : chat.modelLabel)}</span>${!chat.modelLoading && effortShort ? `<span class="model-effort-badge">· ${escapeHtml(effortShort)}</span>` : ''}${glyph('chevron', 'chevron')}</button>`;
          })()}
        </div>
        <div class="composer-tools">
          <button type="button" class="composer-icon-btn" data-action="attachments" aria-label="添加附件" ${disabled ? 'disabled' : ''}>${glyph('plus')}</button>
          <button type="submit" class="composer-send" id="send-message" aria-label="发送" disabled>${glyph('send')}</button>
        </div>
      </div></form></footer>`;
}

function updateComposer() {
  const composer = app.querySelector('#composer-form');
  if (!composer) return;
  const input = composer.querySelector('#chat-input');
  if (!input) return;
  const chat = getConversation();
  input.style.height = '36px';
  input.style.height = `${Math.min(112, Math.max(36, input.scrollHeight))}px`;
  const hasDraft = Boolean(chat.draft.trim() || chat.pending.length);
  const stop = composer.dataset.terminal !== 'true' && chat.working && !hasDraft;
  const send = composer.querySelector('#send-message');
  send.disabled = chat.phase !== 'ready' || chat.sending || (!hasDraft && !stop);
  send.classList.toggle('stop', stop);
  send.setAttribute('aria-label', stop ? '停止生成' : '发送');
  send.innerHTML = chat.sending ? spinner(true) : glyph(stop ? 'stop' : 'send');
}

function chatIsOpen(target) {
  return route.page === 'chat' && routePath(route) === routePath(target);
}

function updateSession(target, changes) {
  const session = getWorkspace(target.hostId).sessions[target.sessionId];
  if (session) Object.assign(session, changes);
}

function retryChat() {
  const target = route;
  const chat = getConversation();
  chat.phase = 'loading';
  render();
  setTimeout(() => {
    chat.phase = 'ready';
    updateSession(target, { status: 'idle' });
    if (chatIsOpen(target)) render();
  }, 550);
}

function loadOlder() {
  const target = route;
  const chat = getConversation();
  chat.older = 'loading';
  render({ keep: true });
  setTimeout(() => {
    chat.older = false;
    chat.olderLoaded = true;
    if (chatIsOpen(target)) render({ keep: true });
  }, 450);
}

function currentTime() {
  return new Date().toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' });
}

function terminalMessage(chat, text) {
  chat.terminal.push(text);
  chat.messages.push({ type: 'output', id: `output-${++sequence}`, text });
}

function submitMessage() {
  const target = route;
  const chat = getConversation();
  const terminal = getWorkspace().sessions[target.sessionId].kind === 'terminal';
  if (chat.phase !== 'ready' || chat.sending) return;
  if (!chat.draft.trim() && !chat.pending.length) {
    if (!terminal && chat.working) {
      chat.turn += 1;
      chat.working = false;
      chat.asyncAsk = undefined;
      chat.v2Cancelled = true;
      chat.messages.forEach(item => { if (item.type === 'user') item.delivery = ''; });
      updateSession(target, { status: 'idle' });
      render({ bottom: true });
      toast('已停止当前回复');
    }
    return;
  }
  const text = chat.draft.trim();
  const files = chat.pending.slice();
  if (files.length) {
    chat.sending = true;
    chat.pending.forEach(file => { file.uploading = true; });
    chat.statusHint = '正在上传附件...';
    render({ bottom: true });
    setTimeout(() => finishSend(target, chat, terminal, text, files), 520);
  } else finishSend(target, chat, terminal, text, files);
}

function finishSend(target, chat, terminal, text, files) {
  const wasWorking = chat.working;
  const message = { type: 'user', text, time: currentTime(), attachments: files, delivery: wasWorking ? '排队中' : '' };
  chat.messages.push(message);
  chat.pending = [];
  chat.draft = '';
  chat.sending = false;
  chat.statusHint = '';
  if (terminal) {
    if (text) chat.terminal.push(`$ ${text}`);
    terminalMessage(chat, '指令已发送到终端');
  } else chat.working = true;
  updateSession(target, { preview: text || files.map(item => item.name).join('、'), status: terminal ? 'idle' : 'working', updated: '刚刚' });
  if (chatIsOpen(target)) render({ bottom: true });
  if (terminal) return;
  const turn = ++chat.turn;
  setTimeout(() => {
    if (chat.turn !== turn) return;
    chat.working = false;
    chat.asyncAsk = undefined;
    chat.messages.forEach(item => { if (item.type === 'user') item.delivery = ''; });
    chat.messages.push({ type: 'assistant', text: files.length ? '已收到附件。你可以点击消息中的附件查看预览。' : '已收到消息，我会继续检查并汇报结果。', time: currentTime() });
    updateSession(target, { status: 'idle' });
    if (chatIsOpen(target)) {
      const stream = app.querySelector('[data-scroll]');
      const following = stream.scrollHeight - stream.scrollTop - stream.clientHeight < 40;
      const inputFocused = document.activeElement === app.querySelector('#chat-input');
      render({ bottom: following, keep: !following });
      if (inputFocused) app.querySelector('#chat-input').focus({ preventScroll: true });
    }
  }, 1600);
}

const CODE_KEYWORDS = new Set([
  'import', 'export', 'from', 'as', 'default', 'struct', 'class', 'interface', 'type', 'enum',
  'extends', 'implements', 'const', 'let', 'var', 'function', 'return', 'if', 'else', 'for',
  'while', 'do', 'switch', 'case', 'break', 'continue', 'try', 'catch', 'finally', 'throw',
  'new', 'this', 'super', 'async', 'await', 'private', 'public', 'protected', 'static',
  'readonly', 'void', 'typeof', 'instanceof', 'in', 'of', 'def', 'elif', 'pass', 'with',
  'lambda', 'yield', 'fn', 'pub', 'mut', 'match', 'impl', 'trait', 'package', 'func', 'defer', 'go'
]);

const CODE_LITERALS = new Set(['true', 'false', 'null', 'undefined', 'NaN', 'Infinity', 'None', 'True', 'False']);
const CODE_PRIMITIVES = new Set(['string', 'number', 'boolean', 'any', 'unknown', 'never', 'object', 'int', 'float', 'bool', 'char', 'u8', 'u32', 'i32', 'usize']);

const LANG_LABELS = {
  ets: 'ArkTS', ts: 'TypeScript', tsx: 'TSX', js: 'JavaScript', jsx: 'JSX', mjs: 'JavaScript',
  html: 'HTML', htm: 'HTML', svg: 'SVG', xml: 'XML', css: 'CSS', scss: 'SCSS',
  json: 'JSON', json5: 'JSON5', md: 'Markdown', markdown: 'Markdown',
  py: 'Python', go: 'Go', rs: 'Rust', java: 'Java', kt: 'Kotlin', swift: 'Swift',
  sh: 'Shell', bash: 'Bash', ps1: 'PowerShell', yaml: 'YAML', yml: 'YAML', sql: 'SQL', txt: 'Text'
};

function fileExtension(name) {
  const parts = String(name || '').toLowerCase().split('.');
  return parts.length > 1 ? parts.at(-1) : '';
}

function languageLabelFor(name) {
  const ext = fileExtension(name);
  return LANG_LABELS[ext] || (ext ? ext.toUpperCase() : 'Code');
}

function wrapToken(kind, text) {
  const escaped = escapeHtml(text);
  return kind ? `<span class="tok-${kind}">${escaped}</span>` : escaped;
}

function highlightMarkupLine(line) {
  let out = '';
  let i = 0;
  while (i < line.length) {
    if (line.startsWith('<!--', i)) {
      const end = line.indexOf('-->', i + 4);
      const slice = end >= 0 ? line.slice(i, end + 3) : line.slice(i);
      out += wrapToken('comment', slice);
      i += slice.length;
    } else if (line[i] === '<') {
      const close = line.indexOf('>', i + 1);
      if (close < 0) {
        out += escapeHtml(line.slice(i));
        break;
      }
      const tagBody = line.slice(i + 1, close);
      const tagMatch = /^([/!]?[A-Za-z][\w:-]*)([\s\S]*)$/.exec(tagBody);
      if (!tagMatch) {
        out += escapeHtml(line.slice(i, close + 1));
      } else {
        out += wrapToken('punct', '<') + wrapToken('tag', tagMatch[1]);
        let rest = tagMatch[2];
        let j = 0;
        while (j < rest.length) {
          const attrMatch = /^(\s+)([A-Za-z_:@][\w:.-]*)(\s*=\s*)?/.exec(rest.slice(j));
          if (attrMatch) {
            out += escapeHtml(attrMatch[1]) + wrapToken('attr', attrMatch[2]);
            j += attrMatch[1].length + attrMatch[2].length;
            if (attrMatch[3]) {
              out += wrapToken('punct', attrMatch[3]);
              j += attrMatch[3].length;
              const q = rest[j];
              if (q === '"' || q === "'") {
                const qEnd = rest.indexOf(q, j + 1);
                const val = qEnd >= 0 ? rest.slice(j, qEnd + 1) : rest.slice(j);
                out += wrapToken('string', val);
                j += val.length;
              }
            }
          } else {
            out += escapeHtml(rest[j]);
            j += 1;
          }
        }
        out += wrapToken('punct', '>');
      }
      i = close + 1;
    } else {
      const nextTag = line.indexOf('<', i);
      const text = nextTag >= 0 ? line.slice(i, nextTag) : line.slice(i);
      out += escapeHtml(text);
      i += text.length;
    }
  }
  return out || ' ';
}

function highlightCodeLine(line, ext) {
  if (!line) return ' ';
  const lower = (ext || '').toLowerCase();
  if (['html', 'htm', 'xml', 'svg'].includes(lower)) return highlightMarkupLine(line);
  if (['md', 'markdown'].includes(lower)) {
    if (/^\s*#{1,6}\s/.test(line)) return wrapToken('keyword', line);
    if (/^\s*>/.test(line)) return wrapToken('comment', line);
    if (/^\s*[-*+]\s/.test(line)) {
      const m = /^(\s*[-*+]\s)(.*)$/.exec(line);
      return wrapToken('punct', m[1]) + escapeHtml(m[2]);
    }
    return escapeHtml(line);
  }
  const hashComment = ['py', 'sh', 'bash', 'yaml', 'yml', 'toml', 'ps1'].includes(lower);
  const isJson = ['json', 'json5'].includes(lower);
  let out = '';
  let i = 0;
  while (i < line.length) {
    const ch = line[i];
    if (ch === '/' && line[i + 1] === '/') {
      out += wrapToken('comment', line.slice(i));
      break;
    }
    if (ch === '/' && line[i + 1] === '*') {
      const end = line.indexOf('*/', i + 2);
      const slice = end >= 0 ? line.slice(i, end + 2) : line.slice(i);
      out += wrapToken('comment', slice);
      i += slice.length;
      continue;
    }
    if (hashComment && ch === '#') {
      out += wrapToken('comment', line.slice(i));
      break;
    }
    if (ch === '"' || ch === "'" || ch === '`') {
      let j = i + 1;
      while (j < line.length && line[j] !== ch) {
        if (line[j] === '\\') j += 1;
        j += 1;
      }
      const slice = line.slice(i, Math.min(line.length, j + 1));
      const isJsonKey = isJson && /^\s*:/.test(line.slice(j + 1));
      out += wrapToken(isJsonKey ? 'attr' : 'string', slice);
      i += slice.length;
      continue;
    }
    if (ch === '@' && /[A-Za-z_]/.test(line[i + 1] || '')) {
      const m = /^@[A-Za-z_]\w*/.exec(line.slice(i));
      out += wrapToken('decorator', m[0]);
      i += m[0].length;
      continue;
    }
    if (/[0-9]/.test(ch)) {
      const m = /^(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)/.exec(line.slice(i));
      out += wrapToken('number', m[0]);
      i += m[0].length;
      continue;
    }
    if (/[A-Za-z_$]/.test(ch)) {
      const m = /^[A-Za-z_$][\w$]*/.exec(line.slice(i));
      const word = m[0];
      const after = line.slice(i + word.length);
      let kind = '';
      if (CODE_KEYWORDS.has(word)) kind = 'keyword';
      else if (CODE_LITERALS.has(word)) kind = 'number';
      else if (CODE_PRIMITIVES.has(word) || /^[A-Z][A-Za-z0-9_]*$/.test(word)) kind = 'type';
      else if (/^\s*\(/.test(after)) kind = 'func';
      out += wrapToken(kind, word);
      i += word.length;
      continue;
    }
    if ('{}()[];,.:=+-*/<>!&|?'.includes(ch)) {
      out += wrapToken('punct', ch);
      i += 1;
      continue;
    }
    out += escapeHtml(ch);
    i += 1;
  }
  return out || ' ';
}

function highlightCodeBlock(source, ext) {
  return source.split('\n').map(line => highlightCodeLine(line, ext)).join('\n');
}

const workbookAmount = new Intl.NumberFormat('zh-CN', { style: 'currency', currency: 'CNY', maximumFractionDigits: 0 });

function workbookGrid(name, columns, rows, footer = '') {
  return `<table class="workbook-grid" aria-label="${name}">
    <thead>
      <tr aria-hidden="true"><th class="workbook-index"></th>${columns.map((_, i) => `<th>${String.fromCharCode(65 + i)}</th>`).join('')}</tr>
      <tr><th scope="col" class="workbook-index" aria-label="行号"></th>${columns.map(column => `<th scope="col">${escapeHtml(column)}</th>`).join('')}</tr>
    </thead><tbody>${rows.map((row, i) => `<tr><th scope="row" class="workbook-index">${i + 1}</th>${row.map(value => `<td>${escapeHtml(value)}</td>`).join('')}</tr>`).join('')}</tbody>
    ${footer}</table>`;
}

function renderWorkbookSummary() {
  const totals = new Map();
  let units = 0;
  let amount = 0;
  for (const [, , category, , quantity, revenue] of workbookExampleSales) {
    const [currentUnits, currentAmount] = totals.get(category) ?? [0, 0];
    totals.set(category, [currentUnits + quantity, currentAmount + revenue]);
    units += quantity;
    amount += revenue;
  }
  const maxAmount = Math.max(...[...totals.values()].map(([, total]) => total));
  const rows = [...totals].map(([category, [quantity, revenue]]) => [category, quantity, workbookAmount.format(revenue)]);
  return `<div class="workbook-summary">
    <h2>12 月销售汇总</h2>
    ${workbookGrid('销售汇总', ['品类', '销量（件）', '销售额'], rows,
      `<tfoot><tr><td class="workbook-index"></td><th scope="row">合计</th><td>${units}</td><td>${workbookAmount.format(amount)}</td></tr></tfoot>`)}
    <figure class="workbook-chart" aria-label="各品类销售额">
      <figcaption>各品类销售额</figcaption>
      <ul>${[...totals].map(([category, [, revenue]]) => `<li><span>${category}</span>
        <span class="workbook-bar-track" aria-hidden="true"><i style="width:${revenue / maxAmount * 100}%"></i></span>
        <span>${workbookAmount.format(revenue)}</span></li>`).join('')}</ul>
    </figure>
  </div>`;
}

function renderWorkbook(file) {
  const { phase } = documentView;
  const header = documentPreviewHeader(file);
  if (phase === 'loading') return header + loading('正在读取原文件…');
  if (phase === 'error' || phase === 'missing') {
    const message = phase === 'missing' ? '文件可能已在桌面主机上移动或删除。' : '读取文件中断，请重试。';
    return `${header}<div class="center-state"><h2>${phase === 'missing' ? '找不到文件' : '无法预览工作簿'}</h2>
      <p role="alert">${message}</p>${button('重试', 'document-retry', 'primary md')}</div>`;
  }
  if (phase === 'unsupported') return documentUnavailable(header);
  const selectedName = workbookSheets[documentView.sheet];
  const grid = documentView.sheet === 'summary' ? renderWorkbookSummary()
    : workbookGrid(selectedName, ['日期', '产品', '品类', '客户', '销量（件）', '销售额'],
      workbookExampleSales.map(([date, product, category, client, units, amount]) =>
        [date, product, category, client, units, workbookAmount.format(amount)]));
  return `${header}
    ${phase === 'empty' ? '<div class="center-state"><h2>工作表为空</h2></div>'
      : `<div class="scroll workbook-canvas" data-scroll tabindex="0" aria-label="${selectedName}工作表">${grid}</div>`}
    <div class="workbook-tabs" role="group" aria-label="切换工作表">
      ${Object.entries(workbookSheets).map(([id, name]) => button(name, 'workbook-sheet', '', `${valueAttribute(id)} aria-pressed="${id === documentView.sheet}"`)).join('')}
    </div>`;
}

function selectWorkbookSheet(id) {
  if (!Object.hasOwn(workbookSheets, id) || id === documentView.sheet) return;
  const current = app.querySelector('.workbook-canvas');
  if (current) documentView.offsets[documentView.sheet] = { left: current.scrollLeft, top: current.scrollTop };
  documentView.sheet = id;
  render();
  const offset = documentView.offsets[id];
  if (offset) app.querySelector('.workbook-canvas')?.scrollTo(offset);
  app.querySelector('.workbook-tabs [aria-pressed="true"]')?.focus({ preventScroll: true });
}

function retryDocumentPreview() {
  const target = route;
  documentView.phase = 'loading';
  render();
  setTimeout(() => {
    if (route !== target) return;
    documentView.phase = initialDocumentPhase === 'missing' ? 'missing' : 'ready';
    render();
  }, 550);
}

function documentIdentity(file) {
  const icon = file.kind === 'workbook' ? 'excel' : (file.label === 'Word' ? 'word' : 'pdf');
  const mark = { excel: '', word: 'W', pdf: 'PDF' }[icon];
  return `<span class="document-format-icon ${icon}" aria-hidden="true">
    <span class="document-format-mark">${mark}</span></span>
    <span class="grow"><strong class="ellipsis">${escapeHtml(file.name)}</strong><small>${file.label || 'Excel'} · ${file.size}</small></span>`;
}

function documentCard(fileId) {
  const file = demoFiles[fileId];
  return `<div class="workbook-file">
    <a href="#preview/${route.hostId}/${route.sessionId}/${fileId}" data-action="open-file" ${valueAttribute(fileId)}>
      ${documentIdentity(file)}</a>
    <button type="button" class="btn icon round" data-action="document-actions" ${valueAttribute(fileId)}
      aria-label="${escapeHtml(file.name)}的文件操作">${glyph('more')}</button>
  </div>`;
}

function documentPreviewHeader(file) {
  const canSave = ['ready', 'empty', 'unsupported'].includes(documentView.phase);
  return `<header class="topbar compact-bar preview-bar">${backButton()}
    <div class="grow"><h1 class="ellipsis" title="${escapeHtml(file.name)}">${escapeHtml(file.name)}</h1>
      <p class="muted">${file.label || 'Excel'} · ${file.size}</p></div>
    ${canSave ? `<button type="button" class="btn icon round document-preview-more"
      data-action="document-actions" ${valueAttribute(route.fileId)} aria-label="更多文件操作">${glyph('more')}</button>` : ''}
  </header>`;
}

function documentUnavailable(header) {
  return `${header}<div class="center-state"><h2>此文件暂时无法预览</h2>
    <p>仍可保存原文件，在支持此格式的应用中打开。</p>
    ${button('保存为本地文件', 'download-original', 'primary md')}</div>`;
}

function renderOfficeDocument(file) {
  const header = documentPreviewHeader(file);
  const { phase } = documentView;
  if (phase === 'loading') return header + loading('正在读取原文件…');
  if (phase === 'error' || phase === 'missing') {
    const message = phase === 'missing' ? '文件可能已在桌面主机上移动或删除。' : '读取文件中断，请重试。';
    return `${header}<div class="center-state"><h2>${phase === 'missing' ? '找不到文件' : '无法预览文档'}</h2>
      <p role="alert">${message}</p>${button('重试', 'document-retry', 'primary md')}</div>`;
  }
  if (phase === 'unsupported') return documentUnavailable(header);
  const sections = file.sections.map(([title, body]) => `<section><h3>${escapeHtml(title)}</h3><p>${escapeHtml(body)}</p></section>`);
  const pdf = file.label === 'PDF';
  return `${header}<div class="scroll document-preview" data-scroll aria-label="${file.label} 文档内容">
    <article class="document-paper"><h2>${escapeHtml(file.title)}</h2>${(pdf ? sections.slice(0, 2) : sections).join('')}
      ${pdf ? '<footer>1 / 2</footer>' : ''}</article>
    ${pdf ? `<article class="document-paper">${sections[2]}<footer>2 / 2</footer></article>` : ''}
  </div>`;
}

function openDocumentActions(fileId) {
  const file = demoFiles[fileId];
  openSheet('document-actions', `<section class="sheet">
    ${sheetHeader('文件操作', '', '关闭')}
    <div class="workbook-file">${documentIdentity(file)}</div>
    ${button('保存为本地文件', 'download-original', 'primary lg fill', valueAttribute(fileId))}
  </section>`);
}

function downloadOriginal(fileId) {
  const file = demoFiles[fileId || route.fileId];
  openSheet('download-location', `<section class="sheet">
    ${sheetHeader('选择保存位置', '', '取消')}
    <fieldset class="workbook-folders"><legend>我的手机</legend>
      ${['Download', '文档'].map((folder, i) => `<label>
        ${glyph('folder')}<span>${folder}</span><input type="radio" name="download-folder" value="${folder}" ${i === 0 ? 'checked' : ''}>
      </label>`).join('')}
    </fieldset>
    <p class="muted">${escapeHtml(file.name)}</p>
    <p class="error" id="download-error" role="alert" hidden>未能写入这个位置。请重试，或选择其他位置。</p>
    ${button('保存', 'download-confirm', 'primary lg fill')}
  </section>`);
}

function formatVideoTime(sec) {
  const s = Math.max(0, Math.floor(Number(sec) || 0));
  const mm = String(Math.floor(s / 60)).padStart(2, '0');
  const ss = String(s % 60).padStart(2, '0');
  return `${mm}:${ss}`;
}

function stopVideoTimers() {
  if (videoDownloadTimer) {
    clearInterval(videoDownloadTimer);
    videoDownloadTimer = 0;
  }
  if (videoPlaybackTimer) {
    clearInterval(videoPlaybackTimer);
    videoPlaybackTimer = 0;
  }
}

function syncVideoDom() {
  const rootEl = app.querySelector('.video-preview-page');
  if (!rootEl) return;
  const file = demoFiles[videoView.fileId];
  if (!file || file.kind !== 'video') return;
  const dur = Math.max(1, file.durationSec || 1);
  const pct = Math.max(0, Math.min(100, (videoView.currentTime / dur) * 100));
  const timeEl = rootEl.querySelector('[data-video-time]');
  if (timeEl) timeEl.textContent = `${formatVideoTime(videoView.currentTime)} / ${formatVideoTime(file.durationSec)}`;
  const seekEl = rootEl.querySelector('[data-video-seek]');
  if (seekEl) {
    seekEl.value = String(Math.floor(videoView.currentTime));
    seekEl.style.setProperty('--seek-pct', `${pct}%`);
  }
  const barFill = rootEl.querySelector('.video-chart-bar-live');
  if (barFill) {
    const wave = 46 + Math.sin(videoView.currentTime * 0.65) * 24;
    barFill.style.width = `${wave.toFixed(1)}%`;
  }
  const sceneIdxEl = rootEl.querySelector('[data-video-scene]');
  if (sceneIdxEl) {
    const chapters = ['第 1 章 · 什么是美元指数 (DXY)', '第 2 章 · 六币篮子与权重计算', '第 3 章 · 三大驱动与预期差', '第 4 章 · 账单影响与两大误区', '第 5 章 · 三问读新闻与收尾'];
    const idx = Math.min(chapters.length - 1, Math.floor((videoView.currentTime / dur) * chapters.length));
    sceneIdxEl.textContent = chapters[idx];
  }
  const tcEl = rootEl.querySelector('[data-video-tc]');
  if (tcEl) tcEl.textContent = `TC ${formatVideoTime(videoView.currentTime)} · ${videoView.rate}x`;
}

function ensureVideoPlaybackLoop() {
  if (videoPlaybackTimer) return;
  videoPlaybackTimer = setInterval(() => {
    if (route.page !== 'preview' || !videoPreviewIds.includes(route.fileId)) {
      stopVideoTimers();
      return;
    }
    const file = demoFiles[videoView.fileId];
    if (!file || videoView.phase !== 'ready' || !videoView.playing) return;
    const next = videoView.currentTime + 0.25 * videoView.rate;
    if (next >= file.durationSec) {
      videoView.currentTime = file.durationSec;
      videoView.playing = false;
      videoView.chromeVisible = true;
      stopVideoTimers();
      render();
      return;
    }
    videoView.currentTime = next;
    syncVideoDom();
  }, 250);
}

function startVideoDownload(fileId, recoverFromError = false) {
  stopVideoTimers();
  const target = route;
  const file = demoFiles[fileId];
  if (!file) return;
  if (videoCachedIds.has(fileId) && !recoverFromError && videoReviewScenario === 'demo') {
    videoView = { ...defaultVideoState(fileId), phase: 'ready', progress: 100, playing: true };
    render();
    ensureVideoPlaybackLoop();
    return;
  }
  videoView = {
    ...defaultVideoState(fileId),
    phase: 'loading',
    progress: 12,
    playing: false,
    currentTime: 0
  };
  render();
  videoDownloadTimer = setInterval(() => {
    if (route !== target) {
      stopVideoTimers();
      return;
    }
    videoView.progress = Math.min(100, videoView.progress + 22);
    if (videoView.progress >= 100) {
      stopVideoTimers();
      if (!recoverFromError && videoReviewScenario === 'missing') {
        videoView.phase = 'missing';
      } else if (file.empty || videoReviewScenario === 'empty') {
        videoView.phase = 'empty';
      } else if (file.unsupported || videoReviewScenario === 'unsupported') {
        videoCachedIds.add(fileId);
        videoView.phase = 'unsupported';
      } else {
        videoCachedIds.add(fileId);
        videoView.phase = 'ready';
        videoView.playing = true;
        ensureVideoPlaybackLoop();
      }
      render();
    } else {
      const fill = app.querySelector('.video-loading-fill');
      const meta = app.querySelector('[data-video-loading-meta]');
      if (fill) fill.style.width = `${videoView.progress}%`;
      if (meta) {
        const loaded = ((file.totalMb || 0) * videoView.progress / 100).toFixed(1);
        meta.textContent = `${loaded} MB / ${(file.totalMb || 0).toFixed(1)} MB · ${videoView.progress}%`;
      }
    }
  }, 180);
}

function videoIdentity(file) {
  const details = [file.label || 'MP4', file.size, file.durationSec ? formatVideoTime(file.durationSec) : ''].filter(Boolean).join(' · ');
  return `<span class="document-format-icon video" aria-hidden="true">
    <span class="document-format-mark">▶</span></span>
    <span class="grow"><strong class="ellipsis">${escapeHtml(file.name)}</strong><small>${escapeHtml(details)}</small></span>`;
}

function videoCard(fileId) {
  const file = demoFiles[fileId];
  return `<div class="workbook-file">
    <a href="#preview/${route.hostId}/${route.sessionId}/${fileId}" data-action="open-file" ${valueAttribute(fileId)}>
      ${videoIdentity(file)}</a>
    <button type="button" class="btn icon round" data-action="video-actions" ${valueAttribute(fileId)}
      aria-label="${escapeHtml(file.name)}的视频操作">${glyph('more')}</button>
  </div>`;
}

function openVideoActions(fileId) {
  const targetId = fileId || route.fileId;
  const file = demoFiles[targetId];
  if (!file) return;
  const allowSystemPreview = route.page === 'preview' && ['ready', 'unsupported'].includes(videoView.phase);
  openSheet('video-actions', `<section class="sheet">
    ${sheetHeader('视频操作', '', '关闭')}
    <div class="workbook-file">${videoIdentity(file)}</div>
    <button type="button" class="btn primary lg fill" data-action="video-save-gallery" ${valueAttribute(targetId)} ${videoView.savingGallery ? 'disabled' : ''}>
      ${videoView.savingGallery ? `${spinner(true)} 正在保存到相册…` : '保存到相册'}
    </button>
    ${button('保存为本地文件', 'download-original', 'lg fill', valueAttribute(targetId))}
    ${allowSystemPreview ? button('使用系统预览', 'video-system-preview', 'lg fill', valueAttribute(targetId)) : ''}
  </section>`);
}

function saveVideoToGallery(fileId) {
  if (videoView.savingGallery) return;
  videoView.savingGallery = true;
  openVideoActions(fileId);
  setTimeout(() => {
    videoView.savingGallery = false;
    if (videoReviewScenario === 'save-error' && !videoView.saveGalleryFailedOnce) {
      videoView.saveGalleryFailedOnce = true;
      if (overlay.open) openVideoActions(fileId);
      toast('保存失败：相册临时授权已取消，请重试');
      return;
    }
    if (overlay.open) closeSheet();
    toast('已保存到相册');
  }, 500);
}

function renderVideoPreview(file) {
  if (videoView.fileId !== route.fileId) {
    videoView = defaultVideoState(route.fileId);
  }
  const { phase, progress, playing, currentTime, muted, rate, landscape, chromeVisible } = videoView;
  const canMore = ['ready', 'unsupported'].includes(phase);
  const metaParts = [file.label || 'MP4', file.size, file.resolution].filter(Boolean).join(' · ');
  const dur = Math.max(1, file.durationSec || 1);
  const seekPct = Math.max(0, Math.min(100, (currentTime / dur) * 100));
  const chapters = ['第 1 章 · 什么是美元指数 (DXY)', '第 2 章 · 六币篮子与权重计算', '第 3 章 · 三大驱动与预期差', '第 4 章 · 账单影响与两大误区', '第 5 章 · 三问读新闻与收尾'];
  const chapterText = chapters[Math.min(chapters.length - 1, Math.floor((currentTime / dur) * chapters.length))];
  if (phase === 'ready' && playing) {
    setTimeout(() => ensureVideoPlaybackLoop(), 0);
  }
  if (params.get('videoSheet') === '1' && !videoView.sheetAutoOpened && ['ready', 'unsupported'].includes(phase)) {
    videoView.sheetAutoOpened = true;
    setTimeout(() => openVideoActions(route.fileId), 30);
  }
  const topbar = `<header class="video-topbar${chromeVisible || phase !== 'ready' ? '' : ' is-hidden'}">
    <button type="button" class="btn icon round video-glass-btn" data-action="back" aria-label="返回">‹</button>
    <div class="video-title-wrap grow">
      <h1 class="ellipsis" title="${escapeHtml(file.name)}">${escapeHtml(file.name)}</h1>
      <p class="ellipsis">${escapeHtml(metaParts)}</p>
    </div>
    ${canMore ? `<button type="button" class="btn icon round video-glass-btn" data-action="video-actions" ${valueAttribute(route.fileId)} aria-label="更多视频操作">${glyph('more')}</button>` : ''}
  </header>`;

  let body = '';
  if (phase === 'loading') {
    const loadedMb = ((file.totalMb || 0) * progress / 100).toFixed(1);
    body = `<div class="video-center-state" role="status">
      <div class="video-progress-card">
        ${spinner()}
        <h2>正在读取视频…</h2>
        <div class="video-loading-track" aria-hidden="true"><i class="video-loading-fill" style="width:${progress}%"></i></div>
        <p class="video-loading-meta" data-video-loading-meta>${loadedMb} MB / ${(file.totalMb || 0).toFixed(1)} MB · ${progress}%</p>
        <p class="video-loading-tip">正在从桌面主机分段缓冲，完成后本地缓存秒开</p>
        ${button('取消', 'back', 'md video-ghost-btn')}
      </div>
    </div>`;
  } else if (phase === 'empty') {
    body = `<div class="video-center-state">
      <h2>视频文件为空</h2>
      <p>该视频文件大小为 0 B，暂无可播放内容。</p>
      <div class="row">${button('返回', 'back', 'primary md')}</div>
    </div>`;
  } else if (phase === 'missing' || phase === 'error') {
    const heading = phase === 'missing' ? '找不到视频文件' : '无法读取视频';
    const desc = phase === 'missing' ? '文件可能已在桌面主机上移动或删除。' : '与桌面主机连接中断，读取已停止。';
    body = `<div class="video-center-state">
      <h2>${heading}</h2>
      <p role="alert">${desc}</p>
      <div class="row">
        ${button('重试', 'video-retry', 'primary md')}
        ${button('复制路径', 'preview-path', 'md video-ghost-btn')}
      </div>
    </div>`;
  } else if (phase === 'unsupported') {
    body = `<div class="video-center-state">
      <h2>暂不支持应用内播放此视频</h2>
      <p>原视频已缓存到本地（${escapeHtml(file.label)} · ${escapeHtml(file.size)}），可使用系统预览打开或保存到手机。</p>
      <div class="row">
        ${button('使用系统预览', 'video-system-preview', 'primary md', valueAttribute(route.fileId))}
        ${button('保存为本地文件', 'download-original', 'md video-ghost-btn', valueAttribute(route.fileId))}
      </div>
    </div>`;
  } else {
    const playSvg = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5.5v13l10.5-6.5z"/></svg>';
    const pauseSvg = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><rect x="6.5" y="5" width="4" height="14" rx="1.2"/><rect x="13.5" y="5" width="4" height="14" rx="1.2"/></svg>';
    const muteSvg = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="m22 9-6 6M16 9l6 6"/></svg>';
    const volSvg = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 5 6 9H3v6h3l5 4z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M18.8 5.8a9 9 0 0 1 0 12.4"/></svg>';
    body = `<div class="video-stage${landscape ? ' is-landscape' : ''}" data-action="video-toggle-chrome">
      <div class="video-canvas-wrap">
        <div class="video-mock-frame${playing ? ' is-playing' : ''}">
          <div class="video-mock-badge">
            <span class="video-badge-group"><span>16:9 · ${escapeHtml(file.resolution || '1920×1080')}</span>${file.silent ? '<span class="video-silent-pill">静音</span>' : ''}</span>
            <span data-video-tc>TC ${formatVideoTime(currentTime)} · ${rate}x</span>
          </div>
          <div class="video-mock-headline">
            <strong data-video-scene>${escapeHtml(chapterText)}</strong>
            <small>DXY 美元指数 · EUR 57.6% · JPY 13.6% · GBP 11.9%</small>
          </div>
          <div class="video-mock-chart" aria-hidden="true">
            <div class="video-chart-row"><span>EUR</span><div class="video-chart-track"><i style="width:57.6%"></i></div><b>57.6%</b></div>
            <div class="video-chart-row"><span>DXY</span><div class="video-chart-track"><i class="video-chart-bar-live" style="width:${(46 + Math.sin(currentTime * 0.65) * 24).toFixed(1)}%"></i></div><b>104.2</b></div>
          </div>
        </div>
        ${!playing || chromeVisible ? `<button type="button" class="video-center-play" data-action="video-toggle-play" aria-label="${playing ? '暂停' : '播放'}">
          ${playing ? pauseSvg : playSvg}
        </button>` : ''}
      </div>
    </div>
    <footer class="video-controls${chromeVisible ? '' : ' is-hidden'}">
      <div class="video-seek-row">
        <input class="video-seek" type="range" min="0" max="${file.durationSec}" value="${Math.floor(currentTime)}"
          style="--seek-pct:${seekPct}%" data-video-seek aria-label="播放进度">
        <span class="video-time" data-video-time>${formatVideoTime(currentTime)} / ${formatVideoTime(file.durationSec)}</span>
      </div>
      <div class="video-control-bar">
        <button type="button" class="video-ctrl-btn" data-action="video-toggle-play" aria-label="${playing ? '暂停' : '播放'}">${playing ? pauseSvg : playSvg}</button>
        <button type="button" class="video-ctrl-btn" data-action="video-toggle-mute" aria-label="${muted ? '取消静音' : '静音'}">${muted ? muteSvg : volSvg}</button>
        <button type="button" class="video-ctrl-pill" data-action="video-cycle-rate" aria-label="切换倍速">${rate}x</button>
        <span class="grow"></span>
        <button type="button" class="video-ctrl-pill" data-action="video-toggle-landscape" aria-label="${landscape ? '退出横屏' : '横屏全屏'}">${landscape ? '竖屏' : '横屏'}</button>
      </div>
    </footer>`;
  }

  return `<section class="video-preview-page${landscape ? ' is-landscape' : ''}" aria-label="视频预览">${topbar}${body}</section>`;
}

function renderFilePreview() {
  if (isMarkdownTablePreview(route.sessionId, route.fileId)) {
    const header = settingsHeader('表格');
    if (!Object.hasOwn(markdownTableNames, route.fileId)) {
      return `${header}<div class="center-state"><h2>表格已不可用</h2></div>`;
    }
    return `${header}<section class="scroll table-preview-content markdown" data-scroll aria-label="表格预览">
      ${markdownTable(route.fileId, true)}</section>`;
  }
  const file = demoFiles[route.fileId];
  if (file.kind === 'video') return renderVideoPreview(file);
  if (file.kind === 'workbook') return renderWorkbook(file);
  if (file.kind === 'document') return renderOfficeDocument(file);
  const failed = file.kind === 'error';
  const ready = !failed && !previewState.loading;
  const switchable = ['markdown', 'html', 'svg'].includes(file.kind);
  const isCode = file.kind === 'code' || previewState.source;
  const path = file.lines ? `${file.path} · L${file.lines.join('–L')}` : file.path;
  const header = `<header class="topbar compact-bar preview-bar">${backButton()}<div class="grow"><h1 class="ellipsis">${escapeHtml(file.name)}</h1><p class="ellipsis" title="${escapeHtml(path)}">${escapeHtml(path)}</p></div>
    ${ready && switchable ? button(previewState.source ? file.kind === 'markdown' ? '渲染' : '预览' : '源码', 'preview-source', 'sm blue-soft') : ''}
    ${ready && isCode ? button(previewState.wrap ? '横滚' : '换行', 'preview-wrap', 'sm') : ''}${ready ? button('复制', 'preview-copy', 'sm') : ''}</header>`;
  if (previewState.loading) return `${header}${loading('正在读取文件内容...')}`;
  if (failed) return `${header}<div class="center-state"><h2>无法打开文件预览</h2><p class="error">${escapeHtml(file.error || `找不到文件 ${file.path}`)}</p><div class="row">
    ${button('重试', 'preview-retry', 'primary md')}${button('复制路径', 'preview-path', 'md')}</div></div>`;
  if (isCode) {
    const ext = fileExtension(file.name);
    const hasContent = typeof file.source === 'string' && file.source.length > 0;
    const rawLines = hasContent ? file.source.split('\n') : [];
    if (!hasContent) {
      return `${header}<div class="row preview-strip"><span class="preview-lang">${escapeHtml(languageLabelFor(file.name))}</span>
        <span class="preview-meta grow">0 行</span></div>
        <div class="center-state code-view"><p class="muted">文件为空</p></div>`;
    }
    const lines = rawLines.map((line, i) => {
      const number = i + 1;
      const marked = file.lines && number >= file.lines[0] && number <= file.lines[1];
      return `<div class="code-line${marked ? ' marked' : ''}"><span class="number">${number}</span><span class="line-text">${highlightCodeLine(line, ext)}</span></div>`;
    }).join('');
    return `${header}<div class="row preview-strip"><span class="preview-lang">${escapeHtml(languageLabelFor(file.name))}</span>
      <span class="preview-meta grow">${rawLines.length} 行${file.truncated ? ' · <span class="preview-warn">仅展示前段内容</span>' : ''}</span>
      ${file.lines ? button(`定位 L${file.lines.join('–L')}`, 'preview-line', 'sm blue-soft') : ''}</div>
      <section class="scroll code-view${previewState.wrap ? '' : ' no-wrap'}" data-scroll aria-label="文件源码"><div class="code-lines">${lines}</div></section>`;
  }
  if (file.kind === 'html') return `${header}<iframe class="scroll html-preview" title="HTML 文件预览" sandbox="allow-scripts" srcdoc="${escapeHtml(file.source)}"></iframe>`;
  if (file.kind === 'svg') {
    const svgDoc = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;padding:16px;min-height:100vh;box-sizing:border-box;display:flex;align-items:center;justify-content:center;background:#fff}svg{max-width:100%;height:auto}</style></head><body>${file.source}</body></html>`;
    return `${header}<iframe class="scroll html-preview" title="SVG 文件预览" sandbox srcdoc="${escapeHtml(svgDoc)}"></iframe>`;
  }
  return `${header}<article class="scroll preview-render markdown" data-scroll><h2>Orca HarmonyOS Client</h2><p>这是 Orca 的 HarmonyOS 客户端。</p><h3>界面与交互</h3>
    <ul><li>在主机列表配对桌面主机。</li><li>在工作区搜索、筛选和打开会话。</li><li>从会话打开文件预览。</li></ul>
    <h3>文件预览</h3><p>查看 ${linkToFile('html', '示例页面')} 或 ${linkToFile('code', 'NativeChatPage.ets:18–22')}。</p>
    <blockquote>此文档用于演示 Markdown 渲染及文件链接。</blockquote></article>`;
}

function scrollToLine() {
  const first = app.querySelector('.code-line.marked');
  if (!first) return;
  const scroller = app.querySelector('.code-view');
  const offset = first.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop;
  scroller.scrollTop = Math.max(0, offset - scroller.clientHeight / 3);
}

function retryFile() {
  const view = previewState;
  view.loading = true;
  render();
  setTimeout(() => {
    view.loading = false;
    if (route.page === 'preview' && view === previewState) render();
  }, 550);
}

function openSheet(type, content) {
  if (!overlay.open) sheetTrigger = document.activeElement;
  sheet = type;
  overlay.innerHTML = content;
  overlay.dataset.sheet = type;
  if (!toastRegion.isConnected) overlay.append(toastRegion);
  if (!overlay.open) overlay.showModal();
  else (overlay.querySelector('[autofocus]') || overlay.querySelector('button:not(:disabled)'))?.focus({ preventScroll: true });
}

function closeSheet() {
  if (!overlay.open) return;
  overlay.close();
  if (toastRegion.parentElement === overlay) overlay.after(toastRegion);
  overlay.replaceChildren();
  delete overlay.dataset.sheet;
  if (sheet.startsWith('session-')) sessionAction = undefined;
  if (sheet === 'notification-permission') pendingNotificationPermission = undefined;
  if (sheet === 'image') lightboxState = { attachment: null, menuOpen: false, saving: false };
  sheet = '';
  sheetTrigger?.focus({ preventScroll: true });
}

function dismissSheet() {
  if (sheet.startsWith('session-') && sessionAction?.busy) return;
  if (sheet === 'image' && lightboxState.saving) return;
  if (sheet === 'models' && modelSheetBusy) return;
  if (sheet === 'directory') showProjectSheet();
  else if (sheet === 'notification-permission') resolveNotificationPermission(false);
  else closeSheet();
}

function openSessionActions(id, trigger) {
  const session = getWorkspace().sessions[id];
  if (overlay.open || !session) return;
  trigger.focus({ preventScroll: true });
  sessionAction = { id, hostId: route.hostId, name: session.title, busy: false };
  showSessionActions();
}

function showSessionActions() {
  const { id, hostId } = sessionAction;
  const workspace = getWorkspace(hostId);
  const session = workspace.sessions[id];
  const group = workspace.groups.find(item => item.sessions.includes(id));
  const subtitle = [group?.name, group?.branch, session.agent].filter(Boolean).join(' · ');
  openSheet('session-actions', `<section class="sheet session-sheet">
    <div class="sheet-handle" aria-hidden="true"></div>
    <header><h2 class="ellipsis" id="overlay-title">${escapeHtml(session.title)}</h2><p class="muted ellipsis">${escapeHtml(subtitle)}</p></header>
    ${button('重命名', 'rename-session', 'session-option')}
    ${session.kind === 'chat' ? button('删除会话', 'delete-session', 'session-option danger') : ''}
    ${button('标记未读', 'mark-session-unread', 'session-option')}
  </section>`);
}

function showSessionRename() {
  const { name, busy } = sessionAction;
  openSheet('session-rename', `<form class="session-modal" id="session-rename-form">
    <h2 id="overlay-title">重命名会话</h2>
    <input id="session-name" class="input" aria-label="新的会话名称" placeholder="输入新的会话名称..." value="${escapeHtml(name)}" ${busy ? 'disabled' : 'autofocus'}>
    <div class="choice-row">${button('取消', 'dismiss', '', busy ? 'disabled' : '')}
    ${button(busy ? '保存中...' : '保存', '', 'blue', `id="session-rename-confirm"${busy || !name.trim() ? ' disabled' : ''}`)}</div>
  </form>`);
}

function showSessionDelete() {
  const { id, hostId, busy } = sessionAction;
  const title = getWorkspace(hostId).sessions[id].title;
  openSheet('session-delete', `<section class="session-modal" aria-describedby="session-delete-description">
    <h2 id="overlay-title">删除会话记录</h2>
    <p id="session-delete-description">确定要永久删除会话「${escapeHtml(title)}」吗？该操作无法撤销。</p>
    <div class="choice-row">${button('取消', 'dismiss', '', busy ? 'disabled' : '')}
    ${button(busy ? '删除中...' : '确认删除', 'confirm-delete-session', 'delete-confirm', busy ? 'disabled' : '')}</div>
  </section>`);
}

function changeSession(operation, showDialog) {
  const target = sessionAction;
  if (!target || target.busy) return;
  const workspace = getWorkspace(target.hostId);
  const session = workspace.sessions[target.id];
  if (operation === 'delete' && session.kind !== 'chat') return;
  const title = target.name.trim();
  if (operation === 'rename' && !title) return;
  target.busy = true;
  showDialog();
  setTimeout(() => {
    if (sessionAction !== target) return;
    target.busy = false;
    const labels = sessionOperationLabels[operation];
    if (params.get('scenario') === 'session-action-error') {
      showDialog();
      toast(`${labels.failure}：桌面主机暂时无法处理请求`);
      return;
    }
    if (operation === 'rename') session.title = title;
    else {
      const group = workspace.groups.find(item => item.sessions.includes(target.id));
      group.sessions = group.sessions.filter(id => id !== target.id);
      delete workspace.sessions[target.id];
      conversations.delete(`${target.hostId}/${target.id}`);
    }
    closeSheet();
    refreshSessionList(workspace, target.id);
    toast(labels.success);
  }, 450);
}

function markSessionUnread() {
  const target = sessionAction;
  if (!target || target.busy) return;
  const workspace = getWorkspace(target.hostId);
  const session = workspace.sessions[target.id];
  session.unread = true;
  closeSheet();
  refreshSessionList(workspace, target.id);
  toast(params.get('scenario') === 'session-action-error' ? '同步未读状态失败' : '已标为未读');
}

function markAllSessionsRead() {
  const workspace = getWorkspace();
  for (const group of workspace.groups) {
    group.sessions.forEach(id => { workspace.sessions[id].unread = false; });
  }
  refreshSessionList(workspace);
  toast(params.get('scenario') === 'session-action-error' ? '同步已读失败：桌面主机暂时无法处理请求' : '已全部标为已读');
}

function pathSeparator(path) {
  return /^[a-z]:/i.test(path) ? '\\' : '/';
}

function baseName(path) {
  return path.split(/[\\/]+/).filter(Boolean).at(-1) || path;
}

function joinPath(parent, name) {
  return `${parent.replace(/[\\/]+$/, '')}${pathSeparator(parent)}${name}`;
}

function projectText(label, key, placeholder, browse = false) {
  return `<div class="field"><label for="${key}">${label}</label><div class="row">
    <input class="input grow" id="${key}" data-project-field="${key}" value="${escapeHtml(projectForm[key])}" placeholder="${placeholder}">
    ${browse ? button('浏览', 'browse', 'blue-soft md') : ''}</div></div>`;
}

function showProjectSheet() {
  const mode = projectForm.mode;
  const modes = { existing: '已有目录', create: '新建项目', clone: '克隆仓库' };
  const submit = { existing: '添加项目', create: '创建项目', clone: '克隆并添加' };
  let fields;
  if (mode === 'existing') fields = projectText('主机目录路径', 'existingPath', '/Users/.../project', true) + projectText('显示名称（可选）', 'displayName', '留空默认使用目录名');
  else if (mode === 'create') fields = `${projectText('项目名称', 'name', '例如 my-app')}${projectText('父目录路径', 'parentPath', '/Users/.../projects', true)}
    <div class="field"><span>项目类型</span><div class="choice-row">${Object.entries({ git: 'Git 仓库', folder: '普通文件夹' }).map(([kind, label]) =>
      button(label, 'project-kind', `md${kind === projectForm.kind ? ' blue-soft' : ''}`, `${valueAttribute(kind)} aria-pressed="${kind === projectForm.kind}"`)).join('')}</div></div>`;
  else fields = projectText('Git 仓库地址', 'cloneUrl', 'https://github.com/owner/repo.git') + projectText('保存目录', 'destination', '/Users/.../projects', true) + projectText('目录名称（可选）', 'folderName', '留空默认使用仓库名');
  openSheet('project', `<form id="project-form" class="sheet">${sheetHeader('新增项目', `添加到主机 ${activeHost().name}`)}
    <div class="mode-tabs" aria-label="新增项目方式">${Object.entries(modes).map(([key, label]) =>
      button(label, 'project-mode', key === mode ? 'blue' : '', `${valueAttribute(key)} aria-pressed="${key === mode}"`)).join('')}</div>
    <div class="project-fields">${fields}</div>${projectForm.error ? `<p class="error" role="alert">${projectForm.error}</p>` : ''}
    ${button(submit[mode], '', 'blue lg fill')}</form>`);
}

function newProject() {
  const { root } = activeHost();
  projectForm = { mode: 'existing', kind: 'git', existingPath: root, displayName: '', name: '', parentPath: root, cloneUrl: '', destination: root, folderName: '', error: '' };
  showProjectSheet();
}

function projectPathKey() {
  return { existing: 'existingPath', create: 'parentPath', clone: 'destination' }[projectForm.mode];
}

function submitProject() {
  const form = projectForm;
  const workspace = getWorkspace();
  const root = form[projectPathKey()].trim();
  const nameFromUrl = /[/:]([^/:?#]+?)(?:\.git)?\/?$/.exec(form.cloneUrl.trim())?.[1];
  const name = form.mode === 'existing' ? form.displayName.trim() || baseName(root)
    : form.mode === 'create' ? form.name.trim() : form.folderName.trim() || nameFromUrl;
  if (!root || !name || (form.mode === 'clone' && !nameFromUrl)) form.error = '请填写完整的项目与目录信息';
  else if (form.mode === 'existing' && !hostDirectories().has(root)) form.error = '找不到该主机目录';
  else if (form.mode !== 'existing' && /[/\\]/.test(name)) form.error = '目录名称不能包含路径分隔符';
  const path = form.mode === 'existing' ? root : joinPath(root, name || '');
  const existingGroup = workspace.groups.find(group => group.path === path);
  if (!form.error && existingGroup && !existingGroup.drawerHidden) form.error = '该目录已添加到工作区';
  if (form.error) {
    showProjectSheet();
    return;
  }
  if (existingGroup) {
    existingGroup.drawerHidden = false;
    if (form.displayName.trim()) existingGroup.drawerName = name;
  } else {
    workspace.groups.unshift({ id: `project-${++sequence}`, name, path, branch: form.mode === 'clone' || form.mode === 'create' && form.kind === 'git' ? 'main' : '', sessions: [] });
  }
  workspace.query = '';
  workspace.filter = 'all';
  closeSheet();
  render();
  toast('项目已添加');
}

function hostDirectories() {
  const host = activeHost();
  const windows = pathSeparator(host.root) === '\\';
  const home = windows ? 'C:\\Users\\demo' : '/Users/demo';
  const osRoot = windows ? 'C:\\' : '/';
  const users = joinPath(osRoot, 'Users');
  const orca = joinPath(home, 'orca');
  const directories = new Map([
    [osRoot, [users]], [users, [home]], [home, [orca]], [orca, [host.root]],
    [host.root, [...demoGroups.map(group => joinPath(host.root, group.name)), joinPath(host.root, 'ui-review')]],
    ['D:\\', ['D:\\Projects']], ['D:\\Projects', []], ['', ['C:\\', 'D:\\']]
  ]);
  for (const child of directories.get(host.root)) directories.set(child, []);
  for (const group of getWorkspace().groups) {
    if (!group.path) continue;
    if (!directories.has(group.path)) directories.set(group.path, []);
    const parent = directoryParent(group.path);
    const children = directories.get(parent);
    if (children && !children.includes(group.path)) children.push(group.path);
  }
  return directories;
}

function directoryParent(path) {
  if (!path || path === '/' || /^[a-z]:\\$/i.test(path)) return '';
  const separator = pathSeparator(path);
  const parent = path.slice(0, path.lastIndexOf(separator));
  if (/^[a-z]:$/i.test(parent)) return `${parent}\\`;
  return parent || '/';
}

function directoryCrumbs(path) {
  if (!path) return [];
  const parents = [path];
  for (let parent = directoryParent(path); parent; parent = directoryParent(parent)) parents.unshift(parent);
  return parents;
}

function startBrowse() {
  directoryBrowser = { path: projectForm[projectPathKey()].trim() || activeHost().root, search: '' };
  showDirectorySheet();
}

function showDirectorySheet() {
  const { path, search } = directoryBrowser;
  const windows = pathSeparator(activeHost().root) === '\\';
  const directoryOk = hostDirectories().has(path);
  const git = getWorkspace().groups.some(group => group.path === path && group.branch);
  const crumbs = directoryCrumbs(path);
  openSheet('directory', `<section class="sheet dir-sheet">
    ${sheetHeader('选择主机目录', '点击文件夹逐级进入，确认后点底部「选择当前目录」', '关闭')}
    <div class="row crumbs" aria-label="当前目录">${crumbs.map((crumb, index) => `${index ? '<span class="muted">›</span>' : ''}${button(baseName(crumb), 'dir-go', 'sm', valueAttribute(crumb))}`).join('') || '<span class="muted">所有盘符</span>'}</div>
    <form id="dir-search-form" class="row"><input id="dir-search" class="input grow" value="${escapeHtml(search)}" aria-label="搜索当前目录文件夹或输入路径" placeholder="搜索当前目录文件夹，或输入路径跳转...">
      ${button('跳转', '', 'sm blue-soft', 'id="dir-jump" hidden')}${button('清空', 'dir-clear', 'sm', 'id="dir-clear" hidden')}</form>
    <div class="row dir-toolbar">${button('‹ 上一级', 'dir-go', 'sm', `${valueAttribute(directoryParent(path))}${!path || path === '/' ? ' disabled' : ''}`)}
      ${button('主目录', 'dir-go', 'sm', valueAttribute(windows ? 'C:\\Users\\demo' : '/Users/demo'))}
      ${windows ? button('盘符', 'dir-go', 'sm', valueAttribute('')) : ''}<small id="dir-count" class="grow muted"></small></div>
    <div id="dir-list" class="dir-list scroll"></div>
    <div class="dir-footer"><div class="row"><p class="grow">${escapeHtml(path || '请先点击上方盘符进入子目录')}</p>${git ? '<span class="chip green">Git 仓库</span>' : ''}</div>
      ${button('选择当前目录', 'dir-select', 'blue lg fill', path && directoryOk ? '' : 'disabled')}</div></section>`);
  updateDirectory();
}

function directPath(value) {
  return /^[/~]|^[a-z]:/i.test(value);
}

function updateDirectory() {
  const { path, search } = directoryBrowser;
  const query = search.trim();
  const children = hostDirectories().get(path);
  const selected = (children || []).filter(child => baseName(child).toLowerCase().includes(query.toLowerCase()));
  overlay.querySelector('#dir-count').textContent = query ? `匹配 ${selected.length}/${children?.length ?? 0}` : `共 ${children?.length ?? 0} 项`;
  overlay.querySelector('#dir-jump').hidden = !directPath(query);
  overlay.querySelector('#dir-clear').hidden = !search;
  overlay.querySelector('#dir-list').innerHTML = !children ? '<div class="dir-state"><p class="error">找不到该主机目录</p></div>'
    : !selected.length ? `<div class="dir-state muted"><p>${query ? '没有匹配的文件夹' : '当前目录下没有子文件夹'}</p>${query ? '' : '<small>你可以直接点击下方「选择当前目录」使用此文件夹</small>'}</div>`
      : selected.map(child => `<button type="button" class="dir-row row" data-action="dir-go" ${valueAttribute(child)}>
        ${glyph('folder')}<span class="grow ellipsis">${escapeHtml(baseName(child))}</span>
        ${getWorkspace().groups.some(group => group.path === child && group.branch) ? '<span class="chip green">Git</span>' : ''}<span class="muted">›</span></button>`).join('');
}

function browseTo(path) {
  directoryBrowser = { path, search: '' };
  showDirectorySheet();
}

function showAgentSheet() {
  const { group, agent } = createSession;
  const groupName = group.drawerName || group.name;
  openSheet('agent', `<section class="sheet agent-sheet">${sheetHeader('新建会话', `${groupName} · ${group.branch || groupName}`)}
    <div class="agent-list"><p class="muted">选择 Agent</p>${Object.entries(agents).map(([key, item]) => `<button type="button" class="row agent-option" data-action="agent-choice" ${valueAttribute(key)} aria-pressed="${agent === key}">
      <img class="${key === 'codex' ? 'codex-logo' : ''}" src="${item.icon}" alt=""><span class="grow"><strong>${item.title}</strong><small class="muted">${item.summary}</small></span>${agent === key ? '<span class="info">✓</span>' : ''}</button>`).join('')}</div>
    ${button('开始对话', 'create-session', 'blue xl fill')}</section>`);
}

function addSession() {
  const { group, agent } = createSession;
  const title = agents[agent].title;
  const id = `session-${++sequence}`;
  getWorkspace().sessions[id] = { title, kind: 'chat', agent: title, status: 'idle', preview: '', updated: '刚刚' };
  group.sessions.unshift(id);
  group.collapsed = false;
  navigate({ page: 'chat', hostId: route.hostId, sessionId: id });
}

const icons = {
  camera: '<path d="M8 5l1.5-2h5L16 5h3a2 2 0 012 2v11a2 2 0 01-2 2H5a2 2 0 01-2-2V7a2 2 0 012-2z"/><circle cx="12" cy="12" r="3.5"/>',
  media: '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8" cy="9" r="1.5"/><path d="M3 16l5-4 4 4 4-6 5 6"/>',
  file: '<path d="M8 13l6.5-6.5a2.1 2.1 0 113 3L10 17a3.8 3.8 0 01-5.4-5.4l8-8a5 5 0 017 7l-7.3 7.3"/>',
  more: '<path d="M5 12h.01m7 0h.01m7 0h.01" stroke-width="3"/>',
  folder: '<path d="M3 7a2 2 0 012-2h5l2 2h7a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2z"/>',
  voice: '<circle cx="6.5" cy="12" r="1.35" fill="currentColor" stroke="none"/><path d="M10.2 9.2a4.1 4.1 0 010 5.6"/><path d="M13.6 6.4a8 8 0 010 11.2"/>',
  keyboard: '<circle cx="6" cy="7.5" r="1.15" fill="currentColor" stroke="none"/><circle cx="10" cy="7.5" r="1.15" fill="currentColor" stroke="none"/><circle cx="14" cy="7.5" r="1.15" fill="currentColor" stroke="none"/><circle cx="18" cy="7.5" r="1.15" fill="currentColor" stroke="none"/><circle cx="6" cy="12" r="1.15" fill="currentColor" stroke="none"/><circle cx="10" cy="12" r="1.15" fill="currentColor" stroke="none"/><circle cx="14" cy="12" r="1.15" fill="currentColor" stroke="none"/><circle cx="18" cy="12" r="1.15" fill="currentColor" stroke="none"/><path d="M6 16.5h12" stroke-width="2.1"/>',
  bolt: '<path d="M13 2.8L5.8 13h5.4L10.3 21.2 18.2 11h-5.4L13 2.8z"/>',
  chevron: '<path d="M6.5 9.5L12 15l5.5-5.5"/>',
  'arrow-down': '<path d="M12 5v14m-5-5 5 5 5-5"/>',
  expand: '<path d="M14 5h5v5m0-5-5 5M10 19H5v-5m0 5 5-5"/>',
  close: '<path d="m6 6 12 12M18 6 6 18"/>',
  plus: '<path d="M12 5v14M5 12h14" stroke-width="1.9"/>',
  send: '<path d="M12 4.5l6.8 14.5-6.8-3.4L5.2 19 12 4.5z" fill="currentColor" stroke="none"/>',
  stop: '<rect x="7" y="7" width="10" height="10" rx="2" fill="currentColor" stroke="none"/>'
};

function glyph(name, cls = '') {
  return `<svg${cls ? ` class="${cls}"` : ''} viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${icons[name]}</svg>`;
}

const EFFORT_LABELS = {
  minimal: 'Minimal',
  min: 'Minimal',
  low: 'Low',
  medium: 'Medium',
  med: 'Medium',
  high: 'High',
  xhigh: 'XHigh',
  extra_high: 'XHigh',
  'extra-high': 'XHigh',
  max: 'Max',
  ultra: 'Ultra',
  default: 'Default',
  auto: 'Auto',
  off: 'Off',
  none: 'None'
};

function effortDisplayLabel(value) {
  if (!value) return '';
  const key = String(value).trim().toLowerCase();
  return Object.hasOwn(EFFORT_LABELS, key) ? EFFORT_LABELS[key] : String(value).trim();
}

function modelEffortsOf(model) {
  return Array.isArray(model?.efforts) ? model.efforts : [];
}

function resolveEffortForModel(model, preferred) {
  const efforts = modelEffortsOf(model);
  if (efforts.length === 0) return '';
  if (preferred && efforts.includes(preferred)) return preferred;
  return model.defaultEffort && efforts.includes(model.defaultEffort) ? model.defaultEffort : efforts[0];
}

function modelsForCurrentChat() {
  const review = params.get('modelReview');
  if (Object.hasOwn(demoModelPickerReview, review)) return demoModelPickerReview[review];
  const session = getWorkspace().sessions[route.sessionId];
  const key = sessionAgentKey(session.agent);
  return { agentTitle: agents[key]?.title || session.agent, models: demoModelsByAgent[key] || demoModelsByAgent.dsh };
}

function showModelSheet() {
  const chat = getConversation();
  const { agentTitle, models } = modelsForCurrentChat();
  const activeModel = models.find(item => item.id === chat.modelId);
  const efforts = modelEffortsOf(activeModel);
  const hasEfforts = !modelSheetLoading && params.get('scenario') !== 'model-empty' && efforts.length > 0;
  const activeEffort = hasEfforts ? resolveEffortForModel(activeModel, chat.modelEffort) : '';
  if (hasEfforts && chat.modelEffort !== activeEffort) chat.modelEffort = activeEffort;
  let effortBlock = '';
  if (hasEfforts) {
    const activeIdx = Math.max(0, efforts.indexOf(activeEffort));
    const maxIdx = Math.max(1, efforts.length - 1);
    const ratio = efforts.length > 1 ? activeIdx / maxIdx : 1;
    const thumbLeft = `calc(10px + (100% - 20px) * ${ratio})`;
    const fillWidth = `calc(20px + (100% - 20px) * ${ratio})`;
    const tier = ratio >= 0.9 ? 'max' : (ratio >= 0.6 ? 'high' : 'normal');
    const statusText = modelSheetBusy ? '切换中…' : effortDisplayLabel(activeEffort);
    const dots = efforts.map((_, idx) => `<span class="effort-dot${idx < activeIdx ? ' is-passed' : ''}${idx === activeIdx ? ' is-current' : ''}"></span>`).join('');
    const labels = efforts.map(level => {
      const label = effortDisplayLabel(level);
      const active = level === activeEffort;
      return `<button type="button" class="effort-step-btn" data-action="select-effort" ${valueAttribute(level)} aria-pressed="${active}" ${modelSheetBusy ? 'disabled' : ''}>${escapeHtml(label)}</button>`;
    }).join('');
    effortBlock = `<div class="effort-section">
      <div class="effort-section-head"><span class="effort-title-group">${glyph('bolt', 'effort-title-icon')}<span>思考强度</span></span><span class="effort-current-val" data-tier="${tier}">${escapeHtml(statusText)}</span></div>
      <div class="effort-slider-wrap">
        <div class="effort-track-box">
          <div class="effort-track-bg">
            <div class="effort-track-fill" style="width:${fillWidth}"></div>
            <div class="effort-dots">${dots}</div>
          </div>
          <div class="effort-thumb" style="left:${thumbLeft}"></div>
          <input type="range" class="effort-range" min="0" max="${efforts.length - 1}" step="1" value="${activeIdx}"
            data-effort-range aria-label="思考强度" ${modelSheetBusy ? 'disabled' : ''}>
        </div>
        <div class="effort-labels" style="grid-template-columns:repeat(${efforts.length},minmax(0,1fr))">${labels}</div>
      </div></div>`;
  }
  let list;
  if (modelSheetLoading) {
    list = loading('正在读取可用模型…');
    setTimeout(() => {
      modelSheetLoading = false;
      if (overlay.open && sheet === 'models') showModelSheet();
    }, 800);
  } else if (params.get('scenario') === 'model-empty') {
    list = '<p class="muted" style="padding:12px 0;text-align:center">当前 Agent 暂未上报可选模型，将使用桌面端默认配置。</p>';
  } else {
    list = `<div class="model-list" role="group" aria-label="可用模型">${models.map(item => `<button type="button" class="model-option" data-action="select-model" ${valueAttribute(item.id)} aria-label="${escapeHtml(item.label)}" aria-pressed="${chat.modelId === item.id}" ${modelSheetBusy ? 'disabled' : ''}>
      <span class="grow">${escapeHtml(item.label)}</span>
      ${chat.modelId === item.id ? '<span class="model-current" aria-hidden="true">✓</span>' : ''}</button>`).join('')}</div>`;
  }
  const sheetTitle = '模型';
  const effortSuffix = hasEfforts && activeEffort ? ` · 思考 ${effortDisplayLabel(activeEffort)}` : '';
  openSheet('models', `<section class="sheet session-sheet"><div class="sheet-handle" aria-hidden="true"></div>
    ${sheetHeader(sheetTitle, `${agentTitle} · 当前使用 ${chat.modelLabel}${effortSuffix}`, '')}${effortBlock}${list}</section>`);
  if (modelSheetBusy) {
    const dismissBtn = overlay.querySelector('header [data-action="dismiss"]');
    if (dismissBtn) dismissBtn.disabled = true;
  }
}

function selectChatModel(modelId) {
  if (modelSheetBusy) return;
  const target = route;
  const chat = getConversation();
  const { models } = modelsForCurrentChat();
  const chosen = models.find(item => item.id === modelId);
  if (!chosen) return;
  const nextEfforts = modelEffortsOf(chosen);
  if (chosen.id === chat.modelId) {
    if (nextEfforts.length === 0) closeSheet();
    return;
  }
  modelSheetBusy = true;
  chat.modelLoading = true;
  showModelSheet();
  setTimeout(() => {
    modelSheetBusy = false;
    chat.modelLoading = false;
    if (params.get('scenario') === 'model-error') {
      if (overlay.open && sheet === 'models') showModelSheet();
      toast('切换模型失败：桌面主机暂时无法处理请求');
      if (chatIsOpen(target)) render({ keep: true });
      return;
    }
    const prevEffort = chat.modelEffort;
    const nextEffort = resolveEffortForModel(chosen, prevEffort);
    chat.modelId = chosen.id;
    chat.modelLabel = chosen.label;
    chat.modelEffort = nextEffort;
    if (nextEfforts.length > 0) {
      if (overlay.open && sheet === 'models') showModelSheet();
      if (chatIsOpen(target)) render({ keep: true });
      const adjusted = prevEffort && nextEffort && prevEffort !== nextEffort
        ? `（思考强度已调整为 ${effortDisplayLabel(nextEffort)}）`
        : '';
      toast(`已切换模型：${chosen.label}${adjusted}`);
    } else {
      closeSheet();
      if (chatIsOpen(target)) render({ keep: true });
      toast(`已切换模型：${chosen.label}`);
    }
  }, 320);
}

function selectChatEffort(effort) {
  if (modelSheetBusy) return;
  const target = route;
  const chat = getConversation();
  const { models } = modelsForCurrentChat();
  const activeModel = models.find(item => item.id === chat.modelId);
  const efforts = modelEffortsOf(activeModel);
  if (!efforts.includes(effort)) return;
  if (effort === chat.modelEffort) {
    closeSheet();
    return;
  }
  modelSheetBusy = true;
  chat.modelLoading = true;
  showModelSheet();
  setTimeout(() => {
    modelSheetBusy = false;
    chat.modelLoading = false;
    if (params.get('scenario') === 'effort-error') {
      if (overlay.open && sheet === 'models') showModelSheet();
      toast('切换思考强度失败：桌面主机暂时无法处理请求');
      if (chatIsOpen(target)) render({ keep: true });
      return;
    }
    chat.modelEffort = effort;
    closeSheet();
    if (chatIsOpen(target)) render({ keep: true });
    toast(`已切换思考强度：${effortDisplayLabel(effort)}`);
  }, 260);
}

function openVoicePermissionModal() {
  openSheet('voice-permission', `<section class="permission-modal">
    <h2 id="overlay-title">允许 ${appName} 使用麦克风进行系统语音识别？</h2>
    <p class="muted">将调用华为鸿蒙系统语音能力（Core Speech Kit）把语音转为文字，不在本地保留录音文件。</p>
    <div class="choice-row">${button('不允许', 'resolve-voice-permission', 'md', valueAttribute('deny'))}
    ${button('允许', 'resolve-voice-permission', 'blue md', valueAttribute('allow'))}</div></section>`);
}

function startVoiceHold(pointerId, startY) {
  const chat = getConversation();
  if (chat.phase !== 'ready' || chat.sending || overlay.open) return;
  if (!voiceGranted) {
    openVoicePermissionModal();
    return;
  }
  const fullText = params.get('voice') === 'empty' ? '' : demoVoiceSnippets[voiceSeq++ % demoVoiceSnippets.length];
  let step = 0;
  const timer = setInterval(() => {
    if (!voicePress?.active) return;
    if (!fullText) return;
    step = Math.min(fullText.length, step + Math.max(3, Math.ceil(fullText.length / 5)));
    voicePress.transcript = fullText.slice(0, step);
    const el = app.querySelector('.voice-transcript');
    if (el) el.textContent = voicePress.transcript;
  }, 240);
  voicePress = { active: true, pointerId, startY, cancelling: false, transcript: '', fullText, timer };
  render({ keep: true });
}

function updateVoiceHold(event) {
  if (!voicePress?.active || voicePress.pointerId !== event.pointerId) return;
  const nextCancel = voicePress.startY - event.clientY > 56;
  if (nextCancel !== voicePress.cancelling) {
    voicePress.cancelling = nextCancel;
    render({ keep: true });
  }
}

function finishVoiceHold(event, aborted = false) {
  if (!voicePress?.active || (event && voicePress.pointerId !== event.pointerId)) return;
  clearInterval(voicePress.timer);
  const { cancelling, transcript, fullText } = voicePress;
  voicePress = undefined;
  if (aborted || cancelling) {
    render({ keep: true });
    if (cancelling) toast('已取消语音发送');
    return;
  }
  const finalText = (transcript || fullText).trim();
  if (!finalText) {
    render({ keep: true });
    toast('未识别到语音内容，请按住说话重试');
    return;
  }
  const chat = getConversation();
  chat.draft = finalText;
  submitMessage();
}

function showAttachments() {
  openSheet('attachments', `<section class="sheet attach-sheet"><h2 id="overlay-title" hidden>添加附件</h2>
    ${Object.entries({ camera: '拍照', media: '照片 / 视频', file: '添加文件' }).map(([key, label]) => `<button type="button" class="attach-tile" data-action="pick-attachment" ${valueAttribute(key)}>${glyph(key)}${label}</button>`).join('')}</section>`);
}

function showCamera() {
  openSheet('camera', `<section class="sheet camera-sheet">${sheetHeader('拍照', '', '关闭')}
    <img class="camera-view" src="${sampleImage.url}" alt="相机示例画面">${button('拍摄', 'capture', 'primary lg fill')}</section>`);
}

function enqueueAttachment(attachment) {
  const item = { ...attachment, id: `attachment-${++sequence}` };
  attachmentsById.set(item.id, item);
  getConversation().pending.push(item);
}

function formatSize(bytes) {
  return bytes < 1024 ? `${bytes} B` : bytes < 1024 ** 2 ? `${(bytes / 1024).toFixed(1)} KB` : `${(bytes / 1024 ** 2).toFixed(1)} MB`;
}

function handleFiles(event) {
  if (route.page !== 'chat') return;
  for (const file of event.target.files) {
    const kind = file.type.startsWith('image/') ? 'image' : 'file';
    enqueueAttachment({ name: file.name, kind, size: formatSize(file.size), url: kind === 'image' ? URL.createObjectURL(file) : '', localFile: kind === 'file' ? file : null });
  }
  event.target.value = '';
  render({ keep: true });
}

let lightboxState = { attachment: null, menuOpen: false, saving: false, openedAt: 0 };
let lightboxPress;

function renderLightboxActionSheetMarkup() {
  const { attachment, menuOpen, saving } = lightboxState;
  if (!attachment || !menuOpen) return '';
  const name = escapeHtml(attachment.name || '图片');
  const sizeText = escapeHtml(attachment.size || '152.6 KB');
  const saveLabel = saving ? '正在保存到相册…' : '保存到相册';
  const saveIcon = saving
    ? '<span class="lightbox-spinner" aria-hidden="true"></span>'
    : '<svg class="lightbox-save-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3v12"/><path d="m7 10 5 5 5-5"/><path d="M5 20h14"/></svg>';
  const fileBadgeIcon = '<svg class="lightbox-file-badge" viewBox="0 0 36 36" fill="none" aria-hidden="true"><path d="M8 5a3 3 0 0 1 3-3h10.5L30 10.5V31a3 3 0 0 1-3 3H11a3 3 0 0 1-3-3V5Z" fill="#2B8CFF"/><path d="M21.5 2v6.5a2 2 0 0 0 2 2H30" fill="#77B6FF"/><circle cx="15" cy="15.5" r="2.2" fill="#fff"/><path d="M11.5 27.5 16.5 21l3.6 4.2 2.4-2.8 3.8 5.1H11.5Z" fill="#fff"/></svg>';
  return `<div class="lightbox-sheet-scrim" data-action="lightbox-close-menu"></div>
    <section class="lightbox-action-sheet" role="menu" aria-label="更多操作">
      <div class="lightbox-action-card">
        <header class="lightbox-action-header">
          <span class="lightbox-action-heading">更多操作</span>
          <button type="button" class="lightbox-action-close" data-action="lightbox-close-menu" aria-label="关闭" ${saving ? 'disabled' : ''}>
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M18 6 6 18M6 6l12 12"/></svg>
          </button>
        </header>
        <div class="lightbox-file-info">
          ${fileBadgeIcon}
          <div class="lightbox-file-meta">
            <div class="lightbox-file-name ellipsis">${name}</div>
            <div class="lightbox-file-size">${sizeText}</div>
          </div>
        </div>
        <div class="lightbox-action-group">
          <button type="button" class="lightbox-action-btn is-primary" role="menuitem" data-action="lightbox-save-gallery" ${saving ? 'disabled' : ''}>
            ${saveIcon}<span>${saveLabel}</span>
          </button>
        </div>
      </div>
    </section>`;
}

function updateLightboxActionSheet() {
  const root = overlay.querySelector('.lightbox');
  const slot = overlay.querySelector('#lightbox-menu-slot');
  if (!root || !slot) {
    renderLightboxSheet();
    return;
  }
  root.classList.toggle('has-menu', lightboxState.menuOpen);
  slot.innerHTML = renderLightboxActionSheetMarkup();
}

function renderLightboxSheet() {
  const { attachment, menuOpen } = lightboxState;
  if (!attachment) return;
  const name = escapeHtml(attachment.name || '图片');
  openSheet('image', `<div class="lightbox${menuOpen ? ' has-menu' : ''}">
    <h2 id="overlay-title" hidden>图片预览</h2>
    <header class="lightbox-topbar">
      <span class="lightbox-title ellipsis">${name}</span>
      ${button('✕', 'dismiss', 'icon round lightbox-close', 'aria-label="关闭图片预览"')}
    </header>
    <div class="lightbox-stage" data-action="lightbox-stage-tap">
      <img class="lightbox-image" src="${escapeHtml(attachment.url)}" alt="${name}" draggable="false">
    </div>
    <div id="lightbox-menu-slot">${renderLightboxActionSheetMarkup()}</div>
  </div>`);
}

function openLightboxMenu() {
  if (sheet !== 'image' || !lightboxState.attachment || lightboxState.menuOpen) return;
  lightboxState.menuOpen = true;
  lightboxState.saving = false;
  lightboxState.openedAt = Date.now();
  updateLightboxActionSheet();
}

function closeLightboxMenu() {
  if (sheet !== 'image' || !lightboxState.menuOpen || lightboxState.saving) return;
  if (Date.now() - lightboxState.openedAt < 350) return;
  lightboxState.menuOpen = false;
  updateLightboxActionSheet();
}

function saveLightboxImageToGallery() {
  if (sheet !== 'image' || !lightboxState.attachment || lightboxState.saving) return;
  const targetAttachment = lightboxState.attachment;
  lightboxState.saving = true;
  updateLightboxActionSheet();
  setTimeout(() => {
    if (sheet !== 'image' || lightboxState.attachment !== targetAttachment) return;
    lightboxState.saving = false;
    if (params.get('saveGallery') === 'fail') {
      updateLightboxActionSheet();
      announce('保存失败：未获得相册写入权限，请重试');
      return;
    }
    lightboxState.menuOpen = false;
    updateLightboxActionSheet();
    announce('已保存到相册');
  }, 460);
}

async function openAttachment(id) {
  const attachment = attachmentsById.get(id);
  if (attachment.kind === 'image') {
    lightboxState = { attachment, menuOpen: false, saving: false, openedAt: 0 };
    renderLightboxSheet();
  } else if (attachment.fileId) actions['open-file'](attachment.fileId);
  else if (attachment.localFile) {
    const target = route;
    const file = attachment.localFile;
    const preview = { name: file.name, path: file.name, kind: 'error', error: '此格式无法在原型中预览' };
    if (file.type.startsWith('text/') || /\.(md|txt|json|ets|js|css|html|log|csv|xml|yaml|svg)$/i.test(file.name)) {
      const limit = 128 * 1024;
      try {
        preview.source = await file.slice(0, limit).text();
        preview.kind = 'code';
        preview.truncated = file.size > limit;
      } catch { preview.error = '读取本地文件失败'; }
    }
    if (chatIsOpen(target)) {
      attachment.fileId = `local-${id}`;
      demoFiles[attachment.fileId] = preview;
      actions['open-file'](attachment.fileId);
    }
  }
}

const views = { hosts: renderHosts, pair: renderPair, settings: renderSettings, usage: renderAgentUsage, workspace: renderWorkspace, chat: renderChat, preview: renderFilePreview };

const actions = {
  back: goBack,
  dismiss: dismissSheet,
  settings: () => navigate({ page: 'settings' }),
  'open-usage': () => {
    navigate({ page: 'usage' });
    if (usagePhase === 'loading') refreshAgentUsage();
  },
  'refresh-usage': refreshAgentUsage,
  'switch-usage-account': switchUsageAccount,
  'set-usage-mode': mode => {
    if ((mode !== 'remaining' && mode !== 'used') || usageDisplayMode === mode) return;
    usageDisplayMode = mode;
    try { localStorage.setItem(USAGE_DISPLAY_MODE_KEY, mode); } catch {}
    if (route.page === 'usage') render({ keep: true });
  },
  pair: () => navigate({ page: 'pair' }),
  host: id => {
    if (Date.now() < ignoreHostClickUntil) return;
    if (swipeOpen) {
      swipeOpen = '';
      render({ keep: true });
      return;
    }
    navigate({ page: 'workspace', hostId: id });
  },
  'delete-host': id => {
    hosts.splice(hosts.findIndex(host => host.id === id), 1);
    swipeOpen = '';
    render({ keep: true });
  },
  theme: value => { setTheme(value); render({ keep: true }); },
  'task-notifications': toggleTaskNotifications,
  'background-keep-alive': toggleBackgroundKeepAlive,
  'smart-grip': toggleSmartGrip,
  'authorize-notifications': () => requestNotificationPermission('authorize'),
  'test-notification': () => requestNotificationPermission('test'),
  'resolve-notification-permission': value => resolveNotificationPermission(value === 'allow'),
  'dismiss-notification-banner': dismissNotificationBanner,
  'clear-cache': () => { cacheStatus = '已清除本地图片与临时文件缓存'; render({ keep: true }); },
  scan: () => {
    openSheet('scan', `<section class="sheet">${sheetHeader('扫码配对 (真机)', '相机与扫码流程以原型示例演示', '关闭')}
      ${button('填入示例配对码', 'scan-example', 'primary lg fill')}</section>`);
  },
  'scan-example': () => {
    pair.code = 'orca://pair?code=ORCA-DEMO';
    pair.error = '';
    pair.logs.push('[09:41:02] 扫码成功，已填入配对码');
    closeSheet();
    render({ keep: true });
  },
  paste: async () => {
    const attempt = pair;
    try {
      const text = await navigator.clipboard.readText();
      if (route.page !== 'pair' || attempt !== pair) return;
      if (!text.trim()) { toast('剪贴板没有文本'); return; }
      pair.code = text.trim();
      pair.error = '';
      pair.logs.push('[09:41:02] 已从剪贴板读取配对码');
      render({ keep: true });
    } catch {
      if (route.page === 'pair' && attempt === pair) {
        app.querySelector('#pair-code').focus();
        toast('请直接粘贴配对码');
      }
    }
  },
  'refresh-workspace': refreshWorkspace,
  'connection-logs': () => { const workspace = getWorkspace(); workspace.logs = !workspace.logs; render(); },
  filter: mode => {
    const workspace = getWorkspace();
    workspace.filter = mode;
    app.querySelector('#workspace-filters').innerHTML = renderFilters(workspace);
    app.querySelector('#workspaces').innerHTML = renderGroups(workspace);
    app.querySelector(`[data-action="filter"][data-value="${mode}"]`).focus({ preventScroll: true });
  },
  'toggle-group': id => {
    const workspace = getWorkspace();
    const group = workspace.groups.find(item => item.id === id);
    group.collapsed = !group.collapsed;
    app.querySelector('#workspaces').innerHTML = renderGroups(workspace);
    app.querySelector(`[data-action="toggle-group"][data-value="${id}"]`).focus({ preventScroll: true });
  },
  'open-session': id => {
    getWorkspace().sessions[id].unread = false;
    navigate({ page: 'chat', hostId: route.hostId, sessionId: id });
  },
  'rename-session': showSessionRename,
  'mark-session-unread': markSessionUnread,
  'mark-all-read': markAllSessionsRead,
  'delete-session': showSessionDelete,
  'confirm-delete-session': () => changeSession('delete', showSessionDelete),
  'add-project': newProject,
  'project-mode': mode => { projectForm.mode = mode; projectForm.error = ''; showProjectSheet(); },
  'project-kind': kind => { projectForm.kind = kind; showProjectSheet(); },
  browse: startBrowse,
  'dir-go': browseTo,
  'dir-clear': () => {
    directoryBrowser.search = '';
    const search = overlay.querySelector('#dir-search');
    search.value = '';
    search.focus();
    updateDirectory();
  },
  'dir-select': () => {
    projectForm[projectPathKey()] = directoryBrowser.path;
    projectForm.error = '';
    showProjectSheet();
  },
  'new-session': id => {
    createSession = { group: getWorkspace().groups.find(group => group.id === id), agent: 'dsh' };
    showAgentSheet();
  },
  'agent-choice': agent => { createSession.agent = agent; showAgentSheet(); },
  'create-session': addSession,
  'retry-chat': retryChat,
  'jump-chat-bottom': jumpToChatBottom,
  older: loadOlder,
  'terminal-mode': () => {
    const chat = getConversation();
    const key = `${routePath()}/${chat.raw}`;
    terminalScroll.set(key, app.querySelector('[data-scroll]')?.scrollTop);
    chat.raw = !chat.raw;
    render({ bottom: true });
    const saved = terminalScroll.get(`${routePath()}/${chat.raw}`);
    if (saved !== undefined && app.querySelector('[data-scroll]')) app.querySelector('[data-scroll]').scrollTop = saved;
  },
  'terminal-key': key => {
    terminalMessage(getConversation(), terminalActions[key][1]);
    render({ bottom: true });
    if (key === 'refresh') toast('已同步最新终端内容');
  },
  'copy-message': (_value, element) => copyText(element.closest('.assistant').querySelector('.markdown').innerText),
  'copy-code': (_value, element) => copyText(element.closest('.code-block').querySelector('pre').innerText, '代码已复制'),
  approval: value => { getConversation().approval = value; render({ keep: true }); },
  'question-option': value => {
    const chat = getConversation();
    const [question, answer] = value.split(':');
    if (question === 'single') chat.singleAnswer = answer;
    else if (question === 'pages') {
      const options = chat.answers.pages;
      chat.answers.pages = options.includes(answer) ? options.filter(option => option !== answer) : [...options, answer];
    } else {
      chat.answers.pace = answer;
      chat.answers.other = '';
    }
    render({ keep: true });
    app.querySelector(`[data-action="question-option"][data-value="${value}"]`)?.focus({ preventScroll: true });
  },
  attachments: showAttachments,
  'toggle-voice-mode': () => {
    voiceMode = !voiceMode;
    render({ keep: true });
    if (!voiceMode) app.querySelector('#chat-input')?.focus({ preventScroll: true });
  },
  'open-models': showModelSheet,
  'select-model': selectChatModel,
  'select-effort': selectChatEffort,
  'resolve-voice-permission': value => {
    const allowed = value === 'allow';
    voiceGranted = allowed;
    closeSheet();
    toast(allowed ? '已授权麦克风，请按住说话开始语音输入' : `未获得麦克风权限，请在系统设置中允许 ${appName} 使用麦克风`);
  },
  'pick-attachment': kind => {
    if (kind === 'camera') showCamera();
    else {
      closeSheet();
      document.getElementById(kind === 'media' ? 'media-picker' : 'file-picker').click();
    }
  },
  capture: () => {
    enqueueAttachment(sampleImage);
    closeSheet();
    render({ keep: true });
  },
  'remove-attachment': id => {
    const chat = getConversation();
    const item = attachmentsById.get(id);
    if (item.url?.startsWith('blob:')) URL.revokeObjectURL(item.url);
    attachmentsById.delete(id);
    chat.pending = chat.pending.filter(file => file.id !== id);
    render({ keep: true });
  },
  'open-attachment': openAttachment,
  'lightbox-stage-tap': () => {
    if (lightboxState.menuOpen) closeLightboxMenu();
    else dismissSheet();
  },
  'lightbox-close-menu': closeLightboxMenu,
  'lightbox-save-gallery': saveLightboxImageToGallery,
  'open-file': fileId => {
    if (documentPreviewIds.includes(fileId) || videoPreviewIds.includes(fileId)) {
      clearTimeout(toastTimer);
      toastRegion.textContent = '';
    }
    navigate({ page: 'preview', hostId: route.hostId, sessionId: route.sessionId, fileId });
    if (documentPreviewIds.includes(fileId) && fileDownloadScenario === 'demo') retryDocumentPreview();
    if (videoPreviewIds.includes(fileId) && videoReviewScenario === 'demo') startVideoDownload(fileId);
  },
  'video-actions': openVideoActions,
  'video-save-gallery': saveVideoToGallery,
  'video-system-preview': () => {
    if (overlay.open) closeSheet();
    toast('已拉起系统视频预览');
  },
  'video-retry': () => startVideoDownload(route.fileId, true),
  'video-toggle-chrome': () => {
    if (videoView.phase !== 'ready') return;
    videoView.chromeVisible = !videoView.chromeVisible;
    render();
  },
  'video-toggle-play': () => {
    if (videoView.phase !== 'ready') return;
    const file = demoFiles[videoView.fileId];
    if (!videoView.playing && file && videoView.currentTime >= file.durationSec) {
      videoView.currentTime = 0;
    }
    videoView.playing = !videoView.playing;
    if (videoView.playing) ensureVideoPlaybackLoop();
    else stopVideoTimers();
    render();
  },
  'video-toggle-mute': () => {
    videoView.muted = !videoView.muted;
    toast(videoView.muted ? '已静音' : '已开启声音');
    render();
  },
  'video-cycle-rate': () => {
    const idx = videoPlaybackRates.indexOf(videoView.rate);
    videoView.rate = videoPlaybackRates[(idx + 1) % videoPlaybackRates.length];
    toast(`倍速 ${videoView.rate}x`);
    render();
  },
  'video-toggle-landscape': () => {
    videoView.landscape = !videoView.landscape;
    render();
  },
  'workbook-sheet': selectWorkbookSheet,
  'document-retry': retryDocumentPreview,
  'document-actions': openDocumentActions,
  'download-original': downloadOriginal,
  'download-confirm': () => {
    const error = overlay.querySelector('#download-error');
    if ((fileDownloadScenario === 'save-error' || videoReviewScenario === 'save-error') && error.hidden) {
      error.hidden = false;
      return;
    }
    const folder = overlay.querySelector('[name="download-folder"]:checked').value;
    closeSheet();
    toast(`已保存到「${folder}」`);
  },
  'retry-inline-svg': key => {
    if (!Object.hasOwn(inlineSvgStates, key)) return;
    inlineSvgStates[key] = 'loading';
    render({ keep: true });
    setTimeout(() => {
      inlineSvgStates[key] = 'ready';
      if (route.page === 'chat' && route.sessionId === 'svg-demo') render({ keep: true });
    }, 520);
  },
  'preview-source': () => { previewState.source = !previewState.source; render(); },
  'preview-wrap': () => { previewState.wrap = !previewState.wrap; render({ keep: true }); },
  'preview-line': scrollToLine,
  'preview-retry': retryFile,
  'preview-copy': () => copyText(demoFiles[route.fileId].source, '文件内容已复制'),
  'preview-path': () => copyText(demoFiles[route.fileId].path, '路径已复制')
};

document.addEventListener('input', event => {
  const seek = event.target.closest?.('[data-video-seek]');
  if (seek) {
    videoView.currentTime = Number(seek.value) || 0;
    syncVideoDom();
    return;
  }
  const range = event.target.closest?.('[data-effort-range]');
  if (!range || modelSheetBusy) return;
  const { models } = modelsForCurrentChat();
  const chat = getConversation();
  const activeModel = models.find(item => item.id === chat.modelId);
  const efforts = modelEffortsOf(activeModel);
  const idx = Math.max(0, Math.min(efforts.length - 1, Number(range.value) || 0));
  const ratio = efforts.length > 1 ? idx / (efforts.length - 1) : 1;
  const tier = ratio >= 0.9 ? 'max' : (ratio >= 0.6 ? 'high' : 'normal');
  const wrap = range.closest('.effort-section');
  if (!wrap) return;
  const fill = wrap.querySelector('.effort-track-fill');
  const thumb = wrap.querySelector('.effort-thumb');
  const cur = wrap.querySelector('.effort-current-val');
  if (fill) fill.style.width = `calc(20px + (100% - 20px) * ${ratio})`;
  if (thumb) thumb.style.left = `calc(10px + (100% - 20px) * ${ratio})`;
  if (cur && efforts[idx]) {
    cur.textContent = effortDisplayLabel(efforts[idx]);
    cur.dataset.tier = tier;
  }
  wrap.querySelectorAll('.effort-dot').forEach((dot, dIdx) => {
    dot.classList.toggle('is-passed', dIdx < idx);
    dot.classList.toggle('is-current', dIdx === idx);
  });
  wrap.querySelectorAll('.effort-step-btn').forEach((btn, bIdx) => btn.setAttribute('aria-pressed', String(bIdx === idx)));
});

document.addEventListener('change', event => {
  const range = event.target.closest?.('[data-effort-range]');
  if (!range || modelSheetBusy) return;
  const { models } = modelsForCurrentChat();
  const chat = getConversation();
  const activeModel = models.find(item => item.id === chat.modelId);
  const efforts = modelEffortsOf(activeModel);
  const idx = Math.max(0, Math.min(efforts.length - 1, Number(range.value) || 0));
  if (efforts[idx]) selectChatEffort(efforts[idx]);
});

document.addEventListener('click', event => {
  const target = event.target.closest('[data-action]');
  if (!target || target.disabled || (target.matches('a') && (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey))) return;
  event.preventDefault();
  actions[target.dataset.action]?.(target.dataset.value, target);
});

document.addEventListener('click', event => {
  if (!suppressLongPressClick) return;
  suppressLongPressClick = false;
  event.preventDefault();
  event.stopPropagation();
}, true);

document.addEventListener('submit', event => {
  event.preventDefault();
  switch (event.target.id) {
    case 'pair-form': submitPair(); break;
    case 'project-form': submitProject(); break;
    case 'session-rename-form': changeSession('rename', showSessionRename); break;
    case 'composer-form': submitMessage(); break;
    case 'async-question-form': submitAsyncQuestion(event.target); break;
    case 'question-form': {
      const chat = getConversation();
      if (countAnswers(chat) === 2) { chat.questionDone = true; render({ keep: true }); }
      break;
    }
    case 'dir-search-form': {
      const query = directoryBrowser.search.trim();
      if (directPath(query)) {
        const windows = pathSeparator(activeHost().root) === '\\';
        const home = windows ? 'C:\\Users\\demo' : '/Users/demo';
        const path = query.replace(/^~(?=[/\\]|$)/, home);
        const normalized = windows ? path.replaceAll('/', '\\') : path;
        browseTo(normalized === '/' || /^[a-z]:\\$/i.test(normalized) ? normalized : normalized.replace(/[\\/]+$/, ''));
      }
      break;
    }
  }
});

document.addEventListener('input', event => {
  const { id, value, dataset } = event.target;
  if (event.target.form?.id === 'async-question-form') inputAsyncQuestion(event.target.form);
  if (dataset.projectField) { projectForm[dataset.projectField] = value; projectForm.error = ''; }
  switch (id) {
    case 'pair-code':
      pair.code = value;
      app.querySelector('#pair-submit').disabled = pair.busy || !pair.code.trim();
      break;
    case 'pair-endpoint': pair.endpoint = value; break;
    case 'session-name':
      sessionAction.name = value;
      overlay.querySelector('#session-rename-confirm').disabled = !value.trim();
      break;
    case 'workspace-search': {
      const workspace = getWorkspace();
      workspace.query = value;
      app.querySelector('#workspaces').innerHTML = renderGroups(workspace);
      app.querySelector('#workspaces').scrollTop = 0;
      break;
    }
    case 'dir-search': directoryBrowser.search = value; updateDirectory(); break;
    case 'chat-input': getConversation().draft = value; updateComposer(); break;
    case 'question-other': {
      const chat = getConversation();
      chat.answers.other = value;
      if (value.trim()) {
        chat.answers.pace = '';
        app.querySelectorAll('[data-value^="pace:"]').forEach(option => option.setAttribute('aria-pressed', 'false'));
      }
      const count = countAnswers(chat);
      app.querySelector('#answer-count').textContent = `已选 ${count}/2`;
      const submit = app.querySelector('#submit-answers');
      submit.textContent = `提交回答 (${count}/2)`;
      submit.disabled = count < 2;
      break;
    }
  }
});

overlay.addEventListener('click', event => {
  if (event.target === overlay) dismissSheet();
});
overlay.addEventListener('cancel', event => {
  event.preventDefault();
  if (sheet === 'image' && lightboxState.menuOpen) {
    closeLightboxMenu();
    return;
  }
  dismissSheet();
});
overlay.addEventListener('pointerdown', event => {
  if (sheet !== 'image' || lightboxState.menuOpen) return;
  const stage = event.target.closest('.lightbox-stage');
  if (!stage || event.button !== 0 || !event.isPrimary) return;
  const timer = setTimeout(() => {
    if (sheet !== 'image' || lightboxState.menuOpen) return;
    suppressLongPressClick = true;
    openLightboxMenu();
  }, 450);
  lightboxPress = { timer, id: event.pointerId, x: event.clientX, y: event.clientY };
});
overlay.addEventListener('contextmenu', event => {
  if (sheet !== 'image') return;
  if (event.target.closest('.lightbox-stage')) {
    event.preventDefault();
    openLightboxMenu();
  }
});
app.addEventListener('toggle', event => {
  const key = event.target.dataset.detail;
  if (key) {
    if (event.target.open) openDetails.add(key);
    else openDetails.delete(key);
  }
}, true);
app.addEventListener('pointerdown', event => {
  const voiceHold = event.target.closest('#voice-hold-btn');
  if (voiceHold && !voiceHold.disabled && event.button === 0 && event.isPrimary) {
    event.preventDefault();
    startVoiceHold(event.pointerId, event.clientY);
    return;
  }
  const host = event.target.closest('.host-card');
  if (host && event.button === 0) swipeStart = { x: event.clientX, y: event.clientY, id: host.dataset.value };
  const session = event.target.closest('.session');
  if (!session || event.button !== 0 || !event.isPrimary) return;
  const timer = setTimeout(() => {
    if (!session.isConnected || overlay.open) return;
    suppressLongPressClick = true;
    openSessionActions(session.dataset.value, session);
  }, 500);
  sessionPress = { timer, id: event.pointerId, x: event.clientX, y: event.clientY };
});

function endSessionPress(event) {
  if (sessionPress?.id !== event.pointerId) return;
  clearTimeout(sessionPress.timer);
  sessionPress = undefined;
}

function endLightboxPress(event) {
  if (lightboxPress?.id !== event.pointerId) return;
  clearTimeout(lightboxPress.timer);
  lightboxPress = undefined;
}

document.addEventListener('pointerdown', () => { suppressLongPressClick = false; }, true);
document.addEventListener('keydown', () => { suppressLongPressClick = false; }, true);
document.addEventListener('pointermove', event => {
  updateVoiceHold(event);
  if (sessionPress?.id === event.pointerId && Math.hypot(event.clientX - sessionPress.x, event.clientY - sessionPress.y) > 10) endSessionPress(event);
  if (lightboxPress?.id === event.pointerId && Math.hypot(event.clientX - lightboxPress.x, event.clientY - lightboxPress.y) > 10) endLightboxPress(event);
});
document.addEventListener('pointerup', event => { finishVoiceHold(event, false); endSessionPress(event); endLightboxPress(event); });
document.addEventListener('pointercancel', event => { finishVoiceHold(event, true); endSessionPress(event); endLightboxPress(event); });
app.addEventListener('contextmenu', event => {
  if (event.target.closest('.session') || event.target.closest('#voice-hold-btn')) event.preventDefault();
});

document.addEventListener('pointerup', event => {
  if (!swipeStart) return;
  const dx = event.clientX - swipeStart.x;
  const dy = event.clientY - swipeStart.y;
  if (Math.abs(dx) > 35 && Math.abs(dx) > Math.abs(dy) * 1.25) {
    swipeOpen = dx < 0 ? swipeStart.id : '';
    ignoreHostClickUntil = Date.now() + 250;
    render({ keep: true });
  }
  swipeStart = undefined;
});
document.addEventListener('pointercancel', () => { swipeStart = undefined; });
app.addEventListener('keydown', event => {
  const session = event.target.closest('.session');
  if (session && (event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey))) {
    event.preventDefault();
    openSessionActions(session.dataset.value, session);
    return;
  }
  const host = event.target.closest('.host-card');
  if (!host || !['ArrowLeft', 'ArrowRight', 'Escape'].includes(event.key)) return;
  event.preventDefault();
  swipeOpen = event.key === 'ArrowLeft' ? host.dataset.value : '';
  render({ keep: true });
  app.querySelector(`.host-card[data-value="${host.dataset.value}"]`)?.focus();
});
document.getElementById('media-picker').addEventListener('change', handleFiles);
document.getElementById('file-picker').addEventListener('change', handleFiles);

const preferredTheme = params.get('theme') || savedTheme();
document.documentElement.dataset.theme = preferredTheme === 'light' ? 'light' : 'dark';
window.initOrcaPrototypeV2?.();
window.horca?.init();
history.replaceState({ orcaDepth: 0 }, '', `#${routePath()}`);
render({ restore: true });
if (route.page === 'usage' && usagePhase === 'loading') refreshAgentUsage();
