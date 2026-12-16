import { AbilityConstant, ConfigurationConstant, errorManager, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { HostStore } from '../storage/HostStore';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { NativeChatRouteParams } from '../services/OrcaModels';
import { applyWindowSystemBars, applyWindowThemeForContext } from '../theme/AppTheme';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  private pendingWant?: Want;
  private ready: boolean = false;
  private foreground: boolean = false;
  private starting: boolean = false;
  private stage?: window.WindowStage;

  private readWantParamStr(params: Record<string, Object> | undefined, key: string): string {
    if (!params) {
      return '';
    }
    const v = params[key];
    return typeof v === 'string' ? v : '';
  }

  private handleIncomingWant(want: Want): void {
    if (want.uri && want.uri.toLowerCase().startsWith('orca://pair')) {
      AppStorage.setOrCreate('pendingPairUri', want.uri);
    }
    const params = want.parameters as Record<string, Object> | undefined;
    const target = this.readWantParamStr(params, 'orcaNotifyTarget');
    if (target === 'chat' || target === 'host') {
      const hostId = this.readWantParamStr(params, 'hostId');
      if (hostId.length > 0) {
        const sessionId = this.readWantParamStr(params, 'sessionId');
        const terminalHandle = this.readWantParamStr(params, 'terminalHandle');
        const tabId = this.readWantParamStr(params, 'tabId');
        const rawKind = this.readWantParamStr(params, 'kind');
        const kind: 'agent-chat' | 'terminal' =
          rawKind === 'terminal' || (sessionId.length === 0 && terminalHandle.length > 0) ? 'terminal' : 'agent-chat';
        const routeParams: NativeChatRouteParams = {
          hostId,
          kind,
          title: this.readWantParamStr(params, 'sessionTitle') || (kind === 'terminal' ? '终端会话' : 'Agent 对话'),
          worktreeId: this.readWantParamStr(params, 'worktreeId'),
          worktreeSelector: this.readWantParamStr(params, 'worktreeSelector'),
          worktreeName: this.readWantParamStr(params, 'worktreeName'),
          worktreePath: this.readWantParamStr(params, 'worktreePath'),
          repoName: this.readWantParamStr(params, 'repoName'),
          sessionId,
          terminalHandle,
          tabId,
          agent: this.readWantParamStr(params, 'agent') || 'Agent'
        };
        const wrapped: Record<string, Object> = {
          'params': routeParams as Object,
          'nonce': Date.now()
        };
        AppStorage.setOrCreate('pendingNotificationChatJson', JSON.stringify(wrapped));
      }
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.pendingWant = want;
    this.context.eventHub.on('horca.acceptNotice', this.acceptNotice);
    this.context.eventHub.on('horca.checkNotice', this.checkNotice);
    this.context.eventHub.on('horca.declineNotice', this.discardPendingWant);
    try {
      errorManager.on('error', {
        onUnhandledException: (errMsg: string) => {
          hilog.error(0xFF00, 'OrcaCrash', 'UnhandledException: %{public}s', errMsg);
        },
        onException: (errObj: Error) => {
          hilog.error(
            0xFF00,
            'OrcaCrash',
            'Exception: %{public}s | %{public}s',
            errObj.message ?? '',
            errObj.stack ?? ''
          );
        }
      });
    } catch (e) {
      hilog.warn(DOMAIN, 'Orca', 'errorManager.on failed: %{public}s', (e as Error).message);
    }
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (e) {
      hilog.warn(DOMAIN, 'Orca', 'setColorMode failed: %{public}s', (e as Error).message);
    }
  }

  private startServices(): void {
    if (this.ready) {
      return;
    }
    LocalNotificationService.getInstance().setAbilityContext(this.context);
    LocalNotificationService.getInstance().setForegroundState(this.foreground);
    try {
      webview.WebviewController.initializeWebEngine();
    } catch (e) {
      hilog.warn(DOMAIN, 'Orca', 'initializeWebEngine failed: %{public}s', (e as Error).message);
    }
    this.ready = true;
    if (this.pendingWant) {
      this.handleIncomingWant(this.pendingWant);
      this.pendingWant = undefined;
    }
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (this.ready) {
      this.handleIncomingWant(want);
    } else {
      this.pendingWant = want;
    }
  }

  onForeground(): void {
    this.foreground = true;
    if (!this.ready) {
      return;
    }
    LocalNotificationService.getInstance().setForegroundState(true);
    HostSessionManager.getInstance().onAppForeground();
  }

  onBackground(): void {
    this.foreground = false;
    if (!this.ready) {
      return;
    }
    LocalNotificationService.getInstance().setForegroundState(false);
    HostSessionManager.getInstance().onAppBackground();
  }

  private configureImmersiveWindow(windowStage: window.WindowStage, scheme: string): void {
    AppStorage.setOrCreate('colorScheme', scheme);
    AppStorage.setOrCreate('statusBarHeightVp', 36);
    AppStorage.setOrCreate('navBarHeightVp', 24);
    AppStorage.setOrCreate('keyboardVisible', false);

    windowStage.getMainWindow()
      .then((win: window.Window) => {
        win.setWindowLayoutFullScreen(true).catch(() => {});
        applyWindowSystemBars(win, scheme);

        const updateInsets = (): void => {
          try {
            const uiCtx = win.getUIContext();
            const sysArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
            const navArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
            const topPx = sysArea.topRect.height;
            const bottomPx = navArea.bottomRect.height;
            const topVp = topPx > 0 ? Math.ceil(uiCtx.px2vp(topPx)) : 0;
            const bottomVp = bottomPx > 0 ? Math.ceil(uiCtx.px2vp(bottomPx)) : 0;
            AppStorage.setOrCreate('statusBarHeightVp', topVp);
            AppStorage.setOrCreate('navBarHeightVp', bottomVp);
          } catch {
            // keep defaults
          }
        };

        updateInsets();

        try {
          win.on('avoidAreaChange', () => {
            updateInsets();
          });
        } catch {
          // ignore
        }

        try {
          win.on('keyboardHeightChange', (heightPx: number) => {
            AppStorage.setOrCreate('keyboardVisible', heightPx > 0);
          });
        } catch {
          // ignore
        }
      })
      .catch((e: Error) => {
        hilog.warn(DOMAIN, 'Orca', 'configureImmersiveWindow failed: %{public}s', e.message);
      });
  }

  private discardPendingWant = (): void => {
    this.pendingWant = undefined;
  };

  private acceptNotice = (): void => {
    if (AppStorage.get<string>('startupPhase') === 'notice') {
      this.continueStartup(true);
    }
  };

  private checkNotice = (): void => {
    this.continueStartup(false);
  };

  private async continueStartup(accept: boolean): Promise<void> {
    const stage = this.stage;
    if (!stage || this.starting) {
      return;
    }
    this.starting = true;
    AppStorage.setOrCreate('startupPhase', 'loading');
    try {
      const store = HostStore.getInstance();
      await store.init(this.context);
      if (this.stage !== stage) {
        return;
      }
      const scheme = store.getColorScheme(this.systemScheme());
      applyWindowThemeForContext(this.context, scheme);
      if (accept) {
        await store.acceptNotice();
      }
      if (!store.hasAcceptedNotice()) {
        AppStorage.setOrCreate('startupPhase', 'notice');
        return;
      }
      const win = await stage.getMainWindow();
      if (this.stage === stage) {
        this.startServices();
        await win.getUIContext().getRouter().replaceUrl({ url: 'pages/NativeChatPage' });
      }
    } catch {
      hilog.error(DOMAIN, 'Orca', 'Startup failed');
      AppStorage.setOrCreate('startupPhase', 'error');
    } finally {
      this.starting = false;
    }
  }

  private systemScheme(): 'dark' | 'light' {
    return this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? 'dark' : 'light';
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stage = windowStage;
    AppStorage.setOrCreate('startupPhase', 'loading');
    this.configureImmersiveWindow(windowStage, this.systemScheme());
    windowStage.loadContent('pages/FirstRunPage', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'Orca', 'Failed to load startup page: %{public}d', err.code);
        return;
      }
    });
  }

  onWindowStageDestroy(): void {
    this.stage = undefined;
  }

  onDestroy(): void {
    this.context.eventHub.off('horca.acceptNotice', this.acceptNotice);
    this.context.eventHub.off('horca.checkNotice', this.checkNotice);
    this.context.eventHub.off('horca.declineNotice', this.discardPendingWant);
  }
}
