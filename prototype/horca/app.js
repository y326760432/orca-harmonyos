'use strict';

// Share V2 navigation, model selection, mock transport and message rendering.
const hPaths = {
  scan: 'M8 3H5Q3 3 3 5v3m13-5h3q2 0 2 2v3M3 16v3q0 2 2 2h3m8 0h3q2 0 2-2v-3M2 12h20',
  key: 'M4 5h16q2 0 2 2v10q0 2-2 2H4q-2 0-2-2V7q0-2 2-2ZM6 9h.2M10 9h.2M14 9h.2M18 9h.2M6 12h.2M10 12h.2M14 12h.2M18 12h.2M8 15h8',
  help: 'M9 9a3 3 0 1 1 4.8 2.4Q12 12.5 12 14M12 17.5h.01',
  secure: 'm12 2 8 3v6q0 7-8 11-8-4-8-11V5zM8.5 11.7l2.3 2.3 4.6-4.6',
  right: 'm9 5 7 7-7 7',
  check: 'm5 12 5 5 9-10',
  light: 'M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5',
  dark: 'M21 13a9 9 0 0 1-10-10 9 9 0 1 0 10 10Z',
  phone: 'M7 2.5h10q1.5 0 1.5 1.5v16q0 1.5-1.5 1.5H7q-1.5 0-1.5-1.5V4q0-1.5 1.5-1.5ZM10.5 18.5h3',
  usage: 'M10 3A9 9 0 1 0 21 14H10ZM14 2v8h8a9 9 0 0 0-8-8Z',
  bell: 'M12 3q-6 0-6 7 0 4-2.5 6v1h17v-1Q18 14 18 10q0-7-6-7M10 20q2 3 4 0M12 3V2',
  background: 'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v5l3 2',
  send: 'm3 10 18-7-7 18-3-8zM11 13 21 3',
  clean: 'm14 10 6-7m-3 10L9 7q-1-1-2 1-1 3-5 6 5 7 13 7l2-8ZM6 12l9 7',
  about: 'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 11v5M12 7.5h.01',
  globe: 'M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18ZM3.6 9h16.8M3.6 15h16.8M12 3a13.5 13.5 0 0 0 0 18M12 3a13.5 13.5 0 0 1 0 18',
  copy: 'M8 5H6q-2 0-2 2v13q0 2 2 2h12q2 0 2-2V7q0-2-2-2h-2M9 3h6v4H9zM8 12h8m-8 4h6'
};
const symbol = name => `<svg aria-hidden="true" viewBox="0 0 24 24" class="symbol"><path d="${hPaths[name]}"/></svg>`;
const art = name => `<div class="art"><img src="horca/${name}.webp" alt=""></div>`;
const welcome = () => `<div class="welcome">${art('orca')}<h2>你好，我是 <b>KoraDeck</b></h2><p>今天想一起做点什么？</p></div>`;

function home(menu, host, phase) {
  const header = `<header class="topbar plain-title">${menu}<h1 class="ellipsis">${escapeHtml(host?.name || 'KoraDeck')}</h1></header>`;
  if (phase === 'loading') return header + loading('正在连接主机…');
  let content = welcome() + button('新建会话','v2-new-session','primary xl fill');
  if (!host) {
    content = `${art('orca')}<h2>欢迎使用 KoraDeck</h2><p>连接电脑，随时继续你的会话。</p>${button('配对主机','pair','primary xl fill')}`;
  } else if (phase === 'error') {
    const proxyFail = window.horcaProxy?.isProxyFailureOffline?.();
    const proxyGuide = window.horcaProxy?.renderOfflineGuidance?.() || '';
    content = proxyFail
      ? `${art('pair')}<h2>连接未完成</h2>${proxyGuide}${button('重新连接','v2-reconnect','glass xl fill')}`
      : `${art('pair')}<h2>主机已离线</h2><p>请检查电脑端客户端是否正在运行。</p>
      ${button('重新连接','v2-reconnect','primary xl fill')}${button('选择其他主机','v2-host-picker','xl fill')}${proxyGuide}`;
  }
  return `${header}<div class="home-state scroll" data-scroll><div>${content}</div></div>`;
}

function renderPairing() {
  const manual = pair.manual || pair.code || pair.error || pair.busy;
  const top = `<header class="topbar plain-title">
    <button class="orb" data-action="back" aria-label="返回">${symbol('right')}</button>
    <h1>${pair.scanned ? '确认配对' : manual ? '输入配对码' : ''}</h1>
    <button class="orb" data-action="help" aria-label="配对帮助">${symbol('help')}</button></header>`;
  const shield = `<p class="privacy">${symbol('secure')}端到端加密</p>`;
  if (pair.scanned) return `${top}<div class="scroll pairing" data-scroll>
    <div class="pair-intro">${art('pair')}<h2>${escapeHtml(demoHosts[0].name)}</h2>
    <p>请确认这是你要连接的电脑。</p></div>
    <form class="pair-actions" id="pair-form">
      ${pair.error ? `<p class="error" role="alert">${escapeHtml(pair.error)}</p>` :
        `<button id="pair-submit" class="btn primary xl" ${pair.busy ? 'disabled' : ''}>
          ${pair.busy ? spinner(true) + '正在连接…' : '确认并连接'}</button>`}
      ${window.horcaProxy?.renderPairFailureGuidance?.() || ''}
      <button type="button" class="btn ${pair.error ? 'primary' : 'glass'} xl" data-action="scan" ${pair.busy ? 'disabled' : ''}>重新扫码</button>
    </form>${shield}</div>`;
  if (!manual) return `${top}<div class="scroll pairing" data-scroll>
    <div class="pair-intro">${art('pair')}<h2>配对主机</h2>
      <p>在电脑端打开 <span>Settings → Mobile</span><br>扫描页面上的二维码</p></div>
    <div class="pair-actions">
      <button class="btn primary xl" data-action="scan">${symbol('scan')}扫码配对</button>
      <button class="btn xl glass" data-action="manual">${symbol('key')}输入配对码</button>
    </div>${shield}</div>`;
  return `${top}<div class="scroll pairing" data-scroll>
    <form id="pair-form">
      <p>从电脑端复制配对码或链接。</p>
      <div class="glass code-field">
        <textarea id="pair-code" aria-label="配对码或链接" placeholder="输入配对码或粘贴链接" spellcheck="false" ${pair.busy ? 'disabled' : ''}>${escapeHtml(pair.code)}</textarea>
        <button type="button" data-action="paste" ${pair.busy ? 'disabled' : ''}>${symbol('copy')}粘贴</button>
      </div>
      ${pair.error ? `<p class="error" role="alert">${pair.error.includes('Endpoint') ? '地址需以 ws:// 或 wss:// 开头。' : '无法识别配对码，请重新复制或扫码。'}</p>` : ''}
      <details class="advanced" ${pair.endpoint ? 'open' : ''}><summary>自定义连接地址${symbol('right')}</summary>
        <input id="pair-endpoint" aria-label="自定义连接地址" class="input" placeholder="留空使用默认地址" value="${escapeHtml(pair.endpoint)}" ${pair.busy ? 'disabled' : ''}></details>
      ${pair.logs.length ? `<details class="advanced"><summary>连接详情${symbol('right')}</summary><pre>${escapeHtml(pair.logs.join('\n'))}</pre></details>` : ''}
      <button id="pair-submit" class="btn primary xl fill" ${pair.busy || !pair.code.trim() ? 'disabled' : ''}>
        ${pair.busy ? spinner(true) + '正在连接…' : '连接主机'}</button>
      <button type="button" class="text-action" data-action="scan" ${pair.busy ? 'disabled' : ''}>改用扫码配对</button>
    </form>${shield}</div>`;
}

const badge = name => `<i class="badge ${name}">${symbol(name)}</i>`;
const item = (name,label,action,tail=symbol('right')) =>
  `<button type="button" class="pref" data-action="${action}">${badge(name)}<span class="grow">${label}</span>${tail}</button>`;
const toggle = (name,label,action,on,disabled) =>
  `<div class="pref">${badge(name)}${renderSettingsSwitch(action,label,on,disabled)}</div>`;

function preferencesView() {
  const {granted, enabled, keepAlive} = notificationSettings;
  const mode = document.documentElement.dataset.theme;
  return `${settingsHeader('设置')}<div class="scroll preferences" data-scroll>
    <section><h2>外观与交互</h2>
      <div class="glass">
        <div class="swatches">${['light','dark'].map(value =>
          `<button type="button" data-action="theme" data-value="${value}" aria-pressed="${value===mode}">
            <span class="sample ${value}">${symbol(value)}</span>
            ${value==='light' ? '浅色' : '深色'}<i>${value===mode ? symbol('check') : ''}</i></button>`).join('')}</div>
        ${toggle('phone','智感握姿','smart-grip',smartGripSupported && smartGripEnabled,!smartGripSupported)}
      </div>
    </section>
    <section><h2>通知</h2><div class="glass">
      ${granted ? '' : item('secure','系统通知权限','authorize-notifications',`<small>未授权</small>${symbol('right')}`)}
      ${toggle('bell','任务提醒','task-notifications',enabled)}
      ${toggle('background','后台监听','background-keep-alive',keepAlive,!enabled)}
      ${item('send','发送测试通知','test-notification')}
    </div>${notificationHint ? `<p role="status">${notificationHint}</p>` : ''}</section>
    <section><h2>通用</h2><div class="glass">
      ${item('usage','账号与用量','open-usage')}
      ${item('globe','网络代理','open-proxy',`<small>${escapeHtml(window.horcaProxy?.summaryText?.() || '未开启')}</small>${symbol('right')}`)}
      ${item('clean','清除本地缓存','clear-cache')}
      ${item('secure','隐私与协议','privacy-hub')}
      ${item('about','关于 KoraDeck','about')}
    </div></section>
  </div>`;
}

function infoSheet(id, title, content) {
  openSheet(id, `<section class="sheet info-sheet">${sheetHeader(title,'','关闭')}${content}</section>`);
}

function applyTheme(value) {
  document.documentElement.dataset.theme = value;
  if (route.page === 'settings' || route.page === 'proxy') render({keep:true});
}

function notificationReview(mode) {
  const hostId = 'mac';
  const workspace = getWorkspace(hostId);
  const target = { page: 'chat', hostId, sessionId: 'chinese-greeting' };
  workspace.sessions[target.sessionId] = { title: 'Chinese Greeting', agent: 'DeepSeek Harness', kind: 'chat', status: 'idle' };
  workspace.groups.find(group => group.id === 'harmony').sessions.push(target.sessionId);
  getConversation(target).messages.push({ type: 'assistant', text: '隐藏与恢复功能已提交并推送。', time: '22:17' });
  workspace.sessions.terminal.title = '鹈鹕蹬车海边动画';
  workspace.sessions.terminal.activityAt = 100;
  prepareRoute({ page: 'chat', hostId, sessionId: 'terminal' });
  notificationBanner.innerHTML = `<button type="button" data-action="review-open-notification">
    <small>KoraDeck · 任务通知</small><strong>harmonyos-app - DeepSeek 已完成</strong>
    <span>隐藏与恢复功能已提交并推送。</span></button>`;
  actions['review-open-notification'] = () => {
    dismissNotificationBanner();
    const chat = getConversation(target);
    if (mode === 'cold' || mode === 'offline') {
      chat.phase = 'loading';
      setTimeout(() => {
        chat.phase = mode === 'offline' ? 'error' : 'ready';
        if (route.hostId === target.hostId && route.sessionId === target.sessionId) render({ keep: true });
      }, 900);
    }
    navigate(target);
  };
}

function init() {
  Object.assign(sampleImage, {name:'KoraDeck.webp', url:'horca/orca.webp', size:'187 KB'});
  views.pair = renderPairing;
  views.settings = preferencesView;
  Object.assign(actions, {
    theme(value) {
      applyTheme(value);
      if (parent !== window) parent.postMessage({type:'horca-theme', mode:value}, '*');
    },
    manual() { pair.manual = true; render(); app.querySelector('#pair-code').focus(); },
    back() {
      if (route.page === 'pair' && (pair.manual || pair.code)) {
        pair = newPair();
        render();
      } else if (!depth && hosts.length && ['pair','settings'].includes(route.page)) {
        navigate({page:'workspace',hostId:hosts[0].id},true);
      } else goBack();
    },
    help: () => infoSheet('help','如何配对主机？',`<ol>
      <li>在电脑端打开兼容桌面程序，进入 Settings → Mobile。</li>
      <li>在手机上点「扫码配对」，扫描电脑显示的二维码。</li>
      <li>如果无法扫码，选择「输入配对码」，粘贴配对码或链接。</li></ol>`),
    scan: () => infoSheet('scan','扫码配对',`
      <div class="scanner">${symbol('scan')}</div><p>将电脑上的二维码对准取景框</p>
      ${button('模拟扫码成功','scan-example','primary lg fill')}`),
    'scan-example'() {
      closeSheet();
      pair = { ...newPair(), scanned:true, code:'ORCA-DEMO' };
      render();
    },
    about: () => infoSheet('about','关于 KoraDeck',`<div class="about-art">${art('orca')}<p class="about-version">版本 1.0.1</p></div>
      <p>KoraDeck 是独立开发的远程工作台鸿蒙客户端，可在手机上安全连接你的电脑工作区。</p>
      <details class="advanced"><summary>连接与安全${symbol('right')}</summary>
      <p>E2EE v2 · X25519 + HKDF-SHA256 + XSalsa20-Poly1305</p><p>设备认证使用 Ed25519 和 Pairing Ticket。</p></details>`),
    'privacy-hub': () => infoSheet('privacy-hub','隐私与协议',`<p>首次启动的隐私同意由华为隐私托管服务统一弹出，应用内不再重复弹出自建隐私弹窗。</p>
      <div class="glass legal-list">
      ${item('secure','华为托管隐私政策','read-hosted-policy')}
      ${item('about','用户协议','read-terms')}</div>`),
    'read-hosted-policy'(mode) {
      const state = typeof mode === 'string' && mode ? mode : (params.get('privacy') === 'error' ? 'error' : params.get('privacy') === 'loading' ? 'loading' : 'ready');
      if (state === 'loading') {
        infoSheet('policy','隐私政策',`<div class="state-box">${spinner()}<p>正在从华为隐私托管服务读取隐私声明…</p></div>`);
        return;
      }
      if (state === 'error') {
        infoSheet('policy','隐私政策',`<div class="state-box"><p>暂时无法获取华为托管隐私声明，请检查网络后重试。</p>
          ${button('重试','retry-hosted-policy','primary lg fill')}</div>`);
        return;
      }
      infoSheet('policy','隐私政策',`<p>来源：华为隐私托管服务（<code>privacyManager.getAppPrivacyMgmtInfo</code>）</p>
        <article class="legal-copy">${window.horcaAgreements('policy')}</article>`);
    },
    'retry-hosted-policy'() {
      actions['read-hosted-policy']('loading');
      setTimeout(() => actions['read-hosted-policy']('ready'), 450);
    },
    'read-terms': () => infoSheet('terms','用户协议',`<article class="legal-copy">${window.horcaAgreements('terms')}</article>`),
    'clear-cache': () => infoSheet('cache','清除本地缓存？',`<p>将移除本机缓存的图片和临时文件，主机上的文件不受影响。</p>
      <div class="choice-row">${button('取消','dismiss','lg')}${button('清除','confirm-cache','danger lg')}</div>`),
    'confirm-cache'() { closeSheet(); toast('已清除本地缓存'); }
  });
  window.addEventListener('message', event => {
    if (event.source === parent && event.data?.type === 'horca-theme' && ['light','dark'].includes(event.data.mode)) applyTheme(event.data.mode);
  });
  document.documentElement.dataset.theme = params.get('theme') === 'dark' ? 'dark' : 'light';
  app.addEventListener('input', e => {
    if (e.target.form?.id === 'pair-form' && pair.error) {
      pair.error = '';
      app.querySelector('[role=alert]')?.remove();
    }
  });
  const start = params.get('start');
  window.horcaBots.init();
  window.horcaProxy.init();
  if (start === 'manual') pair.manual = true;
  if (params.get('review') === 'notification') {
    notificationReview(params.get('delivery'));
    return;
  }
  if (params.get('review') === 'bot-side') {
    window.horcaBots.previewSideChat();
    return;
  }
  if (location.hash === '#chat/mac/welcome' || (!location.hash && (start === 'welcome' || !params.has('scenario')))) {
    const host = hosts[0];
    if (!host || getWorkspace(host.id).phase !== 'ready') return;
    getWorkspace(host.id).sessions.welcome = {
      title: '新会话', kind: 'chat', agent: agents[host.defaultAgentId].title, status: 'idle', draftGroupId: 'v2-default'
    };
    prepareRoute({ page:'chat', hostId:host.id, sessionId:'welcome' });
  }
  if (start === 'chat-history' && route.page === 'chat') viewPositions.set(routePath(), 0);
  if (start === 'models' && route.page === 'chat') {
    const { models, currentModelId } = modelsForCurrentChat();
    const current = models.find(model => model.id === currentModelId);
    if (current) {
      Object.assign(getConversation(), {
        modelId: current.id,
        modelLabel: current.label,
        modelEffort: resolveEffortForModel(current, params.get('effort') || '')
      });
    }
    queueMicrotask(showModelSheet);
  }
  if (['drawer','hosts','create','hidden','bots'].includes(start)) {
    queueMicrotask(() => {
      actions['v2-open-drawer']();
      if (start === 'hosts') actions['v2-host-picker']();
      if (start === 'create') actions['v2-drawer-new-session']();
      if (start === 'hidden') actions['v2-hidden'](params.get('tab') === 'sessions' ? 'sessions' : 'groups');
      if (start === 'bots') document.querySelector('#v2-drawer [data-action="bots-toggle"]')?.click();
    });
  }
  if (start === 'about') {
    queueMicrotask(() => actions.about());
  }
  const privacyState = params.get('privacy');
  if (privacyState === 'hub') {
    queueMicrotask(() => actions['privacy-hub']());
  } else if (['ready','loading','error'].includes(privacyState)) {
    queueMicrotask(() => actions['read-hosted-policy'](privacyState));
  }
}
window.horca = { welcome, home, init };
