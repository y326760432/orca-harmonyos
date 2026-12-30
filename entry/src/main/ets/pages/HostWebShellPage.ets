import { KeyboardAvoidMode, router, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { OrcaRpcClient, RpcConnectionSnapshot } from '../transport/rpc/OrcaRpcClient';
import { ProxyConfigChangeListener, ProxyRoutingPolicy } from '../transport/proxy/ProxyRoutingPolicy';
import { StagedWebBundle, WebBundleManager } from '../transport/web_bundle/WebBundleManager';
import { BridgeSafeAreaInsets, MobileWebShellBridge, NativeBridgeProxy } from '../bridge/MobileWebShellBridge';

interface HostPageParams {
  hostId?: string;
}

@Entry
@Component
struct HostWebShellPage {
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State hostName: string = 'KoraDeck';
  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State stageText: string = '正在建立加密连接...';
  @State progressPercent: number = 0;
  @State errorMessage: string = '';
  @State webOriginUrl: string = '';
  @State showLogs: boolean = false;
  @State logs: string[] = [];

  private webController: webview.WebviewController = new webview.WebviewController();
  private rpcClient: OrcaRpcClient | null = null;
  private bridge: MobileWebShellBridge | null = null;
  private jsProxy: NativeBridgeProxy | null = null;
  private hostRecord: PairedHostRecord | null = null;
  private proxyConfigListener: ProxyConfigChangeListener | null = null;
  private scriptsOnStart: Array<ScriptItem> = [];
  private mainWindow: window.Window | null = null;
  private currentSafeArea: BridgeSafeAreaInsets = { top: 0, right: 0, bottom: 0, left: 0 };
  private currentKeyboardVp: number = 0;

  private setupWindowListeners(): void {
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        this.mainWindow = win;
        try {
          // Use RESIZE mode so the Web viewport shrinks cleanly above the keyboard instead of shifting off-screen
          win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
          const sysAvoid = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
          const navAvoid = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
          this.currentSafeArea = {
            top: sysAvoid.topRect.height > 0 ? Math.round(px2vp(sysAvoid.topRect.height)) : this.statusBarHeightVp,
            right: 0,
            bottom: navAvoid.bottomRect.height > 0 ? Math.round(px2vp(navAvoid.bottomRect.height)) : this.navBarHeightVp,
            left: 0
          };
          this.currentKeyboardVp = 0;
        } catch {
          // ignore if unsupported
        }
      })
      .catch(() => {});
  }

  private removeWindowListeners(): void {
    if (this.mainWindow) {
      this.mainWindow = null;
    }
  }

  aboutToAppear(): void {
    const params = router.getParams() as HostPageParams | undefined;
    const hostId = params?.hostId;
    if (!hostId) {
      this.phase = 'error';
      this.errorMessage = '缺少 hostId 参数';
      return;
    }
    const host = HostStore.getInstance().getHostById(hostId);
    if (!host) {
      this.phase = 'error';
      this.errorMessage = '未找到该主机记录';
      return;
    }
    this.hostRecord = host;
    this.hostName = host.name;
    this.setupWindowListeners();
    if (!this.proxyConfigListener) {
      this.proxyConfigListener = () => {
        if (this.hostRecord) {
          this.bootSession();
        }
      };
      ProxyRoutingPolicy.getInstance().addConfigListener(this.proxyConfigListener);
    }
    this.bootSession();
  }

  aboutToDisappear(): void {
    if (this.proxyConfigListener) {
      ProxyRoutingPolicy.getInstance().removeConfigListener(this.proxyConfigListener);
      this.proxyConfigListener = null;
    }
    this.removeWindowListeners();
    this.teardownSession();
  }

  onPageShow(): void {
    if (this.rpcClient && this.phase === 'ready') {
      this.rpcClient.probeOrReconnect();
    }
  }

  onBackPress(): boolean {
    if (this.phase === 'ready' && this.bridge !== null) {
      return this.bridge.handleSystemBack();
    }
    return false;
  }

  private appendLog(line: string): void {
    const next = [...this.logs, line];
    this.logs = next.length > 80 ? next.slice(next.length - 80) : next;
  }

  private teardownSession(): void {
    if (this.bridge) {
      this.bridge.dispose();
      this.bridge = null;
    }
    if (this.rpcClient) {
      this.rpcClient.disconnect();
      this.rpcClient = null;
    }
  }

  private async bootSession(): Promise<void> {
    if (!this.hostRecord) {
      return;
    }
    this.teardownSession();
    this.phase = 'loading';
    this.errorMessage = '';
    this.progressPercent = 5;
    this.stageText = `正在连接 ${this.hostRecord.endpoint}...`;

    const rpc = new OrcaRpcClient(this.hostRecord);
    rpc.setAutoReconnect(true);
    this.rpcClient = rpc;
    rpc.addListener({
      onLog: (line: string) => {
        this.appendLog(line);
      },
      onStateChange: (snap: RpcConnectionSnapshot) => {
        if (this.bridge) {
          this.bridge.pushConnectionState(snap);
        }
      }
    });

    try {
      await rpc.connect();
      this.progressPercent = 25;
      this.stageText = '正在获取主机状态...';

      const statusResp = await rpc.sendRequest('status.get', null, 15000);
      if (!statusResp.ok || !statusResp.result) {
        throw new Error(statusResp.error ? statusResp.error.message : 'status.get failed');
      }
      const hostStatus = statusResp.result as Record<string, Object>;
      const capabilities = Array.isArray(hostStatus['capabilities'])
        ? (hostStatus['capabilities'] as string[])
        : [];
      if (!capabilities.includes('mobileWeb.bundle.v1')) {
        throw new Error('桌面端未启用 mobileWeb.bundle.v1，请升级桌面端后重试');
      }

      this.hostRecord.lastConnected = Date.now();
      // Silently provision/refresh Cloud Relay resume credential in background if desktop has Relay enabled
      rpc.ensureRelayProvisioned()
        .then((relay) => {
          if (relay && this.hostRecord) {
            this.hostRecord.relay = relay;
            HostStore.getInstance().upsertHost(this.hostRecord).catch(() => {});
          }
        })
        .catch(() => {});
      await HostStore.getInstance().upsertHost(this.hostRecord);

      this.progressPercent = 35;
      this.stageText = '正在同步 Mobile Web Shell...';
      const bundleManager = new WebBundleManager(getContext(this));
      const staged: StagedWebBundle = await bundleManager.fetchAndStageBundle(
        rpc,
        (loaded: number, total: number, stage: string) => {
          this.stageText = stage;
          if (total > 0) {
            this.progressPercent = Math.min(95, 35 + Math.floor((loaded / total) * 60));
          }
        }
      );

      const sessionId = `hm_${Date.now().toString(36)}_${Math.floor(Math.random() * 1e6).toString(36)}`;
      const abilityCtx = getContext(this) as common.UIAbilityContext;
      const bridge = new MobileWebShellBridge(
        sessionId,
        this.webController,
        rpc,
        staged,
        this.hostRecord,
        hostStatus,
        abilityCtx,
        {
          onNavigateBack: () => {
            router.back();
          },
          onPagePainted: () => {
            this.appendLog('Mobile Web Shell first paint completed');
          },
          onFault: (message: string) => {
            this.appendLog(`Web Shell fault: ${message}`);
          }
        }
      );
      this.bridge = bridge;
      bridge.updateLayoutInsets(this.currentSafeArea, this.currentKeyboardVp);
      this.jsProxy = bridge.createJsProxy();
      this.scriptsOnStart = [
        { script: bridge.getBootstrapScript(), scriptRules: ['*'] }
      ];
      this.webOriginUrl = bridge.getOriginUrl();
      this.progressPercent = 100;
      this.phase = 'ready';
    } catch (e) {
      this.phase = 'error';
      this.errorMessage = (e as Error).message;
      this.appendLog(`Boot failed: ${(e as Error).message}`);
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.phase === 'ready' && this.webOriginUrl.length > 0 && this.jsProxy !== null) {
        Web({ src: this.webOriginUrl, controller: this.webController })
          .width('100%')
          .height('100%')
          .backgroundColor('#0D1117')
          .javaScriptAccess(true)
          .domStorageAccess(false)
          .databaseAccess(false)
          .fileAccess(false)
          .geolocationAccess(false)
          .mixedMode(MixedMode.None)
          .keyboardAvoidMode(WebKeyboardAvoidMode.RESIZE_CONTENT)
          .javaScriptOnDocumentStart(this.scriptsOnStart)
          .javaScriptProxy({
            object: this.jsProxy,
            name: '__orcaNativeBridge',
            methodList: ['postMessage'],
            controller: this.webController
          })
          .onInterceptRequest((event) => {
            if (event && this.bridge) {
              return this.bridge.handleInterceptRequest(event.request);
            }
            return null;
          })
          .onConsole((event) => {
            if (event) {
              const msg = event.message.getMessage();
              hilog.info(0xFF00, 'OrcaWeb', '%{public}s', msg);
              this.appendLog(`[WebConsole] ${msg}`);
            }
            return false;
          })
      } else {
        Column({ space: 16 }) {
          Row() {
            Button('返回主机列表')
              .fontSize(14)
              .fontColor('#C9D1D9')
              .backgroundColor('#1E242D')
              .borderRadius(10)
              .height(36)
              .padding({ left: 14, right: 14 })
              .onClick(() => {
                router.back();
              })

            Blank()

            Button(this.showLogs ? '隐藏日志' : '连接日志')
              .fontSize(13)
              .fontColor('#8B95A5')
              .backgroundColor('#151A22')
              .borderRadius(8)
              .height(32)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                this.showLogs = !this.showLogs;
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 10 })

          Column({ space: 12 }) {
            Text(this.hostName)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor('#F0F6FC')

            if (this.phase === 'loading') {
              Progress({ value: this.progressPercent, total: 100, type: ProgressType.Linear })
                .width('80%')
                .color('#58A6FF')
                .backgroundColor('#21262D')

              Text(this.stageText)
                .fontSize(14)
                .fontColor('#8B95A5')
            } else {
              Text(this.errorMessage)
                .fontSize(14)
                .fontColor('#F85149')
                .textAlign(TextAlign.Center)
                .padding(14)
                .backgroundColor('#2A1518')
                .borderRadius(10)
                .width('90%')

              Button('重新连接')
                .width('60%')
                .height(44)
                .fontSize(15)
                .fontColor('#0B0F14')
                .backgroundColor('#E6EDF3')
                .borderRadius(10)
                .onClick(() => {
                  this.bootSession();
                })
            }
          }
          .width('100%')
          .margin({ top: 72 })
          .alignItems(HorizontalAlign.Center)

          if (this.showLogs && this.logs.length > 0) {
            Scroll() {
              Column({ space: 4 }) {
                ForEach(this.logs, (line: string, idx: number) => {
                  Text(line)
                    .fontSize(11)
                    .fontColor('#C9D1D9')
                    .fontFamily('monospace')
                    .width('100%')
                }, (_line: string, idx: number) => `${idx}`)
              }
              .width('100%')
              .padding(12)
              .alignItems(HorizontalAlign.Start)
            }
            .width('92%')
            .layoutWeight(1)
            .backgroundColor('#11161D')
            .borderRadius(10)
            .margin({ bottom: 20 })
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#0D1117')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0D1117')
  }
}
