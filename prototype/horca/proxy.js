'use strict';

window.horcaProxy = (() => {
  const DEFAULTS = {
    enabled: false,
    protocol: 'socks5',
    host: '',
    port: '',
    username: '',
    password: '',
    routingMode: 'smart',
    savedHostKey: '',
    passwordClearedByHostChange: false
  };

  let state = { ...DEFAULTS };
  let savedConfig = null;
  let showPassword = false;
  let validationError = '';
  let healthNotice = '';
  let testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
  let testTimer = 0;
  let returnContext = null; // { from: 'pair' | 'home', expired?: boolean }
  let pendingCredCleanup = false;
  let clearFailureMode = ''; // '' | 'rollback' | 'partial-cred'
  let saveDeferredCleanup = false;
  let loadPhase = 'ready'; // 'ready' | 'loading' | 'cred-error' | 'config-error'
  let loadTimer = 0;
  let reenterShouldRecover = false;

  const PROTOCOLS = [
    { id: 'http', label: 'HTTP' },
    { id: 'https', label: 'HTTPS' },
    { id: 'socks5', label: 'SOCKS5' }
  ];

  function parseProxyUri(raw) {
    const trimmed = String(raw || '').trim();
    if (!trimmed) return null;
    const schemeMatch = /^(https?|socks5h?):\/\/(.+)$/i.exec(trimmed);
    let protocol = null;
    let body = trimmed;
    if (schemeMatch) {
      const rawProto = schemeMatch[1].toLowerCase();
      protocol = rawProto === 'socks5h' ? 'socks5' : rawProto;
      body = schemeMatch[2].replace(/\/.*$/, '');
    } else if (!trimmed.includes('@') && !/^\[[^\]]+\]:\d+$/.test(trimmed) && !/^[^:\s]+:\d+$/.test(trimmed)) {
      return null;
    }

    let username = '';
    let password = '';
    let hostPort = body;
    const atIdx = body.lastIndexOf('@');
    if (atIdx >= 0) {
      const cred = body.slice(0, atIdx);
      hostPort = body.slice(atIdx + 1);
      const colonIdx = cred.indexOf(':');
      if (colonIdx >= 0) {
        username = decodeURIComponent(cred.slice(0, colonIdx));
        password = decodeURIComponent(cred.slice(colonIdx + 1));
      } else {
        username = decodeURIComponent(cred);
      }
    }

    let host = '';
    let port = '';
    const ipv6Match = /^\[([^\]]+)\](?::(\d+))?$/.exec(hostPort);
    if (ipv6Match) {
      host = ipv6Match[1];
      port = ipv6Match[2] || '';
    } else {
      const lastColon = hostPort.lastIndexOf(':');
      if (lastColon > 0 && hostPort.indexOf(':') === lastColon) {
        host = hostPort.slice(0, lastColon);
        port = hostPort.slice(lastColon + 1);
      } else {
        host = hostPort;
      }
    }
    if (!host) return null;
    return { protocol, host, port, username, password };
  }

  function currentHostKey() {
    return `${state.protocol}|${state.host.trim().toLowerCase()}|${String(state.port).trim()}`;
  }

  function validateForm() {
    if (!state.enabled) return '';
    const host = state.host.trim();
    if (!host) return '请输入代理服务器地址（域名或 IP）。';
    if (/\s/.test(host)) return '代理服务器地址不能包含空格。';
    const portStr = String(state.port).trim();
    if (!/^\d+$/.test(portStr)) return '请输入 1–65535 之间的有效端口。';
    const portNum = Number(portStr);
    if (portNum < 1 || portNum > 65535) return '端口范围需在 1–65535 之间。';
    const hasUser = state.username.trim().length > 0;
    const hasPass = state.password.length > 0;
    if (hasUser !== hasPass) return '用户名与密码需同时填写，或同时留空。';
    if (hasUser && state.protocol === 'socks5') {
      const enc = new TextEncoder();
      if (enc.encode(state.username.trim()).length > 255) {
        return 'SOCKS5 用户名过长（UTF-8 编码不能超过 255 字节）。';
      }
      if (enc.encode(state.password).length > 255) {
        return 'SOCKS5 密码过长（UTF-8 编码不能超过 255 字节）。';
      }
    }
    return '';
  }

  function summaryText() {
    if (!savedConfig || !savedConfig.enabled) return '未开启';
    const proto = savedConfig.protocol.toUpperCase();
    return savedConfig.routingMode === 'smart' ? `智能 · ${proto}` : `始终走代理 · ${proto}`;
  }

  function hydrateDraftFromSaved(maskPassword = true) {
    if (!savedConfig) {
      state = { ...DEFAULTS };
      return;
    }
    state = {
      ...DEFAULTS,
      enabled: Boolean(savedConfig.enabled),
      protocol: savedConfig.protocol || 'socks5',
      host: savedConfig.host || '',
      port: String(savedConfig.port || ''),
      username: savedConfig.username || '',
      password: savedConfig.hasPassword && maskPassword ? '••••••••' : '',
      routingMode: savedConfig.routingMode || 'smart',
      passwordClearedByHostChange: false
    };
    state.savedHostKey = currentHostKey();
  }

  function hasSavedConfig() {
    if (loadPhase === 'config-error') return false;
    return Boolean((savedConfig && (savedConfig.host || savedConfig.enabled)) || pendingCredCleanup);
  }

  function canToggleSwitch(busy) {
    if (busy || loadPhase === 'loading' || loadPhase === 'config-error') return false;
    if (loadPhase === 'cred-error') return Boolean(savedConfig && savedConfig.enabled);
    return true;
  }

  function canEditForm(busy) {
    return loadPhase === 'ready' && state.enabled && !busy;
  }

  function canRunTest(busy) {
    return loadPhase === 'ready' && state.enabled && !busy;
  }

  function canSaveForm(busy) {
    if (busy || loadPhase === 'loading' || loadPhase === 'config-error') return false;
    if (loadPhase === 'cred-error') {
      return Boolean(savedConfig && savedConfig.enabled && !state.enabled);
    }
    return true;
  }

  function canClearForm(busy) {
    if (busy || loadPhase === 'loading' || loadPhase === 'config-error') return false;
    return hasSavedConfig();
  }

  function offlineErrorCode() {
    const scenario = params.get('proxy') || '';
    if (savedConfig && savedConfig.enabled) {
      if (scenario === 'offline-proxy-auth') return 'proxy_auth_failed';
      if (scenario === 'offline-proxy-unreachable') return 'proxy_unreachable';
      if (scenario === 'offline-target-error') return 'target_unreachable_via_proxy';
      return '';
    }
    if (scenario === 'offline-unconfigured' || params.get('scenario') === 'offline') {
      return 'direct_network_unreachable';
    }
    return '';
  }

  function renderOfflineGuidance() {
    const code = offlineErrorCode();
    if (!code) return '';
    if (code === 'direct_network_unreachable') {
      return `<button type="button" class="text-action proxy-guide-link" data-action="open-proxy" data-value="home">无法连接？配置网络代理</button>`;
    }
    const copyMap = {
      proxy_auth_failed: ['代理身份验证失败', '代理用户名或密码有误，请检查凭据后重试。'],
      proxy_unreachable: ['无法连接到代理服务器', '请检查代理地址、端口或当前网络是否可用。'],
      target_unreachable_via_proxy: ['中继服务器经代理不可达', '代理服务器已连通，但无法访问中继服务，请检查节点或稍后重试。']
    };
    const [title, desc] = copyMap[code] || ['代理连接异常', '请检查网络代理配置。'];
    return `<div class="proxy-error-card glass" role="alert">
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(desc)}</p>
      <div class="proxy-error-actions">
        <button type="button" class="btn md glass" data-action="open-proxy" data-value="home">检查代理设置</button>
        <button type="button" class="btn md primary" data-action="open-proxy-test" data-value="home">重新测试</button>
      </div>
    </div>`;
  }

  function renderPairFailureGuidance() {
    if (!pair.error) return '';
    if (pair.proxyExpiredNotice) {
      return `<p class="proxy-inline-note" role="status">${escapeHtml(pair.proxyExpiredNotice)}</p>`;
    }
    if (savedConfig && savedConfig.enabled) {
      return `<div class="proxy-pair-actions">
        <button type="button" class="text-action proxy-guide-link" data-action="open-proxy" data-value="pair">检查网络代理设置</button>
      </div>`;
    }
    return `<div class="proxy-pair-actions">
      <button type="button" class="text-action proxy-guide-link" data-action="open-proxy" data-value="pair">无法连接？配置网络代理</button>
    </div>`;
  }

  function renderTestCard() {
    if (testState.phase === 'idle') return '';
    if (testState.phase === 'loading') {
      return `<section class="proxy-test-card glass" aria-live="polite">
        <div class="proxy-test-head">${spinner()}<strong>正在检测代理连通性…</strong></div>
        <p class="proxy-test-sub">正在依次验证代理握手、身份认证与中继通道</p>
      </section>`;
    }

    const hasAuth = state.username.trim().length > 0;
    const authOkLabel = hasAuth ? '身份验证成功' : '无需身份验证';
    const targetOkLabel = testState.hasHost ? '中继服务器隧道连通' : '基础公网隧道连通';

    let steps = [];
    let footer = '';
    let isErr = false;

    if (testState.kind === 'ok') {
      steps = [
        { ok: true, text: '代理服务器连接成功' },
        { ok: true, text: authOkLabel },
        { ok: true, text: targetOkLabel }
      ];
      footer = testState.hasHost
        ? `连接耗时 ${testState.ms} ms · 实际电脑在线与配对状态需在连接主机后确认`
        : `连接耗时 ${testState.ms} ms · 实际中继兼容性与电脑在线状态需配对后确认`;
    } else if (testState.kind === 'unreachable') {
      isErr = true;
      steps = [
        { ok: false, text: '无法连接到代理服务器（请检查地址、端口或当前网络）' }
      ];
      footer = '错误类型：proxy_unreachable';
    } else if (testState.kind === 'auth-error') {
      isErr = true;
      steps = [
        { ok: true, text: '代理服务器连接成功' },
        { ok: false, text: '代理身份验证失败（用户名或密码错误）' }
      ];
      footer = '错误类型：proxy_auth_failed';
    } else {
      isErr = true;
      steps = [
        { ok: true, text: '代理服务器连接成功' },
        { ok: true, text: authOkLabel },
        { ok: false, text: '中继服务器经代理仍不可达或超时' }
      ];
      footer = '错误类型：target_unreachable_via_proxy';
    }

    return `<section class="proxy-test-card glass ${isErr ? 'is-error' : 'is-ok'}" aria-live="polite">
      <div class="proxy-test-head">
        <strong>网络代理测试</strong>
        <span class="proxy-test-badge ${isErr ? 'is-error' : 'is-ok'}">${isErr ? '未通过' : '已连通'}</span>
      </div>
      <ul class="proxy-test-steps">
        ${steps.map(s => `<li class="${s.ok ? 'is-ok' : 'is-error'}">
          <span class="step-mark" aria-hidden="true">${s.ok ? '✓' : '✕'}</span>
          <span>${escapeHtml(s.text)}</span>
        </li>`).join('')}
      </ul>
      <p class="proxy-test-sub">${escapeHtml(footer)}</p>
    </section>`;
  }

  function renderLoadBanner() {
    if (loadPhase === 'loading') {
      return `<div class="proxy-status-banner glass" role="status" aria-live="polite">
        <strong>${spinner()}正在读取代理配置…</strong>
        <p>读取完成前已锁定编辑与保存操作，可点击左上角返回。</p>
      </div>`;
    }
    if (loadPhase === 'cred-error') {
      return `<div class="proxy-status-banner glass is-error" role="alert">
        <strong>读取代理密码失败</strong>
        <p>未能读取代理密码，请返回后重试。已保存的配置未更改。</p>
      </div>`;
    }
    if (loadPhase === 'config-error') {
      return `<div class="proxy-status-banner glass is-error" role="alert">
        <strong>读取代理配置失败</strong>
        <p>未能读取代理配置，请返回后重试。已保存的配置未更改。</p>
      </div>`;
    }
    return '';
  }

  function renderView() {
    const busy = testState.phase === 'loading';
    const switchLocked = !canToggleSwitch(busy);
    const formLocked = !canEditForm(busy);
    const disabledAttr = formLocked ? 'disabled' : '';
    const testDisabled = !canRunTest(busy);
    const saveDisabled = !canSaveForm(busy);
    const clearVisible = loadPhase !== 'config-error' && hasSavedConfig();
    const clearDisabled = !canClearForm(busy);
    const showDisablePreserveHint =
      (loadPhase === 'ready' || loadPhase === 'cred-error') &&
      !state.enabled &&
      Boolean(savedConfig && (savedConfig.enabled || savedConfig.host));
    const plaintextAuthWarn = loadPhase === 'ready' && state.enabled && (state.protocol === 'http' || state.protocol === 'socks5') &&
      (state.username.trim().length > 0 || state.password.length > 0);
    const arkwebStrictHint = loadPhase === 'ready' && state.enabled && state.routingMode === 'always-relay' &&
      (state.username.trim().length > 0 || state.password.length > 0);

    return `${settingsHeader('网络代理')}<div class="scroll preferences proxy-page" data-scroll>
      ${renderLoadBanner()}

      <section class="${switchLocked ? 'is-muted' : ''}">
        <div class="glass">
          <div class="pref">${badge('globe')}${renderSettingsSwitch('proxy-toggle', '启用自定义代理', state.enabled, switchLocked)}</div>
        </div>
        ${showDisablePreserveHint
          ? `<p class="proxy-warn-note" role="status">关闭并保存后，将保留上次保存的配置，本次编辑不会保存。</p>`
          : `<p>仅用于无法直连的中继与公网地址，局域网设备始终直连。</p>`}
      </section>

      ${healthNotice && loadPhase === 'ready' ? `<div class="proxy-health-banner glass" role="status">
        <strong>智能分流已自动回退直连</strong>
        <p>${escapeHtml(healthNotice)}</p>
      </div>` : ''}

      <section class="${formLocked ? 'is-muted' : ''}">
        <h2>代理服务器</h2>
        <div class="glass proxy-form-card">
          <div class="proxy-field">
            <span class="proxy-field-label">协议类型</span>
            <div class="proxy-segmented" role="radiogroup" aria-label="代理协议">
              ${PROTOCOLS.map(p => `<button type="button" role="radio" aria-checked="${state.protocol === p.id}"
                data-action="proxy-protocol" data-value="${p.id}" ${disabledAttr}>${p.label}</button>`).join('')}
            </div>
          </div>

          <div class="proxy-field">
            <div class="proxy-label-row">
              <label for="proxy-host" class="proxy-field-label">服务器地址</label>
              <button type="button" class="proxy-paste-btn" data-action="proxy-paste-demo" ${disabledAttr}>粘贴链接示例</button>
            </div>
            <input id="proxy-host" class="input proxy-input" placeholder="域名、IP 或粘贴代理链接"
              value="${escapeHtml(state.host)}" spellcheck="false" autocomplete="off" ${disabledAttr}>
          </div>

          <div class="proxy-field">
            <label for="proxy-port" class="proxy-field-label">端口</label>
            <input id="proxy-port" class="input proxy-input" inputmode="numeric" placeholder="如 7890 / 1080"
              value="${escapeHtml(String(state.port))}" autocomplete="off" ${disabledAttr}>
          </div>

          <div class="proxy-field">
            <label for="proxy-user" class="proxy-field-label">用户名（选填）</label>
            <input id="proxy-user" class="input proxy-input" placeholder="无认证可留空"
              value="${escapeHtml(state.username)}" spellcheck="false" autocomplete="off" ${disabledAttr}>
          </div>

          <div class="proxy-field">
            <div class="proxy-label-row">
              <label for="proxy-pass" class="proxy-field-label">密码（选填）</label>
              <button type="button" class="proxy-paste-btn" data-action="proxy-toggle-pass" ${disabledAttr}>${showPassword ? '隐藏' : '显示'}</button>
            </div>
            <input id="proxy-pass" class="input proxy-input" type="${showPassword ? 'text' : 'password'}"
              placeholder="${loadPhase === 'cred-error'
                ? '未能读取已保存的密码'
                : (state.passwordClearedByHostChange ? '服务器已更改，请重新输入密码' : '无认证可留空')}"
              value="${escapeHtml(state.password)}" autocomplete="off" ${disabledAttr}>
          </div>

          ${state.passwordClearedByHostChange && loadPhase === 'ready' ? `<p class="proxy-warn-note" role="status">已修改代理服务器地址，原密码已自动清空以防误发至新服务器。</p>` : ''}
          ${plaintextAuthWarn ? `<p class="proxy-warn-note">安全提示：${state.protocol.toUpperCase()} 代理的账号密码在设备与代理之间不加密，建议优先使用 HTTPS 代理或可信网络。</p>` : ''}
          ${validationError ? `<p class="proxy-form-error" role="alert">${escapeHtml(validationError)}</p>` : ''}
        </div>
      </section>

      <section class="${formLocked ? 'is-muted' : ''}">
        <h2>分流策略</h2>
        <div class="glass proxy-routing-list" role="radiogroup" aria-label="分流策略">
          <button type="button" class="proxy-route-row" role="radio" aria-checked="${state.routingMode === 'smart'}"
            data-action="proxy-routing" data-value="smart" ${disabledAttr}>
            <span class="grow">
              <strong>智能分流（推荐）</strong>
              <small>局域网始终直连，中继与公网优先直连、不通时自动走代理</small>
            </span>
            <i class="proxy-radio-mark">${state.routingMode === 'smart' ? symbol('check') : ''}</i>
          </button>
          <button type="button" class="proxy-route-row" role="radio" aria-checked="${state.routingMode === 'always-relay'}"
            data-action="proxy-routing" data-value="always-relay" ${disabledAttr}>
            <span class="grow">
              <strong>公网与中继始终走代理</strong>
              <small>局域网始终直连，中继与公网直接经代理；代理不可用时不静默回退直连</small>
            </span>
            <i class="proxy-radio-mark">${state.routingMode === 'always-relay' ? symbol('check') : ''}</i>
          </button>
        </div>
        ${arkwebStrictHint ? `<p>注：强制代理模式下，若内嵌网页暂不支持带账密代理，将阻止未经代理的公网资源加载，本地预览不受影响。</p>` : ''}
      </section>

      ${renderTestCard()}

      <div class="proxy-actions">
        <button type="button" class="btn lg glass" data-action="proxy-test" ${testDisabled ? 'disabled' : ''}>
          ${busy ? spinner() + '测试中…' : '测试连接'}
        </button>
        <button type="button" class="btn lg primary" data-action="proxy-save" ${saveDisabled ? 'disabled' : ''}>保存</button>
      </div>

      ${clearVisible ? `<button type="button" class="btn lg proxy-clear-btn" data-action="proxy-clear-prompt" ${clearDisabled ? 'disabled' : ''}>清除代理配置</button>` : ''}
    </div>`;
  }

  function runTest(forcedKind) {
    if (!canRunTest(testState.phase === 'loading')) {
      return;
    }
    validationError = validateForm();
    if (validationError) {
      render({ keep: true });
      return;
    }
    clearTimeout(testTimer);
    testState = { phase: 'loading', kind: '', ms: 0, hasHost: hosts.length > 0 };
    render({ keep: true });
    testTimer = setTimeout(() => {
      const scenario = forcedKind || params.get('proxy') || '';
      let kind = 'ok';
      if (scenario === 'test-unreachable' || scenario === 'offline-proxy-unreachable' || state.host.includes('bad-host')) {
        kind = 'unreachable';
      } else if (scenario === 'test-auth-error' || scenario === 'offline-proxy-auth' || state.password === 'wrong') {
        kind = 'auth-error';
      } else if (scenario === 'test-target-error' || scenario === 'offline-target-error' || state.host.includes('no-relay')) {
        kind = 'target-error';
      }
      const hasHost = scenario === 'test-ok-nohost' ? false : hosts.length > 0;
      const ms = state.protocol === 'https' ? 192 : state.protocol === 'socks5' ? 186 : 148;
      testState = { phase: 'done', kind, ms, hasHost };
      if (route.page === 'proxy') {
        render({ keep: true });
        app.querySelector('.proxy-test-card')?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
      }
    }, 620);
  }

  function finishSaveNavigation(isEnabledNow) {
    if (returnContext?.from === 'pair') {
      const ctx = returnContext;
      returnContext = null;
      navigate({ page: 'pair' }, true);
      if (ctx.expired) {
        pair.scanned = true;
        pair.busy = false;
        pair.error = '当前配对码已过期，请重新扫码。';
        pair.proxyExpiredNotice = '新代理配置已保存，但刚才的配对码已过期，请重新扫码。';
        render();
      } else if (isEnabledNow && savedConfig) {
        pair.scanned = true;
        pair.code = 'ORCA-DEMO';
        pair.error = '';
        pair.proxyExpiredNotice = '';
        pair.busy = true;
        render();
        setTimeout(() => {
          pair.busy = false;
          if (!hosts.length) hosts.push({ ...demoHosts[0] });
          const targetHost = hosts[0];
          getWorkspace(targetHost.id).phase = 'ready';
          toast(`已通过代理（${savedConfig.protocol.toUpperCase()}）连接 ${targetHost.name}`);
          navigate({ page: 'workspace', hostId: targetHost.id }, true);
        }, 720);
      }
      return;
    }

    if (returnContext?.from === 'home') {
      returnContext = null;
      if (isEnabledNow && savedConfig && hosts.length) {
        getWorkspace(hosts[0].id).phase = 'ready';
        toast(`已通过代理（${savedConfig.protocol.toUpperCase()}）恢复连接`);
      }
      navigate({ page: 'hosts' }, true);
      return;
    }

    goBack();
  }

  function save() {
    if (!canSaveForm(testState.phase === 'loading')) {
      return;
    }

    // Disable intent: preserve last committed config, ignore unsaved draft edits & skip validation
    if (!state.enabled) {
      validationError = '';
      if (!savedConfig || !savedConfig.enabled) {
        // Already disabled or never configured: no write, no empty record created
        toast('自定义代理未开启');
        finishSaveNavigation(false);
        return;
      }
      savedConfig = {
        ...savedConfig,
        enabled: false
      };
      hydrateDraftFromSaved(loadPhase === 'ready');
      healthNotice = '';
      toast('已关闭自定义代理');
      finishSaveNavigation(false);
      return;
    }

    validationError = validateForm();
    if (validationError) {
      render({ keep: true });
      return;
    }
    savedConfig = {
      enabled: true,
      protocol: state.protocol,
      host: state.host.trim(),
      port: String(state.port).trim(),
      username: state.username.trim(),
      hasPassword: state.password.length > 0,
      routingMode: state.routingMode
    };
    state.savedHostKey = currentHostKey();
    state.passwordClearedByHostChange = false;
    healthNotice = '';

    toast(saveDeferredCleanup
      ? `已保存代理配置（${savedConfig.protocol.toUpperCase()}），旧凭据将稍后重试清理`
      : `已保存代理配置（${savedConfig.protocol.toUpperCase()}）`);

    finishSaveNavigation(true);
  }

  function applyScenario(scenario) {
    if (!scenario || scenario === 'off') {
      state = { ...DEFAULTS };
      savedConfig = null;
      return;
    }
    if (scenario === 'offline-unconfigured') {
      state = { ...DEFAULTS };
      savedConfig = null;
      return;
    }
    if (scenario === 'pair-recover' || scenario === 'pair-expired') {
      state = { ...DEFAULTS };
      savedConfig = null;
      return;
    }
    // Pre-filled realistic overseas proxy example
    state = {
      ...DEFAULTS,
      enabled: true,
      protocol: 'socks5',
      host: 'sg-edge.myproxy.example',
      port: '1080',
      username: 'koradeck',
      password: '••••••••',
      routingMode: 'smart'
    };
    state.savedHostKey = currentHostKey();
    savedConfig = {
      enabled: true,
      protocol: state.protocol,
      host: state.host,
      port: state.port,
      username: state.username,
      hasPassword: true,
      routingMode: state.routingMode
    };

    if (scenario === 'loading' || scenario === 'loading-ready') {
      loadPhase = 'loading';
      reenterShouldRecover = true;
      state = { ...DEFAULTS };
      if (scenario === 'loading-ready') {
        clearTimeout(loadTimer);
        loadTimer = setTimeout(() => {
          loadPhase = 'ready';
          hydrateDraftFromSaved(true);
          if (route.page === 'proxy') render({ keep: true });
        }, 900);
      }
    } else if (scenario === 'cred-error') {
      loadPhase = 'cred-error';
      reenterShouldRecover = true;
      hydrateDraftFromSaved(false);
    } else if (scenario === 'config-error') {
      loadPhase = 'config-error';
      reenterShouldRecover = true;
      state = { ...DEFAULTS };
    } else if (scenario === 'validation') {
      state.host = '';
      state.port = '99999';
      state.password = '';
      validationError = validateForm();
    } else if (scenario === 'test-loading') {
      testState = { phase: 'loading', kind: '', ms: 0, hasHost: true };
    } else if (scenario === 'test-ok') {
      testState = { phase: 'done', kind: 'ok', ms: 186, hasHost: true };
    } else if (scenario === 'test-ok-nohost') {
      testState = { phase: 'done', kind: 'ok', ms: 164, hasHost: false };
    } else if (scenario === 'test-unreachable') {
      testState = { phase: 'done', kind: 'unreachable', ms: 0, hasHost: true };
    } else if (scenario === 'test-auth-error') {
      testState = { phase: 'done', kind: 'auth-error', ms: 0, hasHost: true };
    } else if (scenario === 'test-target-error') {
      testState = { phase: 'done', kind: 'target-error', ms: 0, hasHost: true };
    } else if (scenario === 'direct-recovered') {
      healthNotice = '上次代理探测超时，当前 Wi-Fi 已恢复直连，聊天不受影响。你可稍后重新测试代理。';
    } else if (scenario === 'save-deferred-cleanup') {
      saveDeferredCleanup = true;
      pendingCredCleanup = true;
    } else if (scenario === 'clear-failed') {
      clearFailureMode = 'rollback';
      pendingCredCleanup = true;
    } else if (scenario === 'clear-partial-cred') {
      clearFailureMode = 'partial-cred';
    } else if (scenario === 'offline-proxy-auth' || scenario === 'offline-proxy-unreachable' || scenario === 'offline-target-error') {
      state.routingMode = 'always-relay';
      savedConfig.routingMode = 'always-relay';
    }
  }

  function init() {
    applyScenario(params.get('proxy') || '');
    views.proxy = renderView;

    Object.assign(actions, {
      'open-proxy'(from) {
        clearTimeout(loadTimer);
        if (from === 'pair' || from === 'home') {
          returnContext = {
            from,
            expired: params.get('proxy') === 'pair-expired'
          };
        } else {
          returnContext = null;
        }
        validationError = '';
        testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
        if (reenterShouldRecover) {
          // Simulate returning from settings and retrying load -> transitions loading -> ready
          reenterShouldRecover = false;
          loadPhase = 'loading';
          state = { ...DEFAULTS };
          navigate({ page: 'proxy' });
          loadTimer = setTimeout(() => {
            loadPhase = 'ready';
            hydrateDraftFromSaved(true);
            if ((from === 'pair' || from === 'home') && !state.enabled && !state.host) {
              state.enabled = true;
            }
            if (route.page === 'proxy') render({ keep: true });
          }, 750);
          return;
        }
        loadPhase = 'ready';
        hydrateDraftFromSaved(true);
        if ((from === 'pair' || from === 'home') && !state.enabled && !state.host) {
          state.enabled = true;
        }
        navigate({ page: 'proxy' });
      },
      'open-proxy-test'(from) {
        returnContext = from ? { from } : null;
        validationError = '';
        if (loadPhase !== 'ready') {
          navigate({ page: 'proxy' });
          return;
        }
        hydrateDraftFromSaved(true);
        navigate({ page: 'proxy' });
        queueMicrotask(() => runTest());
      },
      'proxy-toggle'() {
        if (!canToggleSwitch(testState.phase === 'loading')) return;
        state.enabled = !state.enabled;
        validationError = '';
        testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
        render({ keep: true });
      },
      'proxy-protocol'(value) {
        if (!canEditForm(testState.phase === 'loading')) return;
        if (!['http', 'https', 'socks5'].includes(value)) return;
        state.protocol = value;
        validationError = '';
        testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
        render({ keep: true });
      },
      'proxy-routing'(value) {
        if (!canEditForm(testState.phase === 'loading')) return;
        if (!['smart', 'always-relay'].includes(value)) return;
        state.routingMode = value;
        render({ keep: true });
      },
      'proxy-toggle-pass'() {
        if (!canEditForm(testState.phase === 'loading')) return;
        showPassword = !showPassword;
        render({ keep: true });
      },
      'proxy-paste-demo'() {
        if (!canEditForm(testState.phase === 'loading')) return;
        const sample = 'socks5://koradeck:demo-pass@sg-edge.myproxy.example:1080';
        const parsed = parseProxyUri(sample);
        if (parsed) {
          if (parsed.protocol) state.protocol = parsed.protocol;
          state.host = parsed.host;
          if (parsed.port) state.port = parsed.port;
          state.username = parsed.username;
          state.password = parsed.password;
          state.passwordClearedByHostChange = false;
          validationError = '';
          testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
          toast('已自动识别代理配置');
          render({ keep: true });
        }
      },
      'proxy-test'() {
        runTest();
      },
      'proxy-save'() {
        save();
      },
      'proxy-clear-prompt'() {
        if (!canClearForm(testState.phase === 'loading')) return;
        infoSheet('proxy-clear', '清除代理配置？', `<p>将关闭自定义代理，并彻底清除已保存的服务器地址与安全存储中的代理密码。</p>
          <div class="choice-row">${button('取消', 'dismiss', 'lg')}${button('清除', 'proxy-clear-confirm', 'danger lg')}</div>`);
      },
      'proxy-clear-confirm'() {
        if (!canClearForm(testState.phase === 'loading')) return;
        clearTimeout(testTimer);
        showPassword = false;
        testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
        closeSheet();
        if (clearFailureMode === 'rollback') {
          clearFailureMode = '';
          // Config rollback: restore form fields directly from committed savedConfig (matches ArkTS)
          hydrateDraftFromSaved(loadPhase === 'ready');
          validationError = '清除代理配置失败，当前代理配置未变更，请重试。';
          render({ keep: true });
          return;
        }
        if (clearFailureMode === 'partial-cred') {
          clearFailureMode = '';
          pendingCredCleanup = true;
          state = { ...DEFAULTS };
          savedConfig = null;
          loadPhase = 'ready';
          showPassword = false;
          healthNotice = '';
          validationError = '已关闭代理配置，但安全凭据删除未完成，请重试清除。';
          render({ keep: true });
          return;
        }
        state = { ...DEFAULTS };
        savedConfig = null;
        pendingCredCleanup = false;
        loadPhase = 'ready';
        showPassword = false;
        validationError = '';
        healthNotice = '';
        toast('已清除代理配置');
        render({ keep: true });
      }
    });

    function clearStaleTestResult() {
      if (testState.phase !== 'idle') {
        clearTimeout(testTimer);
        testState = { phase: 'idle', kind: '', ms: 0, hasHost: true };
        app.querySelector('.proxy-test-card')?.remove();
      }
    }

    app.addEventListener('input', event => {
      if (!canEditForm(testState.phase === 'loading')) return;
      const { id, value } = event.target;
      if (id === 'proxy-host') {
        clearStaleTestResult();
        const parsed = parseProxyUri(value);
        if (parsed && (value.includes('://') || value.includes('@') || /:\d+$/.test(value.trim()))) {
          if (parsed.protocol) state.protocol = parsed.protocol;
          state.host = parsed.host;
          if (parsed.port) state.port = parsed.port;
          if (parsed.username || parsed.password) {
            state.username = parsed.username;
            state.password = parsed.password;
          }
          state.passwordClearedByHostChange = false;
          validationError = '';
          toast('已自动识别代理配置');
          render({ keep: true });
          return;
        }
        state.host = value;
        if (state.savedHostKey && currentHostKey() !== state.savedHostKey && state.password) {
          state.password = '';
          state.passwordClearedByHostChange = true;
          render({ keep: true });
          return;
        }
        validationError = '';
      } else if (id === 'proxy-port') {
        clearStaleTestResult();
        state.port = value.replace(/[^\d]/g, '').slice(0, 5);
        event.target.value = state.port;
        if (state.savedHostKey && currentHostKey() !== state.savedHostKey && state.password) {
          state.password = '';
          state.passwordClearedByHostChange = true;
          render({ keep: true });
          return;
        }
        validationError = '';
      } else if (id === 'proxy-user') {
        clearStaleTestResult();
        state.username = value;
        validationError = '';
      } else if (id === 'proxy-pass') {
        clearStaleTestResult();
        state.password = value;
        state.passwordClearedByHostChange = false;
        validationError = '';
      }
    });

    // If entering pair failure recovery scenario directly, pre-populate the failed confirm screen
    const pScenario = params.get('proxy');
    if ((pScenario === 'pair-recover' || pScenario === 'pair-expired') && location.hash === '#pair') {
      pair = {
        ...newPair(),
        scanned: true,
        code: 'ORCA-DEMO',
        error: '连接中继超时，请检查网络后重试。'
      };
    }

    // If entering a test result scenario directly on #proxy, scroll the test card into view for immediate inspection
    if (pScenario && pScenario.startsWith('test-') && location.hash === '#proxy') {
      setTimeout(() => {
        const scroller = app.querySelector('.proxy-page');
        if (scroller) scroller.scrollTop = scroller.scrollHeight;
      }, 60);
    }
  }

  return {
    init,
    summaryText,
    renderOfflineGuidance,
    renderPairFailureGuidance,
    isProxyFailureOffline: () => {
      const code = offlineErrorCode();
      return code === 'proxy_auth_failed' || code === 'proxy_unreachable' || code === 'target_unreachable_via_proxy';
    }
  };
})();
