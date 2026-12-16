import { router } from '@kit.ArkUI';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { getTheme, ThemePalette } from '../theme/AppTheme';

@Entry
@Component
struct Index {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State hosts: PairedHostRecord[] = [];
  @StorageLink('pendingPairUri') @Watch('onPendingPairUri') pendingPairUri: string = '';
  @StorageLink('pendingNotificationChatJson') @Watch('onPendingNotifyChat') pendingNotificationChatJson: string = '';
  private listScroller: ListScroller = new ListScroller();

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  onPageShow(): void {
    this.reloadHosts();
    this.checkPendingPairUri();
    LocalNotificationService.getInstance().consumePendingNotificationNavigation('');
    this.prewarmMostRecentHost();
  }

  onPendingNotifyChat(): void {
    if (this.pendingNotificationChatJson.length > 0) {
      LocalNotificationService.getInstance().consumePendingNotificationNavigation('');
    }
  }

  private prewarmMostRecentHost(): void {
    if (this.hosts.length === 0) {
      return;
    }
    let best = this.hosts[0];
    for (let i = 1; i < this.hosts.length; i++) {
      if (this.hosts[i].lastConnected > best.lastConnected) {
        best = this.hosts[i];
      }
    }
    HostSessionManager.getInstance().prewarmHost(best.id);
  }

  onPendingPairUri(): void {
    this.checkPendingPairUri();
  }

  private checkPendingPairUri(): void {
    if (this.pendingPairUri && this.pendingPairUri.length > 0) {
      const uri = this.pendingPairUri;
      this.pendingPairUri = '';
      router.pushUrl({
        url: 'pages/PairPage',
        params: { initialCode: uri }
      });
    }
  }

  private reloadHosts(): void {
    try {
      this.hosts = HostStore.getInstance().getHosts();
    } catch {
      this.hosts = [];
    }
  }

  private async deleteHost(id: string): Promise<void> {
    HostSessionManager.getInstance().disconnectHostIfActive(id);
    await HostStore.getInstance().removeHost(id);
    this.reloadHosts();
  }

  private formatLastConnected(ts: number): string {
    if (!ts) {
      return '从未连接';
    }
    const diffSec = Math.floor((Date.now() - ts) / 1000);
    if (diffSec < 60) {
      return '刚刚';
    }
    if (diffSec < 3600) {
      return `${Math.floor(diffSec / 60)} 分钟前`;
    }
    if (diffSec < 86400) {
      return `${Math.floor(diffSec / 3600)} 小时前`;
    }
    return `${Math.floor(diffSec / 86400)} 天前`;
  }

  @Builder
  private buildSwipeDeleteButton(host: PairedHostRecord) {
    Row() {
      Text('删除')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
    }
    .width(82)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor('#FA5151')
    .borderRadius(14)
    .margin({ left: 8 })
    .onClick(() => {
      try {
        this.listScroller.closeAllSwipeActions();
      } catch {
        // ignore
      }
      this.deleteHost(host.id);
    })
  }

  build() {
    Column() {
      // Header
      Row() {
        Column() {
          Text('HOrca')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
          Text('HarmonyOS 客户端')
            .fontSize(12)
            .fontColor(this.theme().textMuted)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)

        Blank()

        Button('设置')
          .fontSize(14)
          .fontColor(this.theme().textSecondary)
          .backgroundColor(this.theme().buttonSecondaryBg)
          .borderRadius(10)
          .height(36)
          .padding({ left: 14, right: 14 })
          .margin({ right: 8 })
          .onClick(() => {
            router.pushUrl({ url: 'pages/SettingsPage' });
          })

        Button('+ 配对')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().buttonPrimaryText)
          .backgroundColor(this.theme().buttonPrimaryBg)
          .borderRadius(10)
          .height(36)
          .padding({ left: 14, right: 14 })
          .onClick(() => {
            router.pushUrl({ url: 'pages/PairPage' });
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: this.statusBarHeightVp + 14, bottom: 16 })

      if (this.hosts.length === 0) {
        // Empty state
        Column() {
          Text('未配对桌面主机')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .margin({ bottom: 8 })

          Text('在桌面端 Orca 中打开「Settings → Mobile」，扫码或粘贴配对码即可通过端到端加密（E2EE v2）连接工作区。')
            .fontSize(14)
            .fontColor(this.theme().textMuted)
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .margin({ bottom: 24 })

          Button('扫码或粘贴配对码')
            .width('100%')
            .height(48)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .borderRadius(12)
            .onClick(() => {
              router.pushUrl({ url: 'pages/PairPage' });
            })
        }
        .width('90%')
        .padding(24)
        .margin({ top: 64 })
        .backgroundColor(this.theme().cardBg)
        .borderRadius(16)
        .border({ width: 1, color: this.theme().border })
      } else {
        // Host list
        List({ space: 12, scroller: this.listScroller }) {
          ForEach(this.hosts, (host: PairedHostRecord) => {
            ListItem() {
              Row({ space: 12 }) {
                Column() {
                  Row() {
                    Circle({ width: 8, height: 8 })
                      .fill('#3FB950')
                      .margin({ right: 8 })
                    Text(host.name)
                      .fontSize(17)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }

                  Text(host.endpoint)
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .margin({ top: 6 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  Row() {
                    Text(host.deviceId ? 'Ed25519' : 'Token')
                      .fontSize(11)
                      .fontColor(this.theme().accentSoftText)
                      .backgroundColor(this.theme().accentSoftBg)
                      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                      .borderRadius(6)
                      .margin({ right: 6 })

                    if (host.relay && host.relay.resumeToken) {
                      Text('Cloud Relay 已就绪')
                        .fontSize(11)
                        .fontColor(this.theme().greenSoftText)
                        .backgroundColor(this.theme().greenSoftBg)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .borderRadius(6)
                    }
                  }
                  .margin({ top: 8 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Text(this.formatLastConnected(host.lastConnected))
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
              }
              .width('100%')
              .padding(16)
              .backgroundColor(this.theme().cardBg)
              .borderRadius(14)
              .border({ width: 1, color: this.theme().border })
              .alignItems(VerticalAlign.Center)
              .onClick(() => {
                try {
                  this.listScroller.closeAllSwipeActions();
                } catch {
                  // ignore
                }
                router.pushUrl({
                  url: 'pages/NativeHostPage',
                  params: { hostId: host.id }
                });
              })
            }
            .swipeAction({
              end: {
                builder: () => {
                  this.buildSwipeDeleteButton(host);
                }
              }
            })
          }, (host: PairedHostRecord) => `${host.id}_${host.lastConnected}_${this.colorScheme}`)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, bottom: this.navBarHeightVp + 16 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
