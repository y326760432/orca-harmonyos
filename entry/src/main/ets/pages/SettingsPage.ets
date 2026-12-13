import { router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { HostStore } from '../storage/HostStore';
import { applyWindowThemeForContext, getTheme, ThemePalette } from '../theme/AppTheme';

@Entry
@Component
struct SettingsPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State cacheStatus: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private async toggleScheme(scheme: 'dark' | 'light'): Promise<void> {
    applyWindowThemeForContext(getContext(this), scheme);
    await HostStore.getInstance().setColorScheme(scheme);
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
      .padding({ left: 16, right: 16, bottom: this.navBarHeightVp + 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
