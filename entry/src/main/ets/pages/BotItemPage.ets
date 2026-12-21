import { router } from '@kit.ArkUI';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { HOrcaAction } from '../components/HOrcaControls';
import { OrcaBotItemService, BotItemDetails } from '../services/OrcaBotItemService';
import { BotItemRouteParams } from '../services/OrcaModels';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

@Entry
@Component
struct BotItemPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State itemNumber: string = '';
  @State hostName: string = '';
  @State detail: BotItemDetails | null = null;
  @State error: string = '';

  private source: BotItemRouteParams | null = null;
  private request: number = 0;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    const params = router.getParams() as BotItemRouteParams | undefined;
    if (!params?.hostId || !params.sessionId || !OrcaBotItemService.parseLink(`item:${params.itemNumber}`)) {
      this.error = OrcaBotItemService.noChatScope;
      this.phase = 'error';
      return;
    }
    this.source = params;
    this.itemNumber = params.itemNumber;
    this.hostName = HostSessionManager.getInstance().getActiveHost(params.hostId)?.name || '';
    this.load();
  }

  aboutToDisappear(): void {
    this.request += 1;
  }

  private async load(): Promise<void> {
    const source = this.source;
    if (!source) {
      return;
    }
    const request = ++this.request;
    const manager = HostSessionManager.getInstance();
    this.phase = 'loading';
    this.error = '';
    this.detail = null;
    try {
      const connection = await manager.ensureConnected(source.hostId);
      if (request !== this.request) {
        return;
      }
      if (manager.getActiveRpc(source.hostId) !== connection.rpc) {
        throw new Error(OrcaBotItemService.offline);
      }
      const detail = await OrcaBotItemService.read(connection.rpc, connection.capabilities, source);
      if (request !== this.request) {
        return;
      }
      if (manager.getActiveRpc(source.hostId) !== connection.rpc ||
        connection.rpc.getSnapshot().state !== 'connected') {
        throw new Error(OrcaBotItemService.offline);
      }
      this.hostName = connection.host.name;
      this.detail = detail;
      this.phase = 'ready';
    } catch (err) {
      if (request !== this.request) {
        return;
      }
      const message = (err as Error).message;
      const known = [OrcaBotItemService.noChatScope, OrcaBotItemService.unavailable,
        OrcaBotItemService.disabled, OrcaBotItemService.unsupported, OrcaBotItemService.offline];
      this.error = manager.getActiveRpc(source.hostId)?.getSnapshot().state !== 'connected'
        ? OrcaBotItemService.offline : (known.includes(message) ? message : OrcaBotItemService.failed);
      this.phase = 'error';
    }
  }

  private context(): string {
    return [this.itemNumber ? `#${this.itemNumber}` : '', this.detail?.botName || '', this.hostName]
      .filter((part: string) => part.length > 0).join(' · ');
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme, quiet: true })

      Column() {
        Row({ space: 12 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(18)
              .fontColor([this.theme().textPrimary])
          }
          .width(44)
          .height(44)
          .backgroundColor(Color.Transparent)
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .accessibilityText('返回会话')
          .onClick(() => this.getUIContext().getRouter().back())

          Column({ space: 4 }) {
            Text('任务详情')
              .fontSize(18)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
            if (this.context()) {
              Text(this.context())
                .fontSize(13)
                .fontColor(this.theme().textSecondary)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 6, bottom: 10 })

        Scroll() {
          Column({ space: 12 }) {
            if (this.phase === 'loading') {
              Row({ space: 8 }) {
                LoadingProgress().width(24).height(24).color(this.theme().accent)
                Text('正在读取任务…').fontSize(15).fontColor(this.theme().textSecondary)
              }
            } else if (this.phase === 'error') {
              Text(this.error).fontSize(15).fontColor(this.theme().textPrimary)
              if (this.error === OrcaBotItemService.offline || this.error === OrcaBotItemService.failed) {
                HOrcaAction({ label: '重试', primary: false, action: () => { this.load(); } })
              }
            } else if (this.detail) {
              Text(this.detail.title)
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.theme().textPrimary)
              Text(this.detail.status)
                .fontSize(13)
                .fontColor(this.theme().accentSoftText)
                .backgroundColor(this.theme().accentSoftBg)
                .borderRadius(8)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              Text(this.detail.description || '暂无任务说明')
                .fontSize(15)
                .fontColor(this.detail.description ? this.theme().textPrimary : this.theme().textSecondary)
                .lineHeight(23)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
          .borderRadius(16)
          .border({ width: 1, color: this.theme().glassBorder })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8, bottom: Math.max(24, this.navBarHeightVp + 16) })
        .align(Alignment.TopStart)
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
