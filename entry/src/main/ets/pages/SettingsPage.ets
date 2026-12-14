import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { HostStore } from '../storage/HostStore';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { applyWindowThemeForContext, getTheme, ThemePalette } from '../theme/AppTheme';

@Entry
@Component
struct SettingsPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State cacheStatus: string = '';
  @State notificationsEnabled: boolean = true;
  @State bgKeepAliveEnabled: boolean = true;
  @State systemNotifyGranted: boolean = false;
  @State notifyStatusHint: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.notificationsEnabled = HostStore.getInstance().getNotificationsEnabled();
    this.bgKeepAliveEnabled = HostStore.getInstance().getBackgroundKeepAliveEnabled();
    this.refreshSystemNotifyPermission();
  }

  onPageShow(): void {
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
        this.notifyStatusHint = '系统通知权限未开启，请在手机「设置 → 通知 → Orca」中允许横幅与提醒';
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

  private async handleRequestPermission(): Promise<void> {
    const granted = await LocalNotificationService.getInstance().requestNotificationPermission(true);
    this.systemNotifyGranted = granted;
    if (granted) {
      this.notifyStatusHint = '系统通知权限已开启';
      this.showToast('通知权限已授权');
    } else {
      this.notifyStatusHint = '请前往手机「设置 → 通知 → Orca」手动开启允许通知与横幅';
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
      this.notifyStatusHint = '发送失败：请先在系统设置中允许 Orca 发送通知';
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
      this.cacheStatus = '已清除本地图片与临时文件缓存';
    } catch (e) {
      this.cacheStatus = `清除缓存失败：${(e as Error).message}`;
    }
  }

  build() {
    Column() {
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

        Text('设置')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
          .margin({ left: 14 })

        Blank()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 10, bottom: 16 })

      Scroll() {
        Column({ space: 14 }) {
          // Appearance
          Column({ space: 10 }) {
            Text('外观主题')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)

            Row({ space: 10 }) {
              Button('深色模式')
                .layoutWeight(1)
                .height(40)
                .fontSize(14)
                .fontColor(this.colorScheme === 'dark' ? this.theme().buttonPrimaryText : this.theme().textSecondary)
                .backgroundColor(this.colorScheme === 'dark' ? this.theme().buttonPrimaryBg : this.theme().buttonSecondaryBg)
                .borderRadius(10)
                .onClick(() => {
                  this.toggleScheme('dark');
                })

              Button('浅色模式')
                .layoutWeight(1)
                .height(40)
                .fontSize(14)
                .fontColor(this.colorScheme === 'light' ? this.theme().buttonPrimaryText : this.theme().textSecondary)
                .backgroundColor(this.colorScheme === 'light' ? this.theme().buttonPrimaryBg : this.theme().buttonSecondaryBg)
                .borderRadius(10)
                .onClick(() => {
                  this.toggleScheme('light');
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor(this.theme().cardBg)
          .borderRadius(14)
          .border({ width: 1, color: this.theme().border })
          .alignItems(HorizontalAlign.Start)

          // Local Notifications & Background Keep-Alive
          Column({ space: 12 }) {
            Row() {
              Text('任务通知与后台提醒')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textPrimary)
                .layoutWeight(1)

              Text(this.systemNotifyGranted ? '系统通知已开启' : '未授权')
                .fontSize(11)
                .fontColor(this.systemNotifyGranted ? this.theme().greenSoftText : this.theme().dangerSoftText)
                .backgroundColor(this.systemNotifyGranted ? this.theme().greenSoftBg : this.theme().dangerSoftBg)
                .borderRadius(8)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .onClick(() => {
                  if (!this.systemNotifyGranted) {
                    this.handleRequestPermission();
                  }
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text('任务完成 / 需确认本地推送')
                  .fontSize(14)
                  .fontColor(this.theme().textPrimary)
                Text('Agent 完成任务、发起审批或提问时弹出横幅提醒，点击直达对应对话')
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.notificationsEnabled })
                .selectedColor(this.theme().accent)
                .onChange((isOn: boolean) => {
                  this.handleToggleNotifications(isOn);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Divider()
              .color(this.theme().divider)
              .strokeWidth(1)

            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text('按需后台保活监听')
                  .fontSize(14)
                  .fontColor(this.theme().textPrimary)
                Text('切到其他应用且有任务运行时保持连接，全部完成后自动释放以省电')
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.bgKeepAliveEnabled })
                .selectedColor(this.theme().accent)
                .enabled(this.notificationsEnabled)
                .onChange((isOn: boolean) => {
                  this.handleToggleBgKeepAlive(isOn);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Row({ space: 10 }) {
              if (!this.systemNotifyGranted) {
                Button('授权通知权限')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(13)
                  .fontColor('#FFFFFF')
                  .backgroundColor(this.theme().accent)
                  .borderRadius(10)
                  .onClick(() => {
                    this.handleRequestPermission();
                  })
              }

              Button('发送测试通知')
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .fontColor(this.theme().accentSoftText)
                .backgroundColor(this.theme().accentSoftBg)
                .borderRadius(10)
                .onClick(() => {
                  this.handleSendTestNotification();
                })
            }
            .width('100%')

            if (this.notifyStatusHint.length > 0) {
              Text(this.notifyStatusHint)
                .fontSize(12)
                .fontColor(this.theme().accentSoftText)
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(this.theme().cardBg)
          .borderRadius(14)
          .border({ width: 1, color: this.theme().border })
          .alignItems(HorizontalAlign.Start)

          // Cache management
          Column({ space: 10 }) {
            Text('本地缓存管理')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)

            Text('清理本地预览图片缓存与临时上传文件，不影响已配对主机与对话记录。')
              .fontSize(12)
              .fontColor(this.theme().textMuted)

            Button('清除本地缓存')
              .width('100%')
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().dangerSoftText)
              .backgroundColor(this.theme().dangerSoftBg)
              .borderRadius(10)
              .onClick(() => {
                this.clearLocalCache();
              })

            if (this.cacheStatus.length > 0) {
              Text(this.cacheStatus)
                .fontSize(12)
                .fontColor(this.theme().accentSoftText)
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(this.theme().cardBg)
          .borderRadius(14)
          .border({ width: 1, color: this.theme().border })
          .alignItems(HorizontalAlign.Start)

          // Protocol info
          Column({ space: 6 }) {
            Text('协议与版本')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
            Text('加密协议：Orca E2EE v2 (X25519 + HKDF-SHA256 + XSalsa20-Poly1305)')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
            Text('设备认证：Ed25519 Device Key / Pairing Ticket')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
            Text('界面引擎：HarmonyOS NEXT 原生 ArkUI 对话界面')
              .fontSize(12)
              .fontColor(this.theme().textMuted)
          }
          .width('100%')
          .padding(16)
          .backgroundColor(this.theme().cardBg)
          .borderRadius(14)
          .border({ width: 1, color: this.theme().border })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: this.navBarHeightVp + 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
