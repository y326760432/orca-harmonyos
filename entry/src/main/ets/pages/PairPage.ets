import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { parsePairingCode, PairingOffer } from '../transport/pairing/PairingParser';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { V2DrawerStore } from '../storage/V2DrawerStore';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import { settingsTitleOptions } from '../components/SettingsTitleBar';
import { HOrcaAction, HOrcaHero } from '../components/HOrcaControls';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';

interface PairPageParams {
  initialCode?: string;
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
  @State mode: 'intro' | 'manual' | 'confirm' = 'intro';
  @State scannedHost: string = '';
  @State helpOpen: boolean = false;
  @State addressOpen: boolean = false;
  @State detailsOpen: boolean = false;
  @State errorText: string = '';
  @State logs: string[] = [];
  private navStack: NavPathStack = new NavPathStack();

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    const params = router.getParams() as PairPageParams | undefined;
    if (params && typeof params.initialCode === 'string' && params.initialCode.length > 0) {
      this.confirmCode(params.initialCode);
    }
  }

  private appendLog(line: string): void {
    this.logs = [...this.logs.slice(-19), line];
  }

  private async startScanQr(): Promise<void> {
    this.errorText = '';
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true
      };
      const result = await scanBarcode.startScanForResult(getContext(this), options);
      if (result && result.originalValue) {
        this.confirmCode(result.originalValue);
      }
    } catch (e) {
      this.errorText = '未能扫码，请重试或输入配对码。';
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
        this.codeInput = text.trim();
        this.appendLog('已从剪贴板读取配对码');
      } else {
        this.errorText = '剪贴板为空';
      }
    } catch (e) {
      this.errorText = '无法读取剪贴板，请手动粘贴。';
    }
  }

  private async startPairing(): Promise<void> {
    if (this.isPairing) {
      return;
    }
    this.errorText = '';
    this.logs = [];
    this.isPairing = true;
    this.appendLog('正在解析配对码...');

    let offer: PairingOffer;
    try {
      offer = parsePairingCode(this.codeInput.trim());
    } catch (e) {
      this.errorText = '无法识别配对码，请重新复制或扫码。';
      this.isPairing = false;
      return;
    }

    const effectiveEndpoint = this.endpointOverride.trim().length > 0
      ? this.endpointOverride.trim()
      : offer.endpoint;

    if (this.endpointOverride.trim() && !/^wss?:\/\/[^\s/?#]+/i.test(effectiveEndpoint)) {
      this.errorText = '地址需以 ws:// 或 wss:// 开头。';
      this.addressOpen = true;
      this.isPairing = false;
      return;
    }

    const hostId = `host_${Date.now().toString(36)}`;
    const defaultName = offer.hostDescriptor?.machineName ?? 'Orca Desktop';
    const initialHost: PairedHostRecord = {
      id: hostId,
      name: defaultName,
      endpoint: effectiveEndpoint,
      publicKeyB64: offer.publicKeyB64,
      deviceToken: offer.deviceToken,
      deviceId: offer.pairedDeviceId,
      lastKnownMachineName: offer.hostDescriptor?.machineName,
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

    const rpc = new OrcaRpcClient(initialHost);
    try {
      this.appendLog('正在建立加密连接…');
      await rpc.connect();

      this.appendLog('握手成功，正在查询主机状态 (status.get)...');
      const statusResp = await rpc.sendRequest('status.get', null, 15000);
      if (!statusResp.ok || !statusResp.result) {
        const msg = statusResp.error ? statusResp.error.message : 'status.get failed';
        throw new Error(msg);
      }
      const statusObj = statusResp.result as Record<string, Object>;
      const machineName = typeof statusObj['machineName'] === 'string'
        ? (statusObj['machineName'] as string)
        : initialHost.name;
      const platform = typeof statusObj['platform'] === 'string'
        ? (statusObj['platform'] as string)
        : initialHost.lastKnownHostPlatform;

      this.appendLog('正在注册 Ed25519 设备密钥...');
      const finalized = await rpc.finalizePairingCredential(statusObj);
      finalized.name = machineName;
      finalized.lastKnownMachineName = machineName;
      finalized.lastKnownHostPlatform = platform;
      finalized.lastConnected = Date.now();

      await HostStore.getInstance().upsertHost(finalized);
      V2DrawerStore.getInstance().setLastSelectedHostId(finalized.id);
      AppStorage.setOrCreate('v2PendingHostId', finalized.id);
      rpc.disconnect();

      this.appendLog('配对完成，正在进入工作区...');
      this.isPairing = false;
      const stackLen = Number(router.getLength());
      if (!isNaN(stackLen) && stackLen > 1) {
        router.back();
      } else {
        router.replaceUrl({
          url: 'pages/NativeChatPage'
        });
      }
    } catch (e) {
      rpc.disconnect();
      this.errorText = '配对失败，请检查电脑连接和配对码后重试。';
      this.appendLog('连接未完成');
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
    this.mode = 'intro';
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
    try {
      const offer = parsePairingCode(code.trim());
      this.scannedHost = offer.hostDescriptor?.machineName || 'Orca Desktop';
      this.codeInput = code.trim();
      this.endpointOverride = '';
      this.mode = 'confirm';
      this.errorText = '';
      this.logs = [];
    } catch {
      if (this.mode === 'confirm') {
        this.mode = 'intro';
        this.codeInput = '';
        this.scannedHost = '';
      }
      this.errorText = '无法识别配对码，请重新复制或扫码。';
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

      Text(this.mode === 'manual' ? '输入配对码' : (this.mode === 'confirm' ? '确认配对' : ''))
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
      Text('1. 在电脑上打开 Orca，进入 Settings → Mobile。\n\n2. 在手机上点「扫码配对」，扫描电脑显示的二维码。\n\n3. 如果无法扫码，选择「输入配对码」，粘贴配对码或链接。')
        .lineHeight(24).fontSize(15).fontColor(this.theme().textSecondary)
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 8, bottom: this.navBarHeightVp + 20 })
  }

  @Builder
  private errorHint() {
    if (this.errorText) {
      Text(this.errorText)
        .width('100%').fontColor(this.theme().dangerSoftText).fontSize(14)
        .padding(12).borderRadius(12).backgroundColor(this.theme().dangerSoftBg)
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
      Text('从电脑端 Orca 复制配对码或链接。')
        .width('100%').fontSize(15).fontColor(this.theme().textSecondary).margin({ bottom: 6 })
      Column() {
        TextArea({ text: this.codeInput, placeholder: '输入配对码或粘贴链接' })
          .backgroundColor(Color.Transparent).fontColor(this.theme().textPrimary)
          .placeholderColor(this.theme().textMuted).padding(0).fontSize(15)
          .width('100%').height(120).enabled(!this.isPairing)
          .onChange((text: string) => {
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
      .padding(16).width('100%').borderRadius(24)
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
        .fontColor(this.theme().accent).enabled(!this.isPairing)
        .onClick(() => { this.startScanQr(); })
    }
    .padding({ top: 18 })
    .width('100%')
  }

  @Builder
  private landing() {
    Column({ space: 14 }) {
      Blank().layoutWeight(1)
      if (this.mode === 'confirm') {
        HOrcaHero({ title: this.scannedHost, subtitle: '请确认这是你要连接的电脑。', pairing: true })
      } else {
        HOrcaHero({ title: '配对主机', subtitle: '在电脑端 Orca 打开 Settings → Mobile\n扫描页面上的二维码', pairing: true })
      }
      Blank().layoutWeight(1)
      this.errorHint()
      if (this.mode === 'confirm') {
        HOrcaAction({
          label: this.isPairing ? '正在连接…' : '确认并连接',
          busy: this.isPairing, action: () => { this.startPairing(); }
        })
        HOrcaAction({ label: '重新扫码', primary: false, available: !this.isPairing, action: () => { this.startScanQr(); } })
      } else {
        HOrcaAction({ label: '扫码配对', icon: $r('app.media.horca_scan'), action: () => { this.startScanQr(); } })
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
      height: SheetSize.FIT_CONTENT, showClose: false, dragBar: true, preferType: SheetType.BOTTOM,
      systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
    })
  }
}
