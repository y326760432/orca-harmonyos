import { LengthMetrics, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { parsePairingCode, PairingOffer } from '../transport/pairing/PairingParser';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { V2DrawerStore } from '../storage/V2DrawerStore';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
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

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }
  @State endpointOverride: string = '';
  @State isPairing: boolean = false;
  @State statusText: string = '';
  @State errorText: string = '';
  @State logs: string[] = [];
  private navStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    const params = router.getParams() as PairPageParams | undefined;
    if (params && typeof params.initialCode === 'string' && params.initialCode.length > 0) {
      this.codeInput = params.initialCode;
    }
  }

  private appendLog(line: string): void {
    this.logs = [...this.logs, line];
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
        this.codeInput = result.originalValue;
        this.appendLog('扫码成功，已填入配对码');
      }
    } catch (e) {
      this.errorText = `扫码不可用（模拟器请直接粘贴配对码）：${(e as Error).message}`;
    }
  }

  private async pasteFromClipboard(): Promise<void> {
    this.errorText = '';
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText() ?? '';
      if (text.trim().length > 0) {
        this.codeInput = text.trim();
        this.appendLog('已从剪贴板读取配对码');
      } else {
        this.errorText = '剪贴板为空';
      }
    } catch (e) {
      this.errorText = `读取剪贴板失败：${(e as Error).message}`;
    }
  }

  private async startPairing(): Promise<void> {
    if (this.isPairing) {
      return;
    }
    this.errorText = '';
    this.logs = [];
    this.isPairing = true;
    this.statusText = '正在解析配对码...';

    let offer: PairingOffer;
    try {
      offer = parsePairingCode(this.codeInput);
    } catch (e) {
      this.errorText = (e as Error).message;
      this.statusText = '';
      this.isPairing = false;
      return;
    }

    const effectiveEndpoint = this.endpointOverride.trim().length > 0
      ? this.endpointOverride.trim()
      : offer.endpoint;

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
    rpc.addListener({
      onLog: (line: string) => {
        this.appendLog(line);
      }
    });

    try {
      this.statusText = `正在 E2EE v2 握手连接 ${effectiveEndpoint}...`;
      await rpc.connect();

      this.statusText = '握手成功，正在查询主机状态 (status.get)...';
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

      this.statusText = '正在注册 Ed25519 设备密钥...';
      const finalized = await rpc.finalizePairingCredential(statusObj);
      finalized.name = machineName;
      finalized.lastKnownMachineName = machineName;
      finalized.lastKnownHostPlatform = platform;
      finalized.lastConnected = Date.now();

      await HostStore.getInstance().upsertHost(finalized);
      V2DrawerStore.getInstance().setLastSelectedHostId(finalized.id);
      AppStorage.setOrCreate('v2PendingHostId', finalized.id);
      rpc.disconnect();

      this.statusText = '配对完成，正在进入工作区...';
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
      this.errorText = `配对失败：${(e as Error).message}`;
      this.statusText = '';
      this.isPairing = false;
    }
  }

  @Builder
  private buildTopBar() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(18)
          .fontColor([this.theme().textPrimary])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .onClick(() => {
        router.back();
      })

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.pc'))
          .fontSize(16)
          .fontColor([this.theme().accentSoftText])
        Text('配对桌面主机')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
      }
      .height(40)
      .padding({ left: 16, right: 18 })
      .borderRadius(20)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingCapsule(this.theme().isDark))
      .alignItems(VerticalAlign.Center)

      Blank()
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Stack() {
      // Unified HarmonyOS Immersive Light seamless atmospheric backdrop
      CalmLightBackdrop({ colorScheme: this.colorScheme })

      Navigation(this.navStack) {
        Scroll() {
          Column({ space: 14 }) {
            // Quick actions
            Row({ space: 10 }) {
              Button('扫码配对 (真机)')
                .layoutWeight(1)
                .height(44)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().buttonPrimaryText)
                .backgroundColor(this.theme().buttonPrimaryBg)
                .border({ width: 1, color: '#4DFFFFFF' })
                .borderRadius(14)
                .shadow({
                  radius: 14,
                  color: this.theme().isDark ? '#451D6CF2' : '#2E1D6CF2',
                  offsetX: 0,
                  offsetY: 4
                })
                .onClick(() => {
                  this.startScanQr();
                })

              Button('粘贴剪贴板')
                .layoutWeight(1)
                .height(44)
                .fontSize(14)
                .fontColor(this.theme().textPrimary)
                .backgroundColor(Color.Transparent)
                .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
                .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
                .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
                .borderRadius(14)
                .onClick(() => {
                  this.pasteFromClipboard();
                })
            }
            .width('100%')

            // Code textarea glass card
            Column({ space: 8 }) {
              Text('配对码 / orca://pair 链接')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textSecondary)

              TextArea({
                placeholder: '粘贴桌面 Orca → Settings → Mobile 中的配对码或 orca://pair?code=...',
                text: this.codeInput
              })
                .height(110)
                .fontSize(13)
                .fontColor(this.theme().textPrimary)
                .placeholderColor(this.theme().textMuted)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .onChange((val: string) => {
                  this.codeInput = val;
                })
            }
            .width('100%')
            .padding(14)
            .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
            .borderRadius(18)
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
            .alignItems(HorizontalAlign.Start)

            // Optional endpoint override glass card
            Column({ space: 8 }) {
              Text('自定义 Endpoint（可选，模拟器联调本机可填 ws://<宿主机IP>:6768）')
                .fontSize(12)
                .fontColor(this.theme().textMuted)

              TextInput({
                placeholder: '留空则使用配对码内默认地址',
                text: this.endpointOverride
              })
                .height(44)
                .fontSize(13)
                .fontColor(this.theme().textPrimary)
                .placeholderColor(this.theme().textMuted)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .onChange((val: string) => {
                  this.endpointOverride = val;
                })
            }
            .width('100%')
            .padding(14)
            .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
            .borderRadius(18)
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
            .alignItems(HorizontalAlign.Start)

            Button(this.isPairing ? '正在连接与握手...' : '连接并配对')
              .width('100%')
              .height(48)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .backgroundColor(this.isPairing ? '#2D3748' : '#238636')
              .border({ width: 1, color: '#4DFFFFFF' })
              .borderRadius(14)
              .enabled(!this.isPairing && this.codeInput.trim().length > 0)
              .onClick(() => {
                this.startPairing();
              })

            if (this.statusText.length > 0) {
              Text(this.statusText)
                .fontSize(13)
                .fontColor(this.theme().accentSoftText)
                .width('100%')
            }

            if (this.errorText.length > 0) {
              Text(this.errorText)
                .fontSize(13)
                .fontColor(this.theme().dangerSoftText)
                .width('100%')
                .padding(12)
                .backgroundColor(this.theme().dangerSoftBg)
                .borderRadius(12)
            }

            if (this.logs.length > 0) {
              Column({ space: 4 }) {
                Text('握手日志')
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
                  .margin({ bottom: 4 })

                ForEach(this.logs, (line: string, idx: number) => {
                  Text(line)
                    .fontSize(11)
                    .fontColor(this.theme().textSecondary)
                    .fontFamily('monospace')
                    .width('100%')
                }, (_line: string, idx: number) => `${idx}`)
              }
              .width('100%')
              .padding(14)
              .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
              .borderRadius(16)
              .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
              .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: this.navBarHeightVp + 20 })
        }
        .width('100%')
        .height('100%')
        .align(Alignment.Top)
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title(
        { builder: this.buildTopBar(), height: this.statusBarHeightVp + 66 },
        {
          barStyle: BarStyle.STANDARD,
          backgroundColor: Color.Transparent,
          paddingStart: LengthMetrics.vp(0),
          paddingEnd: LengthMetrics.vp(0),
          systemMaterial: ImmersiveMaterialHelper.floatingButton(this.theme().isDark)
        }
      )
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
