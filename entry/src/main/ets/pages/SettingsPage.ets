import { bundleManager, common, Want } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { HostStore } from '../storage/HostStore';
import { V2DrawerStore } from '../storage/V2DrawerStore';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { formatProxySummary } from '../transport/proxy/ProxyConfig';
import { ProxyRoutingPolicy } from '../transport/proxy/ProxyRoutingPolicy';
import { applyWindowThemeForContext, getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { SettingsTitleBar, settingsTitleOptions } from '../components/SettingsTitleBar';

interface SettingsRouteParams {
  hostId: string;
}

interface HostedPrivacyItem {
  title: string;
  url: string;
}

@Entry
@Component
struct SettingsPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @StorageProp('smartGripUnavailable') smartGripUnavailable: boolean =
    !canIUse('SystemCapability.MultimodalAwareness.Motion');
  @State showCache: boolean = false;
  @State showPrivacy: boolean = false;
  @State privacyLoading: boolean = false;
  @State privacyError: string = '';
  @State hostedPrivacyLinks: HostedPrivacyItem[] = [];
  @State showAbout: boolean = false;
  @State appVersion: string = '';
  @State securityExpanded: boolean = false;
  @State notificationsEnabled: boolean = true;
  @State bgKeepAliveEnabled: boolean = true;
  @State smartGripEnabled: boolean = true;
  @State proxySummary: string = '未开启';
  @State systemNotifyGranted: boolean = false;
  @State notifyStatusHint: string = '';
  private navStack: NavPathStack = new NavPathStack();

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.notificationsEnabled = HostStore.getInstance().getNotificationsEnabled();
    this.bgKeepAliveEnabled = HostStore.getInstance().getBackgroundKeepAliveEnabled();
    this.smartGripEnabled = HostStore.getInstance().getSmartGripEnabled();
    this.refreshProxySummary();
    this.loadAppVersion();
    this.refreshSystemNotifyPermission();
  }

  private refreshProxySummary(): void {
    this.proxySummary = formatProxySummary(ProxyRoutingPolicy.getInstance().getConfig());
  }

  private loadAppVersion(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info && typeof info.versionName === 'string' && info.versionName.trim().length > 0) {
        this.appVersion = info.versionName.trim();
        return;
      }
    } catch {
      // ignore
    }
    this.appVersion = '1.0.1';
  }

  onPageShow(): void {
    this.refreshProxySummary();
    this.refreshSystemNotifyPermission();
  }

  private async refreshSystemNotifyPermission(): Promise<void> {
    this.systemNotifyGranted = await LocalNotificationService.getInstance().isNotificationPermissionGranted();
  }

  private showToast(msg: string): void {
    try {
      promptAction.showToast({ message: msg, duration: 2200 });
    } catch {
      // ignore
    }
  }

  private async toggleScheme(scheme: 'dark' | 'light'): Promise<void> {
    applyWindowThemeForContext(getContext(this), scheme);
    await HostStore.getInstance().setColorScheme(scheme);
  }

  private async handleToggleNotifications(isOn: boolean): Promise<void> {
    this.notificationsEnabled = isOn;
    await HostStore.getInstance().setNotificationsEnabled(isOn);
    if (isOn) {
      const granted = await LocalNotificationService.getInstance().requestNotificationPermission(true);
      this.systemNotifyGranted = granted;
      if (!granted) {
        this.notifyStatusHint = '系统通知权限未开启，请在手机「设置 → 通知 → KoraDeck」中允许横幅与提醒';
      } else {
        this.notifyStatusHint = '已开启任务完成与确认提醒';
      }
    } else {
      await LocalNotificationService.getInstance().stopBackgroundKeepAlive();
      this.notifyStatusHint = '已关闭本地通知提醒';
    }
  }

  private async handleToggleBgKeepAlive(isOn: boolean): Promise<void> {
    this.bgKeepAliveEnabled = isOn;
    await HostStore.getInstance().setBackgroundKeepAliveEnabled(isOn);
    if (!isOn) {
      await LocalNotificationService.getInstance().stopBackgroundKeepAlive();
    }
    this.showToast(isOn ? '已开启按需后台保活' : '已关闭后台保活');
  }

  private async handleToggleSmartGrip(isOn: boolean): Promise<void> {
    this.smartGripEnabled = isOn;
    await HostStore.getInstance().setSmartGripEnabled(isOn);
    this.showToast(isOn ? '已开启智感握姿' : '已关闭智感握姿，按钮固定在左侧');
  }

  private async handleRequestPermission(): Promise<void> {
    const granted = await LocalNotificationService.getInstance().requestNotificationPermission(true);
    this.systemNotifyGranted = granted;
    if (granted) {
      this.notifyStatusHint = '系统通知权限已开启';
      this.showToast('通知权限已授权');
    } else {
      this.notifyStatusHint = '请前往手机「设置 → 通知 → KoraDeck」手动开启允许通知与横幅';
      this.showToast('未获得系统通知权限');
    }
  }

  private async handleSendTestNotification(): Promise<void> {
    const ok = await LocalNotificationService.getInstance().sendTestNotification();
    await this.refreshSystemNotifyPermission();
    if (ok) {
      this.notifyStatusHint = '测试通知已发送，请查看顶部横幅或通知栏';
      this.showToast('测试通知已发送');
    } else {
      this.notifyStatusHint = '发送失败：请先在系统设置中允许 KoraDeck 发送通知';
      this.showToast('通知权限未开启');
    }
  }

  private clearLocalCache(): void {
    try {
      const bundleDir = `${getContext(this).filesDir}/orca-web-bundles`;
      if (fs.accessSync(bundleDir)) {
        fs.rmdirSync(bundleDir);
      }
      const imgDir = `${getContext(this).cacheDir}/orca-chat-images`;
      if (fs.accessSync(imgDir)) {
        fs.rmdirSync(imgDir);
      }
      const stagingDir = `${getContext(this).cacheDir}/orca-upload-staging`;
      if (fs.accessSync(stagingDir)) {
        fs.rmdirSync(stagingDir);
      }
      this.showToast('已清除本地缓存');
    } catch (e) {
      this.showToast('清除缓存失败，请重试');
    }
  }

  private openAgentUsage(): void {
    const params = router.getParams() as SettingsRouteParams | undefined;
    const hosts = HostStore.getInstance();
    const savedId = V2DrawerStore.getInstance().getLastSelectedHostId();
    const hostId = params?.hostId || hosts.getHostById(savedId)?.id || hosts.getHosts()[0]?.id || '';
    router.pushUrl({ url: 'pages/AgentUsagePage', params: { hostId } }).catch(() => {
      this.showToast('无法打开账号与用量');
    });
  }

  private openProxySettings(): void {
    router.pushUrl({ url: 'pages/ProxySettingsPage', params: { from: 'settings' } }).catch(() => {
      this.showToast('无法打开网络代理设置');
    });
  }

  @Builder
  private buildTopBar() {
    SettingsTitleBar({ title: '设置' })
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
  private swatch(scheme: 'light' | 'dark') {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        Image($r('app.media.horca_tide'))
          .width('100%').height('100%').objectFit(ImageFit.Fill)
          .opacity(scheme === 'light' ? 1 : 0.55)
        Image(scheme === 'light' ? $r('app.media.horca_light') : $r('app.media.horca_dark'))
          .colorFilter(Color.White).width(19).height(19).margin(10)
      }
      .width('100%')
      .height(68)
      .linearGradient({
        angle: 140,
        colors: scheme === 'light'
          ? [['#85C5FF', 0], ['#EBEAFF', 0.62], ['#96A4FA', 1]]
          : [['#1E4179', 0], ['#0B1535', 0.7]]
      })
      .borderRadius(12)
      .border({ width: 2, color: this.colorScheme === scheme ? this.theme().accent : Color.Transparent })
      .clip(true)
      Row() {
        Text(scheme === 'light' ? '浅色' : '深色')
          .fontSize(14).fontColor(this.theme().textPrimary).layoutWeight(1)
        Stack() {
          if (this.colorScheme === scheme) {
            Image($r('app.media.horca_check')).width(14).height(14).colorFilter(this.theme().buttonPrimaryText)
          }
        }
        .width(17).height(17).borderRadius(9)
        .backgroundColor(this.colorScheme === scheme ? this.theme().accent : Color.Transparent)
        .border({ width: 1, color: this.colorScheme === scheme ? this.theme().accent : this.theme().textMuted })
      }.width('100%')
    }
    .layoutWeight(1)
    .accessibilityGroup(true)
    .accessibilityText((scheme === 'light' ? '浅色' : '深色') + (this.colorScheme === scheme ? '，已选中' : ''))
    .onClick(() => { this.toggleScheme(scheme); })
  }

  @Builder
  private rowLabel(icon: Resource, title: string) {
    Image(icon)
      .colorFilter(this.theme().accent)
      .width(30).height(30).padding(5.5)
      .borderRadius(10).backgroundColor(this.theme().accentSoftBg)
      .accessibilityLevel('no')
    Text(title).fontSize(15).fontColor(this.theme().textPrimary).layoutWeight(1)
  }

  @Builder
  private rule() {
    Divider().strokeWidth(1).color(this.theme().divider).margin({ left: 42 })
  }

  @Builder
  private switchRow(icon: Resource, title: string, value: boolean, enabled: boolean,
    update: (next: boolean) => void) {
    Row({ space: 12 }) {
      this.rowLabel(icon, title)
      Toggle({ type: ToggleType.Switch, isOn: value })
        .selectedColor(this.theme().accent)
        .switchPointColor(value ? this.theme().buttonPrimaryText : Color.White)
        .enabled(enabled)
        .accessibilityText(title)
        .onChange(update)
    }
    .width('100%').constraintSize({ minHeight: 52 })
  }

  @Builder
  private linkRow(icon: Resource, title: string, action: () => void, hint: string = '') {
    Row({ space: 12 }) {
      this.rowLabel(icon, title)
      if (hint.length > 0) {
        Text(hint).fontSize(13).fontColor(this.theme().accent)
      }
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.theme().textMuted])
    }
    .width('100%').constraintSize({ minHeight: 52 })
    .accessibilityGroup(true)
    .onClick(action)
  }

  @Builder
  private proxyLinkRow() {
    Row({ space: 12 }) {
      this.rowLabel($r('app.media.horca_globe'), '网络代理')
      Text(this.proxySummary).fontSize(13).fontColor(this.theme().accent)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.theme().textMuted])
    }
    .width('100%').constraintSize({ minHeight: 52 })
    .accessibilityGroup(true)
    .onClick(() => { this.openProxySettings(); })
  }

  @Builder
  private sheetHeader(label: string, close: () => void) {
    Row() {
      Text(label).fontSize(20).fontColor(this.theme().textPrimary).fontWeight(FontWeight.Bold)
      Blank()
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.theme().textPrimary])
      }
      .width(38).height(38).backgroundColor(this.theme().glassIconBg)
      .accessibilityText('关闭').onClick(close)
    }.width('100%')
  }

  @Builder
  private cacheSheet() {
    Column({ space: 18 }) {
      this.sheetHeader('清除本地缓存？', () => { this.showCache = false; })
      Text('将移除本机缓存的图片和临时文件，主机上的文件不受影响。')
        .fontSize(15).lineHeight(24).fontColor(this.theme().textSecondary)
      Row({ space: 12 }) {
        Button('取消').height(44).layoutWeight(1)
          .backgroundColor(this.theme().buttonSecondaryBg).fontColor(this.theme().textPrimary)
          .onClick(() => { this.showCache = false; })
        Button('清除').height(44).layoutWeight(1)
          .backgroundColor(this.theme().dangerSoftBg).fontColor(this.theme().dangerSoftText)
          .onClick(() => {
            this.showCache = false;
            this.clearLocalCache();
          })
      }.width('100%')
    }
    .width('100%').padding({ left: 20, right: 20, top: 20, bottom: this.navBarHeightVp + 16 })
  }

  private loadHostedPrivacyInfo(): void {
    this.privacyLoading = true;
    this.privacyError = '';
    this.hostedPrivacyLinks = [];
    try {
      if (!canIUse('SystemCapability.AppGalleryService.PrivacyManager')) {
        this.privacyError = '当前环境未启用华为隐私托管服务。';
        this.privacyLoading = false;
        return;
      }
      const info = privacyManager.getAppPrivacyMgmtInfo();
      const items: HostedPrivacyItem[] = [];
      if (info && Array.isArray(info.privacyInfo)) {
        for (let i = 0; i < info.privacyInfo.length; i++) {
          const link = info.privacyInfo[i];
          const url = typeof link.url === 'string' ? link.url.trim() : '';
          if (url.length === 0) {
            continue;
          }
          const isStatement = link.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK;
          const label = isStatement ? '华为托管隐私政策' : ((link.name && link.name.trim().length > 0) ? link.name.trim() : '用户协议');
          items.push({ title: label, url });
        }
      }
      this.hostedPrivacyLinks = items;
      if (items.length === 0) {
        this.privacyError = '暂未获取到托管隐私声明链接，请通过华为应用市场安装正式版或稍后重试。';
      }
    } catch {
      this.privacyError = '暂时无法获取华为托管隐私声明，请检查网络后重试。';
    } finally {
      this.privacyLoading = false;
    }
  }

  private openExternalUrl(url: string): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      };
      ctx.startAbility(want).catch(() => {
        this.showToast('无法打开隐私声明链接');
      });
    } catch {
      this.showToast('无法打开隐私声明链接');
    }
  }

  @Builder
  private privacySheet() {
    Column({ space: 16 }) {
      this.sheetHeader('隐私与协议', () => { this.showPrivacy = false; })
      Text('首次启动的隐私同意由华为隐私托管服务统一弹出，应用内不再重复弹出自建隐私弹窗。')
        .fontSize(14).lineHeight(22).fontColor(this.theme().textSecondary)
      if (this.privacyLoading) {
        Row({ space: 10 }) {
          LoadingProgress().width(20).height(20).color(this.theme().accent)
          Text('正在读取华为托管隐私声明…').fontSize(14).fontColor(this.theme().textSecondary)
        }
        .width('100%').padding({ top: 8, bottom: 8 })
      } else if (this.hostedPrivacyLinks.length > 0) {
        Column() {
          ForEach(this.hostedPrivacyLinks, (item: HostedPrivacyItem, idx: number) => {
            if (idx > 0) {
              this.rule()
            }
            this.linkRow($r('app.media.horca_secure'), item.title, () => {
              this.openExternalUrl(item.url);
            })
          }, (item: HostedPrivacyItem) => `${item.title}_${item.url}`)
        }.groupedSurface()
      } else {
        Column({ space: 12 }) {
          Text(this.privacyError.length > 0 ? this.privacyError : '暂时无法获取华为托管隐私声明。')
            .fontSize(14).lineHeight(22).fontColor(this.theme().textSecondary)
          Button('重试').height(42).width('100%')
            .backgroundColor(this.theme().buttonSecondaryBg).fontColor(this.theme().textPrimary)
            .onClick(() => {
              this.loadHostedPrivacyInfo();
            })
        }.width('100%')
      }
    }
    .width('100%').padding({ left: 20, right: 20, top: 20, bottom: this.navBarHeightVp + 16 })
  }

  @Builder
  private aboutSheet() {
    Column({ space: 18 }) {
      this.sheetHeader('关于 KoraDeck', () => { this.showAbout = false; })
      Column({ space: 8 }) {
        Image($r('app.media.horca_orca')).width(112).height(75).objectFit(ImageFit.Contain).accessibilityLevel('no')
        if (this.appVersion.length > 0) {
          Text(`版本 ${this.appVersion}`)
            .fontSize(13).fontColor(this.theme().textMuted)
        }
      }.alignItems(HorizontalAlign.Center)
      Text('KoraDeck 是独立开发的远程工作台鸿蒙客户端，可在手机上安全连接你的电脑工作区。')
        .fontSize(15).lineHeight(24).fontColor(this.theme().textSecondary)
      Row() {
        Text('连接与安全').fontSize(15).layoutWeight(1).fontColor(this.theme().textPrimary)
        SymbolGlyph(this.securityExpanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
          .fontSize(14).fontColor([this.theme().textMuted])
      }
      .width('100%').height(44)
      .onClick(() => { this.securityExpanded = !this.securityExpanded; })
      if (this.securityExpanded) {
        Text('E2EE v2 · X25519 + HKDF-SHA256 + XSalsa20-Poly1305\n设备认证使用 Ed25519 和 Pairing Ticket。')
          .fontSize(14).lineHeight(23).fontColor(this.theme().textSecondary)
      }
    }
    .width('100%').padding({ left: 20, right: 20, top: 20, bottom: this.navBarHeightVp + 16 })
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme, waveStrength: 0.5 })
      Navigation(this.navStack) {
        Scroll() {
          Column() {
            this.sectionLabel('外观与交互')
            Column() {
              Row({ space: 14 }) {
                this.swatch('light')
                this.swatch('dark')
              }.width('100%').padding({ top: 15, bottom: 11 })
              Divider().strokeWidth(1).color(this.theme().divider)
              this.switchRow($r('app.media.horca_phone'), '智感握姿',
                !this.smartGripUnavailable && this.smartGripEnabled, !this.smartGripUnavailable,
                (next: boolean) => { this.handleToggleSmartGrip(next); })
            }.groupedSurface().margin({ bottom: 16 })

            this.sectionLabel('通知')
            Column() {
              if (!this.systemNotifyGranted) {
                this.linkRow($r('app.media.horca_secure'), '系统通知权限',
                  () => { this.handleRequestPermission(); }, '未授权')
                this.rule()
              }
              this.switchRow($r('app.media.horca_bell'), '任务提醒', this.notificationsEnabled, true,
                (next: boolean) => { this.handleToggleNotifications(next); })
              this.rule()
              this.switchRow($r('app.media.horca_background'), '后台监听', this.bgKeepAliveEnabled,
                this.notificationsEnabled, (next: boolean) => { this.handleToggleBgKeepAlive(next); })
              this.rule()
              this.linkRow($r('app.media.horca_send'), '发送测试通知', () => { this.handleSendTestNotification(); })
            }.groupedSurface()
            if (this.notifyStatusHint.length > 0) {
              Text(this.notifyStatusHint).fontSize(13).fontColor(this.theme().textSecondary)
                .padding({ left: 10, right: 10, top: 6 })
            }
            Row().height(16)
            this.sectionLabel('通用')
            Column() {
              this.linkRow($r('app.media.horca_usage'), '账号与用量', () => { this.openAgentUsage(); })
              this.rule()
              this.proxyLinkRow()
              this.rule()
              this.linkRow($r('app.media.horca_clean'), '清除本地缓存', () => { this.showCache = true; })
              this.rule()
              this.linkRow($r('app.media.horca_secure'), '隐私与协议', () => {
                this.showPrivacy = true;
                this.loadHostedPrivacyInfo();
              })
              this.rule()
              this.linkRow($r('app.media.horca_about'), '关于 KoraDeck', () => {
                this.securityExpanded = false;
                this.showAbout = true;
              })
            }.groupedSurface()
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ left: 18, right: 18, top: 6, bottom: this.navBarHeightVp + 16 })
        }
        .width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title({ builder: this.buildTopBar(), height: this.statusBarHeightVp + 66 }, settingsTitleOptions(this.theme().isDark))
      .width('100%').height('100%').backgroundColor(Color.Transparent)

      Row().width(0).height(0).bindSheet($$this.showCache, this.cacheSheet(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
        systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
      })
      Row().width(0).height(0).bindSheet($$this.showPrivacy, this.privacySheet(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
        systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
      })
      Row().width(0).height(0).bindSheet($$this.showAbout, this.aboutSheet(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
        systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
      })
    }
    .width('100%').height('100%').backgroundColor(this.theme().pageBg)
  }
}
