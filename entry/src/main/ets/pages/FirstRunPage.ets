import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { HOrcaAction } from '../components/HOrcaControls';
import { getTheme, ThemePalette } from '../theme/AppTheme';

@Entry
@Component
struct FirstRunPage {
  @StorageProp('colorScheme') scheme: string = 'light';
  @StorageProp('startupPhase') phase: string = 'loading';
  @State viewport: number = 760;

  // The router can replace this page only after the first frame has been mounted.
  onPageShow(): void {
    if (this.phase === 'loading') {
      this.notify('horca.checkNotice');
    }
  }

  private theme(): ThemePalette {
    return getTheme(this.scheme);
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
        Text('KoraDeck').fontSize(40).fontWeight(FontWeight.Bold).letterSpacing(-2)
          .fontColor(this.theme().isDark ? '#F3F4F6' : '#18191C')
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center)
      .padding({ bottom: '14%' })
    }.width('100%').height('100%')
  }

  @Builder
  private stopped() {
    Column({ space: 20 }) {
      Text('暂时无法启动')
        .fontSize(27).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
      Text('本地配置初始化失败，请重试。')
        .fontSize(15).lineHeight(24).textAlign(TextAlign.Center).fontColor(this.theme().textMuted)
      HOrcaAction({ label: '重试', primary: false, action: () => this.notify('horca.checkNotice') })
    }.width('100%').constraintSize({ maxWidth: 412 }).padding(26)
  }

  build() {
    Stack() {
      if (this.phase === 'loading') {
        this.launch()
      } else {
        CalmLightBackdrop({ colorScheme: this.scheme, waveStrength: 0.54 })
        this.stopped()
      }
    }
    .width('100%').height('100%').backgroundColor(this.theme().pageBg)
    .onAreaChange((_old: Area, next: Area) => {
      this.viewport = Number(next.height);
    })
  }
}
