import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { HOrcaAction } from '../components/HOrcaControls';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

@Entry
@Component
struct FirstRunPage {
  @StorageProp('colorScheme') scheme: string = 'light';
  @StorageProp('startupPhase') phase: string = 'loading';
  @StorageProp('statusBarHeightVp') statusHeight: number = 36;
  @StorageProp('navBarHeightVp') bottomInset: number = 24;
  @State declined: boolean = false;
  @State showDocument: boolean = false;
  @State policy: boolean = false;
  @State viewport: number = 760;
  @State narrow: boolean = false;

  // The router can replace this page only after the first frame has been mounted.
  onPageShow(): void {
    if (this.phase === 'loading') {
      this.notify('horca.checkNotice');
    }
  }

  private theme(): ThemePalette {
    return getTheme(this.scheme);
  }

  private compact(): boolean {
    return this.viewport < 746 || this.narrow;
  }

  private notify(name: string): void {
    this.getUIContext().getHostContext()?.eventHub.emit(name);
  }

  @Builder
  private launch() {
    Stack({ alignContent: Alignment.Bottom }) {
      CalmLightBackdrop({ colorScheme: this.scheme, waveStrength: 0 })
      Image($r('app.media.horca_swell')).width('100%').height('53%').objectFit(ImageFit.Fill)
        .opacity(this.theme().isDark ? 0.51 : 1).accessibilityLevel('no')
      Column() {
        Image($r('app.media.startIcon')).width(Math.min(196, this.viewport * 0.23)).aspectRatio(1)
          .shadow({ radius: this.theme().isDark ? 32 : 0, color: '#7A82CFFF' }).accessibilityLevel('no')
        Text('HOrca').fontSize(40).fontWeight(FontWeight.Bold).letterSpacing(-2)
          .fontColor(this.theme().isDark ? '#F3F4F6' : '#18191C')
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center)
      .padding({ bottom: '14%' })
    }.width('100%').height('100%')
  }

  @Builder
  private summaryItem(icon: Resource, title: string, detail: string) {
    Row({ space: this.compact() ? 11 : 14 }) {
      Stack() {
        Image(icon).width(22).height(22).colorFilter(this.theme().textPrimary).accessibilityLevel('no')
      }
      .width(this.compact() ? 36 : 42).aspectRatio(1).borderRadius(22)
      .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
      .border({ width: 1, color: this.theme().glassBorder })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark))
      Column({ space: this.compact() ? 4 : 6 }) {
        Text(title).fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
        Text(detail).fontSize(14).lineHeight(this.viewport < 640 ? 21 : 24).fontColor(this.theme().textSecondary)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  private documentLink(label: string, policy: boolean) {
    Text(label)
      .constraintSize({ minHeight: 44 }).fontSize(this.compact() ? 13 : 14)
      .fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
      .decoration({ type: TextDecorationType.Underline, color: this.theme().textMuted })
      .onClick(() => {
        this.policy = policy;
        this.showDocument = true;
      })
  }

  @Builder
  private notice() {
    Scroll() {
      Column({ space: this.viewport < 640 ? 10 : 22 }) {
        Column() {
          Image($r('app.media.horca_mark'))
            .width(this.viewport < 640 ? 48 : this.compact() ? 62 : 78).aspectRatio(1)
            .borderRadius(this.compact() ? 15 : 20).clip(true)
            .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, true))
            .margin({ bottom: this.compact() ? 10 : 20 }).accessibilityLevel('no')
          Text('欢迎使用 HOrca').fontWeight(FontWeight.Bold).fontSize(this.compact() ? 24 : 27)
            .fontColor(this.theme().textPrimary)
          Text('连接电脑，随时继续你的工作。').fontSize(15).fontColor(this.theme().textMuted)
            .margin({ top: this.compact() ? 6 : 10 })
        }.padding({ top: this.compact() ? Math.min(36, Math.max(0, (this.viewport - 650) * 0.4)) : this.viewport * 0.065 })
        Column({ space: this.compact() ? 16 : 26 }) {
          this.summaryItem($r('app.media.horca_monitor'), '连接你的电脑',
            'HOrca 是第三方 Orca 客户端。你发送的消息和文件会直接传到配对的电脑，或经第三方中继转发。')
          this.summaryItem($r('app.media.horca_secure'), '由你决定何时授权',
            '使用语音输入时才会申请麦克风权限。即使拒绝，也可以继续打字。')
        }.width('100%')
        Column({ space: this.compact() ? 2 : 6 }) {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center, alignItems: ItemAlign.Center }) {
            Text('请先阅读').fontSize(this.compact() ? 13 : 14).fontColor(this.theme().textSecondary)
            this.documentLink('《用户协议》', false)
            Text('和').fontSize(this.compact() ? 13 : 14).fontColor(this.theme().textSecondary)
            this.documentLink('《隐私政策》', true)
          }.width('100%')
          HOrcaAction({ label: '同意并继续', action: () => this.notify('horca.acceptNotice') })
          Button('不同意').width('100%').height(46).backgroundColor(Color.Transparent)
            .fontColor(this.theme().textSecondary).fontSize(15)
            .onClick(() => {
              this.declined = true;
              this.notify('horca.declineNotice');
            })
        }.width('100%')
      }
      .width('100%').constraintSize({ minHeight: this.viewport, maxWidth: 412 })
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({
        top: this.statusHeight + (this.compact() ? 10 : 20),
        bottom: this.bottomInset + (this.compact() ? 4 : 14),
        left: this.compact() ? 18 : 26, right: this.compact() ? 18 : 26
      })
    }.width('100%').height('100%').scrollBar(BarState.Off)
  }

  @Builder
  private paragraph(heading: string, body: string) {
    Column({ space: 6 }) {
      Text(heading).fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
      Text(body).fontSize(15).lineHeight(26).fontColor(this.theme().textSecondary)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private documentSheet() {
    Column({ space: 18 }) {
      Row() {
        Text(this.policy ? '隐私政策' : '用户协议')
          .fontSize(21).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
        Blank()
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.theme().textPrimary])
        }.width(42).height(42).backgroundColor(this.theme().glassIconBg)
        .accessibilityText('关闭').onClick(() => { this.showDocument = false; })
      }.width('100%')
      if (this.policy) {
        this.paragraph('连接与存储',
          '扫码、粘贴或输入配对码后，HOrca 使用配对信息识别你的电脑。为便于重新连接，会在本机保存主机信息和连接凭据。可以在主机管理中移除已配对的电脑。')
        this.paragraph('消息与附件',
          '你发送的消息和附件会传至配对的电脑。连接可经过第三方中继。电脑端可能将内容发送给你配置的 AI 服务，请留意相应服务的数据处理规则。')
        this.paragraph('可选功能',
          '语音输入会使用系统语音识别。开启任务提醒后，系统可显示任务通知。你可以在系统设置中管理权限，在应用设置中清理缓存。')
      } else {
        this.paragraph('适用范围',
          'HOrca 是独立开发的第三方客户端，未获 Orca 官方授权，与其不存在隶属关系。使用连接功能需在电脑端安装并配置 Orca。')
        this.paragraph('设备与任务',
          '请仅配对你有权使用的设备，妥善保管配对码。发送指令、修改文件或批准任务前，请核对目标主机和操作内容。')
        this.paragraph('第三方服务',
          '你在电脑端选用的模型和中继服务受相应提供方条款约束。AI 生成的内容可能有误，执行前请仔细核对。')
      }
      Text('设计预览 · 协议内容为草稿').fontSize(13).fontColor(this.theme().textMuted)
    }.width('100%').padding({ top: 18, left: 25, right: 25, bottom: this.bottomInset + 16 })
  }

  @Builder
  private stopped() {
    Column({ space: 20 }) {
      Text(this.declined ? '未同意协议' : '暂时无法启动')
        .fontSize(27).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
      if (this.declined) {
        Text('HOrca 尚未连接任何电脑。\n你可以关闭应用，或返回查看协议。')
          .fontSize(15).lineHeight(26).textAlign(TextAlign.Center).fontColor(this.theme().textMuted)
        HOrcaAction({ label: '返回查看', primary: false, action: () => { this.declined = false; } })
      } else {
        HOrcaAction({ label: '重试', primary: false, action: () => this.notify('horca.checkNotice') })
      }
    }.width('100%').constraintSize({ maxWidth: 412 }).padding(26)
  }

  build() {
    Stack() {
      if (this.phase === 'loading') {
        this.launch()
      } else {
        CalmLightBackdrop({ colorScheme: this.scheme, waveStrength: 0.54 })
        if (this.phase === 'notice' && !this.declined) {
          this.notice()
        } else {
          this.stopped()
        }
      }
    }
    .width('100%').height('100%').backgroundColor(this.theme().pageBg)
    .onAreaChange((_old: Area, next: Area) => {
      this.viewport = Number(next.height);
      this.narrow = Number(next.width) <= 350;
    })
    .bindSheet($$this.showDocument, this.documentSheet(), {
      height: SheetSize.FIT_CONTENT, showClose: false, dragBar: false, preferType: SheetType.BOTTOM,
      systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
    })
  }
}
