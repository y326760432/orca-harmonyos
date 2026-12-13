import { AbilityConstant, ConfigurationConstant, errorManager, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { HostStore } from '../storage/HostStore';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { applyWindowSystemBars } from '../theme/AppTheme';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  private handleIncomingWant(want: Want): void {
    if (want.uri && want.uri.toLowerCase().startsWith('orca://pair')) {
      AppStorage.setOrCreate('pendingPairUri', want.uri);
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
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
    try {
      webview.WebviewController.initializeWebEngine();
    } catch (e) {
      hilog.warn(DOMAIN, 'Orca', 'initializeWebEngine failed: %{public}s', (e as Error).message);
    }
    this.handleIncomingWant(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handleIncomingWant(want);
  }

  onForeground(): void {
    HostSessionManager.getInstance().onAppForeground();
  }

  onBackground(): void {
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

  onWindowStageCreate(windowStage: window.WindowStage): void {
    HostStore.getInstance().init(this.context)
      .then(() => {
        const savedScheme = HostStore.getInstance().getColorScheme();
        AppStorage.setOrCreate('colorScheme', savedScheme);
        windowStage.loadContent('pages/Index', (err) => {
          if (err.code) {
            hilog.error(DOMAIN, 'Orca', 'Failed to load content: %{public}s', JSON.stringify(err));
            return;
          }
          this.configureImmersiveWindow(windowStage, savedScheme);
        });
      })
      .catch((e: Error) => {
        hilog.error(DOMAIN, 'Orca', 'HostStore init failed: %{public}s', e.message);
      });
  }
}
