import { promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { SettingsTitleBar, settingsTitleOptions } from '../components/SettingsTitleBar';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import {
  applyClipboardProxyText,
  buildRecoveredProxyFormAfterClearFailure,
  computeProxyPageCapabilities,
  evaluateProxyPageLoadPhase,
  NetworkProxyConfig,
  normalizeProxyHost,
  parseProxyUriDetailed,
  proxyHostKey,
  ProxyPageCapabilities,
  ProxyPageLoadPhase,
  ProxyProtocol,
  ProxyRoutingMode,
  ProxySettingsFormDraft,
  ResolvedProxyConfig,
  validateProxyInput
} from '../transport/proxy/ProxyConfig';
import { ProxyRoutingPolicy } from '../transport/proxy/ProxyRoutingPolicy';
import { ProxyTester, ProxyTestResult, ProxyTestStep } from '../transport/proxy/ProxyTester';

interface ProxySettingsRouteParams {
  from?: string;
  autoTest?: boolean;
}

@Entry
@Component
struct ProxySettingsPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;

  @State enabledProxy: boolean = false;
  @State protocol: ProxyProtocol = 'socks5';
  @State hostInput: string = '';
  @State portInput: string = '';
  @State usernameInput: string = '';
  @State passwordInput: string = '';
  @State routingMode: ProxyRoutingMode = 'smart';
  @State showPassword: boolean = false;
  @State hasSavedConfig: boolean = false;
  @State hasCommittedProfile: boolean = false;
  @State committedWasEnabled: boolean = false;
  @State loadPhase: ProxyPageLoadPhase = 'loading';
  @State passwordClearedByHostChange: boolean = false;
  @State validationError: string = '';
  @State healthNotice: string = '';
  @State isTesting: boolean = false;
  @State isSaving: boolean = false;
  @State testResult: ProxyTestResult | null = null;
  @State showClearSheet: boolean = false;

  private navStack: NavPathStack = new NavPathStack();
  private scroller: Scroller = new Scroller();
  private savedHostKey: string = '';
  private passwordBoundHostKey: string = '';
  private savedBypassHosts: string[] = [];
  private returnFrom: string = 'settings';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private capabilities(): ProxyPageCapabilities {
    return computeProxyPageCapabilities(
      this.loadPhase,
      this.committedWasEnabled,
      this.enabledProxy,
      this.hasSavedConfig,
      this.isTesting || this.isSaving
    );
  }

  private showDisablePreserveHint(): boolean {
    return (this.loadPhase === 'ready' || this.loadPhase === 'cred-error') &&
      !this.enabledProxy &&
      this.hasCommittedProfile;
  }

  aboutToAppear(): void {
    const params = router.getParams() as ProxySettingsRouteParams | undefined;
    this.returnFrom = params?.from ?? 'settings';
    this.healthNotice = ProxyRoutingPolicy.getInstance().getHealthNotice();
    this.loadInitialConfig(params?.autoTest === true);
  }

  private applyCommittedMetadata(cfg: NetworkProxyConfig, pendingCount: number): void {
    this.enabledProxy = cfg.enabled;
    this.protocol = cfg.protocol;
    this.hostInput = cfg.host;
    this.portInput = cfg.port > 0 ? String(cfg.port) : '';
    this.usernameInput = cfg.username;
    this.routingMode = cfg.routingMode;
    this.savedBypassHosts = cfg.bypassHosts.slice();
    this.committedWasEnabled = cfg.enabled;
    this.hasCommittedProfile = cfg.host.length > 0 || cfg.enabled;
    this.hasSavedConfig = this.hasCommittedProfile || pendingCount > 0;
    this.savedHostKey = this.hasCommittedProfile
      ? proxyHostKey(cfg.protocol, cfg.host, this.portInput)
      : '';
    this.passwordClearedByHostChange = false;
  }

  private async loadInitialConfig(autoTest: boolean): Promise<void> {
    this.loadPhase = 'loading';
    this.validationError = '';
    const policy = ProxyRoutingPolicy.getInstance();
    let cfg: NetworkProxyConfig | null = null;
    let pendingCount = 0;
    try {
      cfg = policy.getConfig();
      pendingCount = policy.getPendingRemoveVersions().length;
    } catch {
      this.committedWasEnabled = false;
      this.hasCommittedProfile = false;
      this.hasSavedConfig = false;
      this.loadPhase = 'config-error';
      return;
    }

    this.applyCommittedMetadata(cfg, pendingCount);

    let loadedPassword: string | null = '';
    let loadError = false;
    try {
      const resolved = await policy.resolveActiveConfig();
      loadedPassword = resolved.password;
    } catch {
      loadedPassword = null;
      loadError = true;
    }

    const nextPhase = evaluateProxyPageLoadPhase(cfg, loadedPassword, loadError);
    this.loadPhase = nextPhase;
    if (nextPhase !== 'ready') {
      this.passwordInput = '';
      this.passwordBoundHostKey = '';
      return;
    }

    const finalPassword = loadedPassword ?? '';
    this.passwordInput = finalPassword;
    this.passwordBoundHostKey = finalPassword.length > 0 ? this.savedHostKey : '';

    if ((this.returnFrom === 'pair' || this.returnFrom === 'home') && !this.enabledProxy && !this.hasSavedConfig) {
      this.enabledProxy = true;
    }
    if (autoTest && this.capabilities().allowAutoTest && this.hostInput.length > 0 && this.portInput.length > 0) {
      this.handleRunTest();
    }
  }

  private invalidateTestResult(): void {
    this.testResult = null;
  }

  private snapshotFormDraft(): ProxySettingsFormDraft {
    return {
      enabledProxy: this.enabledProxy,
      protocol: this.protocol,
      hostInput: this.hostInput,
      portInput: this.portInput,
      usernameInput: this.usernameInput,
      passwordInput: this.passwordInput,
      routingMode: this.routingMode,
      savedBypassHosts: this.savedBypassHosts.slice(),
      hasSavedConfig: this.hasSavedConfig,
      savedHostKey: this.savedHostKey,
      passwordBoundHostKey: this.passwordBoundHostKey,
      passwordClearedByHostChange: this.passwordClearedByHostChange,
      validationError: this.validationError
    };
  }

  private applyFormDraft(next: ProxySettingsFormDraft): void {
    this.enabledProxy = next.enabledProxy;
    this.protocol = next.protocol;
    this.hostInput = next.hostInput;
    this.portInput = next.portInput;
    this.usernameInput = next.usernameInput;
    this.passwordInput = next.passwordInput;
    this.routingMode = next.routingMode;
    this.savedBypassHosts = next.savedBypassHosts.slice();
    this.hasSavedConfig = next.hasSavedConfig;
    this.savedHostKey = next.savedHostKey;
    this.passwordBoundHostKey = next.passwordBoundHostKey;
    this.passwordClearedByHostChange = next.passwordClearedByHostChange;
    this.validationError = next.validationError;
  }

  private showToast(msg: string): void {
    try {
      promptAction.showToast({ message: msg, duration: 2200 });
    } catch {
      // ignore
    }
  }

  private applyParsedUri(raw: string, notify: boolean): 'ok' | 'invalid' | 'not-uri' {
    const res = parseProxyUriDetailed(raw);
    if (res.status === 'not-uri') {
      return 'not-uri';
    }
    if (res.status === 'invalid' || !res.parsed) {
      this.validationError = res.error || '代理链接格式无效，请检查协议、地址与端口（1–65535）。';
      this.invalidateTestResult();
      return 'invalid';
    }
    const parsed = res.parsed;
    const prevKey = proxyHostKey(this.protocol, this.hostInput, this.portInput);
    const prevHostLower = this.hostInput.trim().toLowerCase();
    const hasExplicitCred = parsed.username.length > 0 || parsed.password.length > 0;
    if (parsed.protocol) {
      this.protocol = parsed.protocol;
    }
    this.hostInput = parsed.host;
    if (parsed.port !== undefined) {
      this.portInput = String(parsed.port);
    } else if (parsed.host.trim().toLowerCase() !== prevHostLower) {
      // Do not silently inherit a different server's old port
      this.portInput = '';
    }
    if (hasExplicitCred) {
      this.usernameInput = parsed.username;
      this.passwordInput = parsed.password;
      this.passwordBoundHostKey = parsed.password.length > 0
        ? proxyHostKey(this.protocol, this.hostInput, this.portInput)
        : '';
      this.passwordClearedByHostChange = false;
    } else {
      const nextKey = proxyHostKey(this.protocol, this.hostInput, this.portInput);
      if (this.passwordInput.length > 0 && (nextKey !== prevKey || (this.savedHostKey.length > 0 && nextKey !== this.savedHostKey))) {
        this.passwordInput = '';
        this.passwordBoundHostKey = '';
        this.passwordClearedByHostChange = true;
      } else {
        this.checkHostChangePasswordGuard();
      }
    }
    this.validationError = '';
    this.invalidateTestResult();
    if (notify) {
      this.showToast('已自动识别代理配置');
    }
    return 'ok';
  }

  private handleHostChanged(value: string): void {
    if (value === this.hostInput || !this.capabilities().canEditForm) {
      return;
    }
    const looksLikePaste = value.length - this.hostInput.length >= 4;
    if (looksLikePaste) {
      const parseStatus = this.applyParsedUri(value, true);
      if (parseStatus === 'ok') {
        return;
      }
      if (parseStatus === 'invalid') {
        this.hostInput = value;
        this.invalidateTestResult();
        return;
      }
    }
    this.hostInput = value;
    this.checkHostChangePasswordGuard();
    this.validationError = '';
    this.invalidateTestResult();
  }

  private handlePortChanged(value: string): void {
    if (!this.capabilities().canEditForm) {
      return;
    }
    const digits = value.replace(/[^\d]/g, '').slice(0, 5);
    if (digits === this.portInput) {
      return;
    }
    this.portInput = digits;
    this.checkHostChangePasswordGuard();
    this.validationError = '';
    this.invalidateTestResult();
  }

  private checkHostChangePasswordGuard(): void {
    const ownerKey = this.passwordBoundHostKey.length > 0 ? this.passwordBoundHostKey : this.savedHostKey;
    if (
      ownerKey.length > 0 &&
      this.passwordInput.length > 0 &&
      proxyHostKey(this.protocol, this.hostInput, this.portInput) !== ownerKey
    ) {
      // Prevent accidentally sending an old proxy's password to a newly selected/typed proxy server
      this.passwordInput = '';
      this.passwordBoundHostKey = '';
      this.passwordClearedByHostChange = true;
    }
  }

  private async handlePasteFromClipboard(): Promise<void> {
    if (!this.capabilities().canEditForm) {
      return;
    }
    try {
      const board = pasteboard.getSystemPasteboard();
      const data = await board.getData();
      const text = (data.getPrimaryText() || '').trim();
      const applied = applyClipboardProxyText(this.snapshotFormDraft(), text);
      if (applied.outcome === 'empty') {
        this.showToast('剪贴板为空');
        return;
      }
      this.applyFormDraft(applied.next);
      if (applied.invalidateTestResult) {
        this.invalidateTestResult();
      }
      if (applied.outcome === 'ok') {
        this.showToast('已自动识别代理配置');
      } else if (applied.outcome === 'not-uri') {
        this.showToast('已粘贴地址');
      } else if (applied.outcome === 'invalid') {
        this.showToast('代理链接格式无效');
      }
    } catch {
      this.showToast('无法读取剪贴板，请直接粘贴到输入框');
    }
  }

  private buildResolvedForTest(): ResolvedProxyConfig {
    const portNum = parseInt(this.portInput.trim(), 10) || 0;
    return {
      enabled: true,
      protocol: this.protocol,
      host: normalizeProxyHost(this.hostInput),
      port: portNum,
      username: this.usernameInput.trim(),
      password: this.passwordInput,
      credentialVersion: 0,
      routingMode: this.routingMode,
      bypassHosts: this.savedBypassHosts.slice()
    };
  }

  private async handleRunTest(): Promise<void> {
    if (!this.capabilities().canRunTest) {
      return;
    }
    if (this.applyParsedUri(this.hostInput, false) === 'invalid') {
      return;
    }
    const err = validateProxyInput(
      true,
      this.hostInput,
      this.portInput,
      this.usernameInput,
      this.passwordInput,
      this.protocol
    );
    if (err.length > 0) {
      this.validationError = err;
      return;
    }
    this.validationError = '';
    this.isTesting = true;
    this.testResult = null;
    setTimeout(() => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 60);
    try {
      const res = await ProxyTester.test(this.buildResolvedForTest());
      this.testResult = res;
      setTimeout(() => {
        this.scroller.scrollEdge(Edge.Bottom);
      }, 60);
    } catch {
      this.testResult = {
        ok: false,
        latencyMs: 0,
        hasRelayTarget: false,
        errorCode: 'proxy_unreachable',
        steps: [{ ok: false, label: '代理测试过程出现异常，请稍后重试' }],
        summaryNote: '错误类型：proxy_unreachable'
      };
    } finally {
      this.isTesting = false;
    }
  }

  private async handleSave(): Promise<void> {
    if (!this.capabilities().canSave) {
      return;
    }

    // Branch on disable intent BEFORE applyParsedUri() and validateProxyInput() so invalid/incomplete
    // unsaved edits never block turning off the proxy and never overwrite the last committed config.
    if (!this.enabledProxy) {
      this.validationError = '';
      this.isSaving = true;
      const wasEnabledBefore = this.committedWasEnabled;
      try {
        const disableIntent: NetworkProxyConfig = {
          enabled: false,
          protocol: this.protocol,
          host: '',
          port: 0,
          username: '',
          hasPassword: false,
          credentialVersion: 0,
          routingMode: this.routingMode,
          bypassHosts: []
        };
        const committed = await ProxyRoutingPolicy.getInstance().saveConfig(disableIntent, '');
        const pendingCount = ProxyRoutingPolicy.getInstance().getPendingRemoveVersions().length;
        this.applyCommittedMetadata(committed, pendingCount);
        this.healthNotice = '';
        if (wasEnabledBefore) {
          if (this.returnFrom === 'pair') {
            AppStorage.setOrCreate('proxySavedForPairNonce', Date.now());
          } else if (this.returnFrom === 'home') {
            AppStorage.setOrCreate('proxySavedForHomeNonce', Date.now());
          }
        }
        this.showToast(wasEnabledBefore ? '已关闭自定义代理' : '自定义代理未开启');
        router.back();
      } catch (e) {
        this.validationError = (e as Error).message || '保存代理配置失败，请重试';
      } finally {
        this.isSaving = false;
      }
      return;
    }

    if (this.loadPhase !== 'ready') {
      return;
    }
    if (this.applyParsedUri(this.hostInput, false) === 'invalid') {
      return;
    }
    const err = validateProxyInput(
      true,
      this.hostInput,
      this.portInput,
      this.usernameInput,
      this.passwordInput,
      this.protocol
    );
    if (err.length > 0) {
      this.validationError = err;
      return;
    }
    this.validationError = '';
    this.isSaving = true;
    try {
      const portNum = parseInt(this.portInput.trim(), 10) || 0;
      const normalizedHost = normalizeProxyHost(this.hostInput);
      const draft: NetworkProxyConfig = {
        enabled: true,
        protocol: this.protocol,
        host: normalizedHost,
        port: portNum,
        username: this.usernameInput.trim(),
        hasPassword: this.passwordInput.length > 0,
        credentialVersion: 0,
        routingMode: this.routingMode,
        bypassHosts: this.savedBypassHosts.slice()
      };
      const committed = await ProxyRoutingPolicy.getInstance().saveConfig(draft, this.passwordInput);
      const pendingCount = ProxyRoutingPolicy.getInstance().getPendingRemoveVersions().length;
      this.applyCommittedMetadata(committed, pendingCount);
      this.passwordBoundHostKey = this.passwordInput.length > 0 ? this.savedHostKey : '';
      this.healthNotice = '';
      if (this.returnFrom === 'pair') {
        AppStorage.setOrCreate('proxySavedForPairNonce', Date.now());
      } else if (this.returnFrom === 'home') {
        AppStorage.setOrCreate('proxySavedForHomeNonce', Date.now());
      }
      this.showToast(pendingCount > 0
        ? `已保存代理配置（${committed.protocol.toUpperCase()}），旧凭据将稍后重试清理`
        : `已保存代理配置（${committed.protocol.toUpperCase()}）`);
      router.back();
    } catch (e) {
      this.validationError = (e as Error).message || '保存代理配置失败，请重试';
    } finally {
      this.isSaving = false;
    }
  }

  private async handleConfirmClear(): Promise<void> {
    if (!this.capabilities().canClear) {
      return;
    }
    this.showClearSheet = false;
    this.showPassword = false;
    this.isSaving = true;
    this.invalidateTestResult();
    try {
      await ProxyRoutingPolicy.getInstance().clearConfig();
      this.enabledProxy = false;
      this.protocol = 'socks5';
      this.hostInput = '';
      this.portInput = '';
      this.usernameInput = '';
      this.passwordInput = '';
      this.routingMode = 'smart';
      this.savedBypassHosts = [];
      this.committedWasEnabled = false;
      this.hasCommittedProfile = false;
      this.hasSavedConfig = false;
      this.loadPhase = 'ready';
      this.savedHostKey = '';
      this.passwordBoundHostKey = '';
      this.passwordClearedByHostChange = false;
      this.validationError = '';
      this.healthNotice = '';
      this.invalidateTestResult();
      this.showToast('已清除代理配置');
    } catch (e) {
      // Re-sync UI directly from the actual committed configuration and apply the same
      // load-phase / credential-integrity guard as loadInitialConfig().
      const policy = ProxyRoutingPolicy.getInstance();
      this.invalidateTestResult();
      const errMsg = (e as Error).message || '';
      let cfg: NetworkProxyConfig | null = null;
      let pendingLeft = false;
      try {
        cfg = policy.getConfig();
        pendingLeft = policy.getPendingRemoveVersions().length > 0;
      } catch {
        this.committedWasEnabled = false;
        this.hasCommittedProfile = false;
        this.hasSavedConfig = false;
        this.loadPhase = 'config-error';
        this.showToast('清除代理配置失败，请重试');
        return;
      }

      let loadedPassword: string | null = '';
      let loadError = false;
      try {
        const resolved = await policy.resolveActiveConfig();
        loadedPassword = resolved.password;
      } catch {
        loadedPassword = null;
        loadError = true;
      }

      const nextPhase = evaluateProxyPageLoadPhase(cfg, loadedPassword, loadError);
      this.loadPhase = nextPhase;
      this.committedWasEnabled = cfg.enabled;
      this.hasCommittedProfile = cfg.host.length > 0 || cfg.enabled;
      const recovered = buildRecoveredProxyFormAfterClearFailure(
        {
          enabled: cfg.enabled,
          protocol: cfg.protocol,
          host: cfg.host,
          port: cfg.port,
          username: cfg.username,
          password: nextPhase === 'ready' ? (loadedPassword ?? '') : '',
          credentialVersion: cfg.credentialVersion,
          routingMode: cfg.routingMode,
          bypassHosts: cfg.bypassHosts.slice()
        },
        pendingLeft,
        errMsg
      );
      this.applyFormDraft(recovered.next);
      if (recovered.invalidateTestResult) {
        this.invalidateTestResult();
      }
    } finally {
      this.isSaving = false;
    }
  }

  private showPlaintextAuthWarning(): boolean {
    return this.loadPhase === 'ready' &&
      this.enabledProxy &&
      (this.protocol === 'http' || this.protocol === 'socks5') &&
      (this.usernameInput.trim().length > 0 || this.passwordInput.length > 0);
  }

  private showArkWebStrictHint(): boolean {
    return this.loadPhase === 'ready' &&
      this.enabledProxy &&
      this.routingMode === 'always-relay' &&
      (this.usernameInput.trim().length > 0 || this.passwordInput.length > 0);
  }

  @Builder
  private buildTopBar() {
    SettingsTitleBar({ title: '网络代理' })
  }

  @Styles
  groupedSurface() {
    .width('100%')
    .padding({ left: 15, right: 15 })
    .backgroundColor(this.theme().glassCardBg)
    .borderRadius(16)
    .border({ width: 1, color: this.theme().glassBorder })
    .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
  }

  @Builder
  private sectionLabel(title: string) {
    Text(title)
      .fontSize(14).fontColor(this.theme().textMuted)
      .margin({ left: 12, bottom: 8 })
  }

  @Builder
  private protocolButton(id: ProxyProtocol, label: string) {
    Button(label)
      .type(ButtonType.Normal)
      .layoutWeight(1)
      .height(38)
      .fontSize(13.5)
      .fontWeight(this.protocol === id ? FontWeight.Medium : FontWeight.Medium)
      .fontColor(this.protocol === id ? this.theme().textPrimary : this.theme().textSecondary)
      .backgroundColor(this.protocol === id ? this.theme().pageBg : Color.Transparent)
      .borderRadius(12)
      .border({
        width: this.protocol === id ? 1 : 0,
        color: this.protocol === id ? this.theme().glassBorder : Color.Transparent
      })
      .enabled(this.capabilities().canEditForm)
      .onClick(() => {
        if (!this.capabilities().canEditForm) {
          return;
        }
        this.protocol = id;
        this.checkHostChangePasswordGuard();
        this.validationError = '';
        this.invalidateTestResult();
      })
  }

  @Builder
  private routingRow(mode: ProxyRoutingMode, title: string, desc: string) {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(title)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().textPrimary)
        Text(desc)
          .fontSize(12.5)
          .lineHeight(18)
          .fontColor(this.theme().textMuted)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Stack() {
        if (this.routingMode === mode) {
          Image($r('app.media.horca_check'))
            .width(13)
            .height(13)
            .colorFilter(this.theme().buttonPrimaryText)
        }
      }
      .width(20)
      .height(20)
      .borderRadius(10)
      .backgroundColor(this.routingMode === mode ? this.theme().accent : Color.Transparent)
      .border({
        width: 1.5,
        color: this.routingMode === mode ? this.theme().accent : this.theme().textMuted
      })
    }
    .width('100%')
    .padding({ top: 13, bottom: 13 })
    .enabled(this.capabilities().canEditForm)
    .onClick(() => {
      if (this.capabilities().canEditForm) {
        this.routingMode = mode;
      }
    })
  }

  @Builder
  private buildTestCard() {
    if (this.isTesting) {
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          LoadingProgress().width(18).height(18).color(this.theme().accent)
          Text('正在检测代理连通性…')
            .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
        }
        Text('正在依次验证代理握手、身份认证与中继通道')
          .fontSize(12.5).lineHeight(18).fontColor(this.theme().textMuted)
      }
      .alignItems(HorizontalAlign.Start)
      .groupedSurface()
      .padding({ left: 15, right: 15, top: 14, bottom: 14 })
      .margin({ top: 14 })
    } else if (this.testResult !== null) {
      Column({ space: 10 }) {
        Row() {
          Text('网络代理测试')
            .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
          Blank()
          Text(this.testResult.ok ? '已连通' : '未通过')
            .fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(this.testResult.ok ? this.theme().greenSoftText : this.theme().dangerSoftText)
            .backgroundColor(this.testResult.ok ? this.theme().greenSoftBg : this.theme().dangerSoftBg)
            .padding({ left: 9, right: 9, top: 3, bottom: 3 })
            .borderRadius(99)
        }.width('100%')

        Column({ space: 7 }) {
          ForEach(this.testResult.steps, (step: ProxyTestStep, idx: number) => {
            Row({ space: 8 }) {
              Text(step.ok ? '✓' : '✕')
                .fontSize(13.5)
                .fontWeight(FontWeight.Bold)
                .fontColor(step.ok ? this.theme().greenSoftText : this.theme().dangerSoftText)
              Text(step.label)
                .fontSize(13.5)
                .lineHeight(19)
                .fontColor(step.ok ? this.theme().textPrimary : this.theme().dangerSoftText)
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (step: ProxyTestStep, idx: number) => `${idx}_${step.label}`)
        }.width('100%')

        Text(this.testResult.summaryNote)
          .fontSize(12.5).lineHeight(18).fontColor(this.theme().textMuted)
      }
      .alignItems(HorizontalAlign.Start)
      .groupedSurface()
      .padding({ left: 15, right: 15, top: 14, bottom: 14 })
      .margin({ top: 14 })
    }
  }

  @Builder
  private clearConfirmSheet() {
    Column({ space: 18 }) {
      Row() {
        Text('清除代理配置？').fontSize(20).fontColor(this.theme().textPrimary).fontWeight(FontWeight.Bold)
        Blank()
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.theme().textPrimary])
        }
        .width(38).height(38).backgroundColor(this.theme().glassIconBg)
        .accessibilityText('关闭')
        .onClick(() => { this.showClearSheet = false; })
      }.width('100%')

      Text('将关闭自定义代理，并彻底清除已保存的服务器地址与安全存储中的代理密码。')
        .fontSize(15).lineHeight(24).fontColor(this.theme().textSecondary)

      Row({ space: 12 }) {
        Button('取消').height(44).layoutWeight(1)
          .backgroundColor(this.theme().buttonSecondaryBg).fontColor(this.theme().textPrimary)
          .onClick(() => { this.showClearSheet = false; })
        Button('清除').height(44).layoutWeight(1)
          .backgroundColor(this.theme().dangerSoftBg).fontColor(this.theme().dangerSoftText)
          .onClick(() => { this.handleConfirmClear(); })
      }.width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: this.navBarHeightVp + 16 })
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme, waveStrength: 0.5 })
      Navigation(this.navStack) {
        Scroll(this.scroller) {
          Column() {
            // Load / Read-Error Status Banner
            if (this.loadPhase === 'loading') {
              Column({ space: 6 }) {
                Row({ space: 10 }) {
                  LoadingProgress().width(18).height(18).color(this.theme().accent)
                  Text('正在读取代理配置…')
                    .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
                }
                Text('读取完成前已锁定编辑与保存操作，可点击左上角返回。')
                  .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
              }
              .alignItems(HorizontalAlign.Start)
              .groupedSurface()
              .padding({ left: 15, right: 15, top: 12, bottom: 12 })
              .margin({ bottom: 14 })
            } else if (this.loadPhase === 'cred-error') {
              Column({ space: 4 }) {
                Text('读取代理密码失败')
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme().dangerSoftText)
                Text('未能读取代理密码，请返回后重试。已保存的配置未更改。')
                  .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding({ left: 15, right: 15, top: 12, bottom: 12 })
              .borderRadius(16)
              .backgroundColor(this.theme().dangerSoftBg)
              .margin({ bottom: 14 })
            } else if (this.loadPhase === 'config-error') {
              Column({ space: 4 }) {
                Text('读取代理配置失败')
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme().dangerSoftText)
                Text('未能读取代理配置，请返回后重试。已保存的配置未更改。')
                  .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding({ left: 15, right: 15, top: 12, bottom: 12 })
              .borderRadius(16)
              .backgroundColor(this.theme().dangerSoftBg)
              .margin({ bottom: 14 })
            }

            // Section 1: Master Switch
            Column() {
              Row({ space: 12 }) {
                Image($r('app.media.horca_globe'))
                  .colorFilter(this.theme().accent)
                  .width(30).height(30).padding(5.5)
                  .borderRadius(10).backgroundColor(this.theme().accentSoftBg)
                  .accessibilityLevel('no')
                Text('启用自定义代理')
                  .fontSize(15).fontColor(this.theme().textPrimary).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.enabledProxy })
                  .selectedColor(this.theme().accent)
                  .switchPointColor(this.enabledProxy ? this.theme().buttonPrimaryText : Color.White)
                  .enabled(this.capabilities().canToggleSwitch)
                  .accessibilityText('启用自定义代理')
                  .onChange((isOn: boolean) => {
                    if (isOn === this.enabledProxy || !this.capabilities().canToggleSwitch) {
                      return;
                    }
                    this.enabledProxy = isOn;
                    this.validationError = '';
                    this.invalidateTestResult();
                  })
              }
              .width('100%').constraintSize({ minHeight: 54 })
            }
            .groupedSurface()
            .opacity(this.capabilities().canToggleSwitch ? 1 : 0.56)

            if (this.showDisablePreserveHint()) {
              Text('关闭并保存后，将保留上次保存的配置，本次编辑不会保存。')
                .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
                .width('100%').padding(10).borderRadius(12)
                .backgroundColor(this.theme().accentSoftBg)
                .margin({ top: 8, bottom: 14 })
            } else {
              Text('仅用于无法直连的中继与公网地址，局域网设备始终直连。')
                .fontSize(13).lineHeight(19).fontColor(this.theme().textSecondary)
                .margin({ left: 10, right: 10, top: 6, bottom: 14 })
            }

            if (this.healthNotice.length > 0 && this.loadPhase === 'ready') {
              Column({ space: 4 }) {
                Text('智能分流已自动回退直连')
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
                Text(this.healthNotice)
                  .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
              }
              .alignItems(HorizontalAlign.Start)
              .groupedSurface()
              .padding({ left: 15, right: 15, top: 12, bottom: 12 })
              .margin({ bottom: 14 })
            }

            // Section 2: Proxy Server Form
            Column() {
              this.sectionLabel('代理服务器')
              Column({ space: 13 }) {
                Column({ space: 6 }) {
                  Text('协议类型').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
                  Row({ space: 4 }) {
                    this.protocolButton('http', 'HTTP')
                    this.protocolButton('https', 'HTTPS')
                    this.protocolButton('socks5', 'SOCKS5')
                  }
                  .width('100%')
                  .padding(4)
                  .borderRadius(16)
                  .backgroundColor(this.theme().accentSoftBg)
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Row() {
                    Text('服务器地址').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
                    Blank()
                    Text('粘贴链接')
                      .fontSize(12.5).fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().accent)
                      .opacity(this.capabilities().canEditForm ? 1 : 0.45)
                      .onClick(() => {
                        if (this.capabilities().canEditForm) {
                          this.handlePasteFromClipboard();
                        }
                      })
                  }.width('100%')
                  TextInput({ placeholder: '域名、IP 或粘贴代理链接', text: this.hostInput })
                    .height(44)
                    .fontSize(14.5)
                    .fontColor(this.theme().textPrimary)
                    .placeholderColor(this.theme().textMuted)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(14)
                    .border({ width: 1, color: this.theme().divider })
                    .enabled(this.capabilities().canEditForm)
                    .onChange((v: string) => { this.handleHostChanged(v); })
                    .onEditChange((isEditing: boolean) => {
                      if (!isEditing && this.capabilities().canEditForm) {
                        this.applyParsedUri(this.hostInput, true);
                      }
                    })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Text('端口').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
                  TextInput({ placeholder: '如 7890 / 1080', text: this.portInput })
                    .type(InputType.Number)
                    .height(44)
                    .fontSize(14.5)
                    .fontColor(this.theme().textPrimary)
                    .placeholderColor(this.theme().textMuted)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(14)
                    .border({ width: 1, color: this.theme().divider })
                    .enabled(this.capabilities().canEditForm)
                    .onChange((v: string) => { this.handlePortChanged(v); })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Text('用户名（选填）').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
                  TextInput({ placeholder: '无认证可留空', text: this.usernameInput })
                    .height(44)
                    .fontSize(14.5)
                    .fontColor(this.theme().textPrimary)
                    .placeholderColor(this.theme().textMuted)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(14)
                    .border({ width: 1, color: this.theme().divider })
                    .enabled(this.capabilities().canEditForm)
                    .onChange((v: string) => {
                      if (v === this.usernameInput || !this.capabilities().canEditForm) {
                        return;
                      }
                      this.usernameInput = v;
                      this.validationError = '';
                      this.invalidateTestResult();
                    })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Row() {
                    Text('密码（选填）').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
                    Blank()
                    Text(this.showPassword ? '隐藏' : '显示')
                      .fontSize(12.5).fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().accent)
                      .opacity(this.capabilities().canEditForm ? 1 : 0.45)
                      .onClick(() => {
                        if (this.capabilities().canEditForm) {
                          this.showPassword = !this.showPassword;
                        }
                      })
                  }.width('100%')
                  TextInput({
                    placeholder: this.loadPhase === 'cred-error'
                      ? '未能读取已保存的密码'
                      : (this.passwordClearedByHostChange ? '服务器已更改，请重新输入密码' : '无认证可留空'),
                    text: this.passwordInput
                  })
                    .type(this.showPassword ? InputType.Normal : InputType.Password)
                    .showPasswordIcon(false)
                    .height(44)
                    .fontSize(14.5)
                    .fontColor(this.theme().textPrimary)
                    .placeholderColor(this.theme().textMuted)
                    .backgroundColor(this.theme().inputBg)
                    .borderRadius(14)
                    .border({ width: 1, color: this.theme().divider })
                    .enabled(this.capabilities().canEditForm)
                    .onChange((v: string) => {
                      if (v === this.passwordInput || !this.capabilities().canEditForm) {
                        return;
                      }
                      this.passwordInput = v;
                      this.passwordBoundHostKey = v.length > 0
                        ? proxyHostKey(this.protocol, this.hostInput, this.portInput)
                        : '';
                      this.passwordClearedByHostChange = false;
                      this.validationError = '';
                      this.invalidateTestResult();
                    })
                }.width('100%').alignItems(HorizontalAlign.Start)

                if (this.passwordClearedByHostChange && this.loadPhase === 'ready') {
                  Text('已修改代理服务器地址，原密码已自动清空以防误发至新服务器。')
                    .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
                    .width('100%').padding(10).borderRadius(12)
                    .backgroundColor(this.theme().accentSoftBg)
                }
                if (this.showPlaintextAuthWarning()) {
                  Text(`安全提示：${this.protocol.toUpperCase()} 代理的账号密码在设备与代理之间不加密，建议优先使用 HTTPS 代理或可信网络。`)
                    .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
                    .width('100%').padding(10).borderRadius(12)
                    .backgroundColor(this.theme().accentSoftBg)
                }
                if (this.validationError.length > 0) {
                  Text(this.validationError)
                    .fontSize(13).lineHeight(18).fontColor(this.theme().dangerSoftText)
                    .width('100%').padding(10).borderRadius(12)
                    .backgroundColor(this.theme().dangerSoftBg)
                }
              }
              .groupedSurface()
              .padding({ left: 15, right: 15, top: 14, bottom: 16 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .opacity(this.capabilities().canEditForm ? 1 : 0.56)
            .margin({ bottom: 16 })

            // Section 3: Routing Strategy
            Column() {
              this.sectionLabel('分流策略')
              Column() {
                this.routingRow(
                  'smart',
                  '智能分流（推荐）',
                  '局域网始终直连，中继与公网优先直连、不通时自动走代理'
                )
                Divider().strokeWidth(1).color(this.theme().divider)
                this.routingRow(
                  'always-relay',
                  '公网与中继始终走代理',
                  '局域网始终直连，中继与公网直接经代理；代理不可用时不静默回退直连'
                )
              }.groupedSurface()
              if (this.showArkWebStrictHint()) {
                Text('注：强制代理模式下，若内嵌网页暂不支持带账密代理，将阻止未经代理的公网资源加载，本地预览不受影响。')
                  .fontSize(12.5).lineHeight(18).fontColor(this.theme().textSecondary)
                  .margin({ left: 10, right: 10, top: 6 })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .opacity(this.capabilities().canEditForm ? 1 : 0.56)

            // Layered Test Card
            this.buildTestCard()

            // Actions
            Row({ space: 12 }) {
              Button(this.isTesting ? '测试中…' : '测试连接')
                .height(46).layoutWeight(1)
                .fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textPrimary)
                .backgroundColor(this.theme().glassCardBg)
                .borderRadius(23)
                .border({ width: 1, color: this.theme().glassBorder })
                .enabled(this.capabilities().canRunTest)
                .onClick(() => { this.handleRunTest(); })

              Button(this.isSaving ? '保存中…' : '保存')
                .height(46).layoutWeight(1)
                .fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(this.theme().buttonPrimaryText)
                .backgroundColor(this.theme().accent)
                .borderRadius(23)
                .enabled(this.capabilities().canSave)
                .onClick(() => { this.handleSave(); })
            }
            .width('100%')
            .margin({ top: 18 })

            if (this.hasSavedConfig && this.loadPhase !== 'config-error') {
              Button('清除代理配置')
                .width('100%')
                .height(44)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().dangerSoftText)
                .backgroundColor(this.theme().dangerSoftBg)
                .borderRadius(22)
                .margin({ top: 10 })
                .enabled(this.capabilities().canClear)
                .onClick(() => {
                  if (this.capabilities().canClear) {
                    this.showClearSheet = true;
                  }
                })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ left: 18, right: 18, top: 6, bottom: this.navBarHeightVp + 20 })
        }
        .width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title({ builder: this.buildTopBar(), height: this.statusBarHeightVp + 66 }, settingsTitleOptions(this.theme().isDark))
      .width('100%').height('100%').backgroundColor(Color.Transparent)

      Row().width(0).height(0).bindSheet($$this.showClearSheet, this.clearConfirmSheet(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
        systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
      })
    }
    .width('100%').height('100%').backgroundColor(this.theme().pageBg)
  }
}
