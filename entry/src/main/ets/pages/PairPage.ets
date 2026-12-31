import { router } from '@kit.ArkUI';
import { url } from '@kit.ArkTS';
import { pasteboard } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { parsePairingCode, PairingOffer } from '../transport/pairing/PairingParser';
import { ConnectionListener, OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { isProxyConfigUsable, PairingInviteGuard } from '../transport/proxy/ProxyConfig';
import { ProxyRoutingPolicy } from '../transport/proxy/ProxyRoutingPolicy';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { V2DrawerStore } from '../storage/V2DrawerStore';
import { PairedHostChatRoute } from '../services/OrcaModels';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import { settingsTitleOptions } from '../components/SettingsTitleBar';
import { HOrcaAction, HOrcaHero } from '../components/HOrcaControls';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';

interface PairPageParams {
  initialCode?: string;
}

interface PairingAttempt {
  rpc: OrcaRpcClient;
  listener: ConnectionListener;
  status?: Record<string, Object>;
  finalizedHost?: PairedHostRecord;
}

@Entry
@Component
struct PairPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State codeInput: string = '';
  @State endpointOverride: string = '';
  @State isPairing: boolean = false;
  @State isScanning: boolean = false;
  @State mode: 'intro' | 'manual' | 'confirm' = 'intro';
  @State lookupPhase: 'loading' | 'ready' | 'error' = 'loading';
  @State scannedPairedHostId: string = '';
  @State scannedHostName: string = '';
  @State scannedPlatform: string = '';
  @State scannedAddress: string = '';
  @State scannedConnection: string = '';
  @State needsRescan: boolean = false;
  @State helpOpen: boolean = false;
  @State addressOpen: boolean = false;
  @State detailsOpen: boolean = false;
  @State errorText: string = '';
  @State proxyNoticeText: string = '';
  @State showProxyGuidance: boolean = false;
  @State logs: string[] = [];
  private navStack: NavPathStack = new NavPathStack();
  private activePairing: PairingAttempt | null = null;
  private pendingOffer: PairingOffer | null = null;
  private pendingEndpoint: string = '';
  private pendingOfferAuthSubmitted: boolean = false;
  private readonly inviteGuard: PairingInviteGuard = new PairingInviteGuard();
  private lastConsumedProxyPairNonce: number = 0;
  private scanGeneration: number = 0;
  private savedHostId: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    const params = router.getParams() as PairPageParams | undefined;
    if (params && typeof params.initialCode === 'string' && params.initialCode.length > 0) {
      this.confirmCode(params.initialCode);
    }
  }

  aboutToDisappear(): void {
    this.scanGeneration++;
    this.pendingOffer = null;
    this.pendingEndpoint = '';
    this.pendingOfferAuthSubmitted = false;
    this.inviteGuard.clear();
    this.closePairingConnection();
  }

  onPageShow(): void {
    const savedNonce = AppStorage.get<number>('proxySavedForPairNonce') ?? 0;
    if (savedNonce > 0 && savedNonce !== this.lastConsumedProxyPairNonce) {
      this.lastConsumedProxyPairNonce = savedNonce;
      this.handleReturnFromProxySettings();
    }
  }

  private isPendingOfferExpired(): boolean {
    const expiresAt = this.pendingOffer?.relay?.inviteExpiresAt;
    if (typeof expiresAt !== 'number' || expiresAt <= 0) {
      return false;
    }
    return Date.now() >= expiresAt - 5000;
  }

  private handleReturnFromProxySettings(): void {
    if (!this.pendingOffer || (this.mode !== 'confirm' && this.mode !== 'manual')) {
      return;
    }
    const pendingToken = this.pendingOffer.relay?.inviteToken;
    if (this.isPendingOfferExpired() || this.pendingOfferAuthSubmitted || this.inviteGuard.isSubmitted(pendingToken)) {
      this.needsRescan = true;
      if (this.mode === 'confirm') {
        this.lookupPhase = 'error';
      }
      this.showProxyGuidance = false;
      this.errorText = '当前配对码已过期或已使用，请重新扫码或重新复制配对码。';
      this.proxyNoticeText = '新代理配置已保存，但刚才的配对码已过期或不可重复提交，请重新扫码。';
      return;
    }
    this.errorText = '';
    this.proxyNoticeText = '';
    this.showProxyGuidance = false;
    this.needsRescan = false;

    if (this.mode === 'manual') {
      this.startPairing();
      return;
    }

    this.lookupPhase = 'loading';
    const attempt = this.openPairingConnection(this.pendingOffer, this.pendingEndpoint || this.pendingOffer.endpoint);
    this.readHostStatus(attempt).then(() => {
      if (this.activePairing === attempt && attempt.status) {
        const host = attempt.rpc.getHost();
        this.scannedHostName = this.statusText(attempt.status, 'machineName');
        this.scannedPlatform = this.platformLabel(host.lastKnownHostPlatform ?? '');
        const snapshot = attempt.rpc.getSnapshot();
        if (snapshot.state !== 'connected') {
          this.lookupPhase = 'error';
          this.showProxyGuidance = attempt.rpc.getLastErrorCode() !== 'credential_rejected';
          this.closePairingConnection();
          return;
        }
        this.scannedConnection = this.connectionLabel(snapshot.activePath, snapshot.viaProxy);
        this.lookupPhase = 'ready';
      }
    }).catch(() => {
      if (this.activePairing === attempt) {
        const errCode = attempt.rpc.getLastErrorCode();
        this.lookupPhase = 'error';
        this.showProxyGuidance = errCode !== 'credential_rejected';
        if (errCode === 'credential_rejected') {
          this.errorText = '主机或中继拒绝了配对凭据，请重新扫码。';
        }
        this.closePairingConnection();
      }
    });
  }

  private openProxySettingsFromPair(): void {
    this.closePairingConnection();
    router.pushUrl({ url: 'pages/ProxySettingsPage', params: { from: 'pair' } }).catch(() => {});
  }

  private appendLog(line: string): void {
    this.logs = [...this.logs.slice(-19), line];
  }

  private async startScanQr(): Promise<void> {
    if (this.isPairing || this.isScanning) {
      return;
    }
    const generation = ++this.scanGeneration;
    this.isScanning = true;
    this.errorText = '';
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true
      };
      const result = await scanBarcode.startScanForResult(getContext(this), options);
      if (generation === this.scanGeneration && result && result.originalValue) {
        this.confirmCode(result.originalValue);
      }
    } catch (e) {
      if (generation === this.scanGeneration) {
        this.errorText = '未能扫码，请重试或输入配对码。';
      }
    } finally {
      if (generation === this.scanGeneration) {
        this.isScanning = false;
      }
    }
  }

  private async pasteFromClipboard(): Promise<void> {
    this.errorText = '';
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText() ?? '';
      if (text.trim().length > 0) {
        if (this.isPairing || this.mode !== 'manual') {
          return;
        }
        this.savedHostId = '';
        this.codeInput = text.trim();
        this.appendLog('已从剪贴板读取配对码');
      } else {
        this.errorText = '剪贴板为空';
      }
    } catch (e) {
      this.errorText = '无法读取剪贴板，请手动粘贴。';
    }
  }

  private displayAddress(endpoint: string): string {
    try {
      const address = url.URL.parseURL(endpoint);
      if (['localhost', '127.0.0.1', '[::1]', '0.0.0.0'].includes(address.hostname)) {
        return '';
      }
      return address.host;
    } catch {
      return '';
    }
  }

  private closePairingConnection(): void {
    const attempt = this.activePairing;
    this.activePairing = null;
    if (attempt) {
      if (attempt.rpc.wasInviteAuthSubmitted()) {
        this.pendingOfferAuthSubmitted = true;
        this.inviteGuard.markSubmitted(attempt.rpc.getHost().relay?.resumeToken);
      }
      attempt.rpc.removeListener(attempt.listener);
      attempt.rpc.disconnect();
    }
  }

  private openPairingConnection(offer: PairingOffer, endpoint: string): PairingAttempt {
    this.closePairingConnection();
    const knownHost = HostStore.getInstance().getHosts().find((host) => host.publicKeyB64 === offer.publicKeyB64);
    const advertisedName = offer.hostDescriptor?.machineName?.trim() || '';
    const initialHost: PairedHostRecord = {
      id: knownHost?.id ?? `host_${Date.now().toString(36)}`,
      name: advertisedName || knownHost?.name || this.displayAddress(endpoint) || '远程主机',
      endpoint,
      publicKeyB64: offer.publicKeyB64,
      deviceToken: offer.deviceToken,
      deviceId: offer.pairedDeviceId,
      lastKnownMachineName: advertisedName || undefined,
      lastKnownHostPlatform: offer.hostDescriptor?.platform,
      lastConnected: Date.now(),
      relay: offer.relay
        ? {
            directorUrl: offer.relay.directorUrl,
            cellUrl: offer.relay.cellUrl,
            relayHostId: offer.relay.relayHostId,
            assignmentEpoch: offer.relay.assignmentEpoch,
            resumeToken: offer.relay.inviteToken,
            resumeExpiresAt: offer.relay.inviteExpiresAt
          }
        : undefined
    };

    const rpc = new OrcaRpcClient(initialHost, true);
    const listener: ConnectionListener = {
      onStateChange: (snapshot) => {
        const active = this.activePairing;
        if (active?.rpc === rpc && !active.finalizedHost && this.mode === 'confirm' &&
          this.lookupPhase === 'ready' && !this.isPairing && snapshot.state !== 'connected') {
          this.needsRescan = true;
          this.showProxyGuidance = !rpc.wasInviteAuthSubmitted() && snapshot.lastErrorCode !== 'credential_rejected';
          this.errorText = '连接已断开，请重新扫码。';
          this.closePairingConnection();
        }
      }
    };
    const attempt: PairingAttempt = { rpc, listener };
    this.activePairing = attempt;
    rpc.addListener(listener);
    return attempt;
  }

  private statusText(status: Record<string, Object>, key: string): string {
    const value = status[key];
    return typeof value === 'string' ? value.trim() : '';
  }

  private async readHostStatus(attempt: PairingAttempt): Promise<void> {
    this.appendLog('正在建立加密连接…');
    await attempt.rpc.connect();
    if (this.activePairing !== attempt) {
      return;
    }
    this.appendLog('握手成功，正在读取主机信息…');
    const response = await attempt.rpc.sendRequest('status.get', null, 15000);
    if (this.activePairing !== attempt) {
      return;
    }
    if (!response.ok || !response.result) {
      throw new Error('Host status is unavailable');
    }
    const status = response.result as Record<string, Object>;
    const host = attempt.rpc.getHost();
    const machineName = this.statusText(status, 'machineName') || host.lastKnownMachineName;
    const platform = this.statusText(status, 'hostPlatform') || this.statusText(status, 'platform') ||
      host.lastKnownHostPlatform;
    host.name = machineName || host.name;
    host.lastKnownMachineName = machineName;
    host.lastKnownHostPlatform = platform;
    attempt.status = status;
  }

  private prepareManualPairing(): PairingAttempt | null {
    this.logs = [];
    this.showProxyGuidance = false;
    this.proxyNoticeText = '';
    this.appendLog('正在解析配对码...');
    let offer: PairingOffer;
    try {
      offer = parsePairingCode(this.codeInput.trim());
    } catch {
      this.errorText = '无法识别配对码，请重新复制或扫码。';
      return null;
    }
    const endpoint = this.endpointOverride.trim();
    if (endpoint && !/^wss?:\/\/[^\s/?#]+/i.test(endpoint)) {
      this.errorText = '地址需以 ws:// 或 wss:// 开头。';
      this.addressOpen = true;
      return null;
    }
    const targetEndpoint = endpoint || offer.endpoint;
    const inviteToken = offer.relay?.inviteToken;
    if (this.inviteGuard.isSubmitted(inviteToken)) {
      this.pendingOffer = offer;
      this.pendingEndpoint = targetEndpoint;
      this.pendingOfferAuthSubmitted = true;
      this.errorText = '当前配对码已提交过且可能已失效，请在电脑端重新生成配对码后再试。';
      this.showProxyGuidance = false;
      return null;
    }
    this.pendingOffer = offer;
    this.pendingEndpoint = targetEndpoint;
    this.pendingOfferAuthSubmitted = false;
    return this.openPairingConnection(offer, targetEndpoint);
  }

  private async startPairing(): Promise<void> {
    if (this.isPairing || this.isScanning) {
      return;
    }
    const scanned = this.mode === 'confirm';
    if (this.savedHostId) {
      await this.openHostChat(this.savedHostId, scanned);
      return;
    }
    if (scanned && (this.lookupPhase !== 'ready' || this.needsRescan)) {
      return;
    }
    this.errorText = '';
    const attempt = scanned ? this.activePairing : this.prepareManualPairing();
    if (!attempt) {
      return;
    }

    this.isPairing = true;
    try {
      if (!scanned) {
        await this.readHostStatus(attempt);
      }
      if (this.activePairing !== attempt || !attempt.status) {
        return;
      }
      let finalized = attempt.finalizedHost;
      if (!finalized) {
        const viaRelay = attempt.rpc.getSnapshot().activePath === 'relay';
        const invite = attempt.rpc.getHost().relay?.resumeToken;
        this.appendLog('正在注册 Ed25519 设备密钥...');
        finalized = await attempt.rpc.finalizePairingCredential(attempt.status);
        if (this.activePairing !== attempt) {
          return;
        }
        if (viaRelay && (!finalized.relay?.resumeToken || finalized.relay.resumeToken === invite)) {
          throw new Error('Relay resume credential is unavailable');
        }
        attempt.finalizedHost = finalized;
      }
      finalized.lastConnected = Date.now();
      HostSessionManager.getInstance().disconnectHostIfActive(finalized.id);
      await HostStore.getInstance().upsertHost(finalized);
      if (this.activePairing !== attempt) {
        return;
      }
      V2DrawerStore.getInstance().setLastSelectedHostId(finalized.id);
      this.savedHostId = finalized.id;
      this.pendingOffer = null;
      this.pendingEndpoint = '';
      this.pendingOfferAuthSubmitted = false;
      this.closePairingConnection();
      this.appendLog('配对完成，正在进入工作区...');
      await this.openHostChat(finalized.id, scanned);
    } catch {
      if (this.activePairing === attempt) {
        const errCode = attempt.rpc.getLastErrorCode();
        this.appendLog('连接未完成');
        this.showProxyGuidance = errCode !== 'credential_rejected';
        if (scanned && !attempt.finalizedHost) {
          this.needsRescan = true;
          this.errorText = errCode === 'credential_rejected'
            ? '配对凭据被拒绝，请重新扫码。'
            : '配对未完成，请重新扫码。';
          this.closePairingConnection();
        } else {
          this.errorText = errCode === 'credential_rejected'
            ? '配对凭据无效或已过期，请重新生成配对码。'
            : '配对失败，请检查电脑连接和配对码后重试。';
        }
      }
    } finally {
      if (!scanned && this.activePairing === attempt) {
        this.closePairingConnection();
      }
      this.isPairing = false;
    }
  }

  private back(): void {
    if (this.isPairing) {
      return;
    }
    if (this.mode === 'intro') {
      router.back();
      return;
    }
    this.scanGeneration++;
    this.isScanning = false;
    this.closePairingConnection();
    this.mode = 'intro';
    this.savedHostId = '';
    this.scannedPairedHostId = '';
    this.codeInput = '';
    this.endpointOverride = '';
    this.errorText = '';
    this.logs = [];
    this.detailsOpen = false;
    this.addressOpen = false;
  }

  onBackPress(): boolean {
    if (this.mode === 'intro') {
      return false;
    }
    this.back();
    return true;
  }

  private confirmCode(code: string): void {
    this.savedHostId = '';
    this.scannedPairedHostId = '';
    let offer: PairingOffer;
    try {
      offer = parsePairingCode(code.trim());
    } catch {
      if (this.mode === 'confirm') {
        this.closePairingConnection();
        this.mode = 'intro';
      }
      this.errorText = '无法识别配对码，请重新复制或扫码。';
      return;
    }

    this.codeInput = '';
    this.endpointOverride = '';
    this.mode = 'confirm';
    this.lookupPhase = 'loading';
    this.needsRescan = false;
    this.scannedHostName = '';
    this.scannedPlatform = '';
    this.scannedAddress = this.displayAddress(offer.endpoint);
    this.scannedConnection = offer.relay ? 'Cloud Relay' : '局域网连接';
    this.errorText = '';
    this.proxyNoticeText = '';
    this.showProxyGuidance = false;
    this.logs = [];
    this.pendingOffer = offer;
    this.pendingEndpoint = offer.endpoint;
    this.pendingOfferAuthSubmitted = this.inviteGuard.isSubmitted(offer.relay?.inviteToken);
    if (this.pendingOfferAuthSubmitted) {
      this.needsRescan = true;
      this.lookupPhase = 'error';
      this.errorText = '该配对码已使用过，请在电脑端刷新二维码后重新扫码。';
      return;
    }

    const pairedHost = HostStore.getInstance().getHosts().find((host) => host.publicKeyB64 === offer.publicKeyB64);
    if (pairedHost) {
      this.closePairingConnection();
      const sessions = HostSessionManager.getInstance();
      const snapshot = sessions.getActiveRpc(pairedHost.id)?.getSnapshot();
      const status = sessions.getActiveHostStatus(pairedHost.id);
      const path = snapshot?.state === 'connected' ? snapshot.activePath : (pairedHost.relay ? 'relay' : 'local');
      this.scannedHostName = this.statusText(status, 'machineName') || pairedHost.lastKnownMachineName || pairedHost.name;
      this.scannedPlatform = this.platformLabel(this.statusText(status, 'hostPlatform') ||
        this.statusText(status, 'platform') || pairedHost.lastKnownHostPlatform || offer.hostDescriptor?.platform || '');
      this.scannedAddress = this.displayAddress(pairedHost.endpoint);
      this.scannedConnection = this.connectionLabel(path);
      this.scannedPairedHostId = pairedHost.id;
      this.lookupPhase = 'ready';
      return;
    }

    const attempt = this.openPairingConnection(offer, offer.endpoint);
    this.readHostStatus(attempt).then(() => {
      if (this.activePairing === attempt && attempt.status) {
        const host = attempt.rpc.getHost();
        this.scannedHostName = this.statusText(attempt.status, 'machineName');
        this.scannedPlatform = this.platformLabel(host.lastKnownHostPlatform ?? '');
        const snapshot = attempt.rpc.getSnapshot();
        if (snapshot.state !== 'connected') {
          this.lookupPhase = 'error';
          this.showProxyGuidance = attempt.rpc.getLastErrorCode() !== 'credential_rejected';
          this.closePairingConnection();
          return;
        }
        this.scannedConnection = this.connectionLabel(snapshot.activePath, snapshot.viaProxy);
        this.lookupPhase = 'ready';
      }
    }).catch(() => {
      if (this.activePairing === attempt) {
        const errCode = attempt.rpc.getLastErrorCode();
        this.lookupPhase = 'error';
        this.showProxyGuidance = errCode !== 'credential_rejected';
        if (errCode === 'credential_rejected') {
          this.errorText = '配对凭据无效或已过期，请重新扫码。';
        }
        this.closePairingConnection();
      }
    });
  }

  private connectionLabel(path: string, viaProxy: boolean = false): string {
    if (path === 'relay') {
      return viaProxy ? 'Cloud Relay（代理）' : 'Cloud Relay';
    }
    if (path === 'tailscale') {
      return 'Tailscale';
    }
    return viaProxy ? '远程主机（代理）' : '局域网连接';
  }

  private async openScannedHostSession(): Promise<void> {
    if (this.isPairing || this.isScanning || !this.scannedPairedHostId) {
      return;
    }
    const hostId = this.scannedPairedHostId;
    if (!HostStore.getInstance().getHostById(hostId)) {
      this.scannedPairedHostId = '';
      this.needsRescan = true;
      this.errorText = '本机已无此主机的配对记录，请重新扫码。';
      return;
    }
    await this.openHostChat(hostId, true);
  }

  private async openHostChat(hostId: string, startDraft: boolean): Promise<void> {
    this.isPairing = true;
    this.errorText = '';
    AppStorage.setOrCreate<PairedHostChatRoute>('v2PendingPairChatRoute', { hostId, startDraft });
    const url = 'pages/NativeChatPage';
    try {
      const pageRouter = this.getUIContext().getRouter();
      if (pageRouter.getStateByUrl(url).length > 0) {
        pageRouter.back({ url });
      } else {
        await pageRouter.replaceUrl({ url });
        pageRouter.clear();
      }
    } catch {
      AppStorage.delete('v2PendingPairChatRoute');
      this.errorText = startDraft ? '无法打开新会话，请重试。' : '无法打开会话主页，请重试。';
    } finally {
      this.isPairing = false;
    }
  }

  private platformLabel(platform: string): string {
    switch (platform.toLowerCase()) {
      case 'darwin':
      case 'macos':
        return 'macOS';
      case 'win32':
      case 'windows':
        return 'Windows';
      case 'linux':
        return 'Linux';
      default:
        return platform;
    }
  }

  @Builder
  private buildTopBar() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([this.theme().textPrimary])
      }
      .width(44).height(44)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .accessibilityText('返回')
      .enabled(!this.isPairing)
      .onClick(() => this.back())

      Text(this.mode === 'manual' ? '输入配对码' :
        (this.mode === 'confirm' ? (this.scannedPairedHostId ? '主机信息' : '确认配对') : ''))
        .layoutWeight(1)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme().textPrimary)
        .textAlign(TextAlign.Center)

      Button({ type: ButtonType.Circle }) {
        Image($r('app.media.horca_help')).width(25).height(25).colorFilter(this.theme().accent)
      }
      .width(44).height(44)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .accessibilityText('配对帮助')
      .onClick(() => { this.helpOpen = true; })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 6, bottom: 6 })
  }

  @Builder
  private help() {
    Column({ space: 18 }) {
      Row() {
        Text('如何配对主机？').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
        Blank()
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.theme().textPrimary])
        }
        .width(38).height(38).backgroundColor(this.theme().glassIconBg)
        .accessibilityText('关闭').onClick(() => { this.helpOpen = false; })
      }.width('100%')
      Text('1. 在电脑端打开兼容桌面程序，进入 Settings → Mobile。\n\n2. 在手机上点「扫码配对」，扫描电脑显示的二维码。\n\n3. 如果无法扫码，选择「输入配对码」，粘贴配对码或链接。')
        .lineHeight(24).fontSize(15).fontColor(this.theme().textSecondary)
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 20, bottom: this.navBarHeightVp + 20 })
  }

  @Builder
  private errorHint() {
    if (this.errorText) {
      Text(this.errorText)
        .width('100%').fontColor(this.theme().dangerSoftText).fontSize(14)
        .padding(12).borderRadius(12).backgroundColor(this.theme().dangerSoftBg)
    }
    if (this.proxyNoticeText) {
      Text(this.proxyNoticeText)
        .width('100%').fontColor(this.theme().textSecondary).fontSize(13)
        .padding(10).borderRadius(12).backgroundColor(this.theme().accentSoftBg)
        .textAlign(TextAlign.Center)
    }
    if (this.showProxyGuidance) {
      Button(isProxyConfigUsable(ProxyRoutingPolicy.getInstance().getConfig())
        ? '检查网络代理设置'
        : '无法连接？配置网络代理')
        .fontSize(14)
        .height(40)
        .backgroundColor(Color.Transparent)
        .fontColor(this.theme().accent)
        .enabled(!this.isPairing && !this.isScanning)
        .onClick(() => { this.openProxySettingsFromPair(); })
    }
  }

  @Builder
  private disclosure(label: string, expanded: boolean, toggle: () => void) {
    Row() {
      Text(label).layoutWeight(1).fontSize(15).fontColor(this.theme().textSecondary)
      SymbolGlyph(expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
        .fontSize(14).fontColor([this.theme().textMuted])
    }
    .height(44).width('100%').onClick(toggle)
  }

  @Builder
  private manual() {
    Column({ space: 12 }) {
      Text('从电脑端复制配对码或链接。')
        .width('100%').fontSize(15).fontColor(this.theme().textSecondary).margin({ bottom: 6 })
      Column() {
        TextArea({ text: this.codeInput, placeholder: '输入配对码或粘贴链接' })
          .backgroundColor(Color.Transparent).fontColor(this.theme().textPrimary)
          .placeholderColor(this.theme().textMuted).padding(0).fontSize(15)
          .width('100%').height(120).enabled(!this.isPairing)
          .onChange((text: string) => {
            this.savedHostId = '';
            this.codeInput = text;
            this.errorText = '';
          })
        Row({ space: 5 }) {
          Image($r('app.media.horca_copy')).width(19).height(19).colorFilter(this.theme().accent)
          Text('粘贴').fontColor(this.theme().accent).fontSize(15)
        }
        .alignSelf(ItemAlign.End).height(42).enabled(!this.isPairing)
        .onClick(() => { this.pasteFromClipboard(); })
      }
      .padding(16).width('100%').borderRadius(16)
      .backgroundColor(this.theme().glassCardBg)
      .border({ width: 1, color: this.theme().glassBorder })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))

      this.errorHint()
      this.disclosure('自定义连接地址', this.addressOpen, () => { this.addressOpen = !this.addressOpen; })
      if (this.addressOpen) {
        TextInput({ text: this.endpointOverride, placeholder: '留空使用默认地址' })
          .width('100%').backgroundColor(this.theme().inputBg)
          .fontColor(this.theme().textPrimary).placeholderColor(this.theme().textMuted)
          .fontSize(15).enabled(!this.isPairing)
          .onChange((value: string) => {
            this.savedHostId = '';
            this.endpointOverride = value;
            this.errorText = '';
          })
      }
      if (this.logs.length > 0) {
        this.disclosure('连接详情', this.detailsOpen, () => { this.detailsOpen = !this.detailsOpen; })
        if (this.detailsOpen) {
          Text(this.logs.join('\n')).fontSize(12).lineHeight(19)
            .width('100%').fontColor(this.theme().textSecondary)
        }
      }
      HOrcaAction({
        label: this.isPairing ? '正在连接…' : '连接主机',
        available: this.codeInput.trim().length > 0, busy: this.isPairing,
        action: () => { this.startPairing(); }
      }).margin({ top: 16 })
      Button('改用扫码配对')
        .fontSize(15).height(44).backgroundColor(Color.Transparent)
        .fontColor(this.theme().accent).enabled(!this.isPairing && !this.isScanning)
        .onClick(() => { this.startScanQr(); })
    }
    .padding({ top: 18 })
    .width('100%')
  }

  private scannedHostTitle(): string {
    if (this.lookupPhase === 'loading') {
      return '正在读取主机名称…';
    }
    if (this.lookupPhase === 'error') {
      return '未能读取主机名称';
    }
    return this.scannedHostName || this.scannedAddress || '主机未提供名称';
  }

  @Builder
  private scannedHostCard() {
    Row({ space: 12 }) {
      Stack() {
        if (this.lookupPhase === 'loading') {
          LoadingProgress().width(20).height(20).color(this.theme().accent)
        } else {
          Image($r('app.media.horca_monitor')).width(24).height(24).colorFilter(this.theme().accent)
        }
      }
      .width(44).height(44).borderRadius(13)
      .backgroundColor(this.theme().accentSoftBg)
      .accessibilityLevel('no')

      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Text(this.scannedHostTitle())
            .fontSize(this.lookupPhase === 'loading' ? 19 : 24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.scannedPairedHostId) {
            Text('已连接')
              .fontSize(11).fontWeight(FontWeight.Medium)
              .fontColor(this.theme().greenSoftText)
              .backgroundColor(this.theme().greenSoftBg)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(20)
              .flexShrink(0)
          }
        }
        Text(this.scannedPlatform ? `${this.scannedPlatform} · ${this.scannedConnection}` : this.scannedConnection)
          .fontSize(13).fontColor(this.theme().textMuted)
        if (this.lookupPhase === 'error') {
          Text('请确认电脑端程序正在运行，再重新扫码。')
            .fontSize(13).fontColor(this.theme().textMuted)
        } else if (this.lookupPhase === 'ready' && this.scannedHostName.length > 0 && this.scannedAddress.length > 0) {
          Text(`直连地址 ${this.scannedAddress}`).fontSize(13).fontColor(this.theme().textMuted)
        } else if (this.lookupPhase === 'ready' && !this.scannedHostName && this.scannedAddress) {
          Text('主机未提供名称').fontSize(13).fontColor(this.theme().textMuted)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(16)
    .borderRadius(20)
    .backgroundColor(this.theme().glassCardBg)
    .border({ width: 1, color: this.theme().glassBorder })
    .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
  }

  @Builder
  private landing() {
    Column({ space: 14 }) {
      Blank().layoutWeight(1)
      if (this.mode === 'confirm') {
        Image($r('app.media.horca_pair'))
          .width(150)
          .aspectRatio(1.5)
          .objectFit(ImageFit.Contain)
          .accessibilityLevel('no')
          .margin({ bottom: 2 })
        this.scannedHostCard()
      } else {
        HOrcaHero({ title: '配对主机', subtitle: '在电脑端打开 Settings → Mobile\n扫描页面上的二维码', pairing: true })
      }
      Blank().layoutWeight(1)
      this.errorHint()
      if (this.mode === 'confirm') {
        if (this.lookupPhase === 'error' || this.needsRescan) {
          HOrcaAction({ label: '重新扫码', available: !this.isScanning, action: () => { this.startScanQr(); } })
        } else {
          HOrcaAction({
            label: this.scannedPairedHostId ? '开启会话' : (this.isPairing ? '正在配对…' : '确认并连接'),
            available: this.lookupPhase === 'ready' && !this.isScanning,
            busy: this.isPairing, action: () => {
              if (this.scannedPairedHostId) {
                this.openScannedHostSession();
              } else {
                this.startPairing();
              }
            }
          })
          HOrcaAction({
            label: '重新扫码', primary: false, available: !this.isPairing && !this.isScanning,
            action: () => { this.startScanQr(); }
          })
        }
      } else {
        HOrcaAction({
          label: '扫码配对', available: !this.isScanning, icon: $r('app.media.horca_scan'), action: () => { this.startScanQr(); }
        })
        HOrcaAction({
          label: '输入配对码', primary: false, icon: $r('app.media.horca_key'),
          action: () => {
            this.mode = 'manual';
            this.errorText = '';
          }
        })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 460 })
    .layoutWeight(1)
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme })
      Navigation(this.navStack) {
        Scroll() {
          Column() {
            if (this.mode === 'manual') {
              this.manual()
              Blank()
            } else {
              this.landing()
            }
            Row({ space: 6 }) {
              Image($r('app.media.horca_secure')).width(16).height(16).colorFilter(this.theme().accent)
              Text('端到端加密').fontSize(13).fontColor(this.theme().textMuted)
            }.margin({ top: 28 })
          }
          .width('100%')
          .constraintSize({ minHeight: '100%' })
          .padding({ left: 28, right: 28, bottom: this.navBarHeightVp + 14 })
        }
        .width('100%').height('100%').align(Alignment.Top)
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title({ builder: this.buildTopBar(), height: this.statusBarHeightVp + 66 }, settingsTitleOptions(this.theme().isDark))
      .width('100%').height('100%').backgroundColor(Color.Transparent)
    }
    .width('100%').height('100%').backgroundColor(this.theme().pageBg)
    .bindSheet($$this.helpOpen, this.help(), {
      height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
      systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
    })
  }
}
