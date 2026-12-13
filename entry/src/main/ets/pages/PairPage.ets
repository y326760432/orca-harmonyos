import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { parsePairingCode, PairingOffer } from '../transport/pairing/PairingParser';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { getTheme, ThemePalette } from '../theme/AppTheme';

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
      rpc.disconnect();

      this.statusText = '配对完成，正在进入工作区...';
      this.isPairing = false;
      router.replaceUrl({
        url: 'pages/NativeHostPage',
        params: { hostId: finalized.id }
      });
    } catch (e) {
      rpc.disconnect();
      this.errorText = `配对失败：${(e as Error).message}`;
      this.statusText = '';
      this.isPairing = false;
    }
  }

  build() {
    Column() {
      // Top bar
      Row() {
        Button('返回')
          .fontSize(14)
          .fontColor(this.theme().textSecondary)
          .backgroundColor(this.theme().buttonSecondaryBg)
          .borderRadius(10)
          .height(36)
          .padding({ left: 14, right: 14 })
          .onClick(() => {
            router.back();
          })

        Text('配对桌面主机')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
          .margin({ left: 14 })

        Blank()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 10, bottom: 12 })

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
              .borderRadius(10)
              .onClick(() => {
                this.startScanQr();
              })

            Button('粘贴剪贴板')
              .layoutWeight(1)
              .height(44)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(10)
              .onClick(() => {
                this.pasteFromClipboard();
              })
          }
          .width('100%')

          // Code textarea
          Column({ space: 6 }) {
            Text('配对码 / orca://pair 链接')
              .fontSize(13)
              .fontColor(this.theme().textMuted)

            TextArea({
              placeholder: '粘贴桌面 Orca → Settings → Mobile 中的配对码或 orca://pair?code=...',
              text: this.codeInput
            })
              .height(110)
              .fontSize(13)
              .fontColor(this.theme().textPrimary)
              .placeholderColor(this.theme().textMuted)
              .backgroundColor(this.theme().cardBg)
              .borderRadius(12)
              .border({ width: 1, color: this.theme().border })
              .onChange((val: string) => {
                this.codeInput = val;
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          // Optional endpoint override (helpful for emulator -> host loopback)
          Column({ space: 6 }) {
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
              .backgroundColor(this.theme().cardBg)
              .borderRadius(10)
              .border({ width: 1, color: this.theme().border })
              .onChange((val: string) => {
                this.endpointOverride = val;
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Button(this.isPairing ? '正在连接与握手...' : '连接并配对')
            .width('100%')
            .height(48)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor(this.isPairing ? '#2D3748' : '#238636')
            .borderRadius(12)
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
              .borderRadius(10)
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
            .padding(12)
            .backgroundColor(this.theme().cardBg)
            .borderRadius(10)
            .border({ width: 1, color: this.theme().border })
            .alignItems(HorizontalAlign.Start)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: this.navBarHeightVp + 20 })
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
