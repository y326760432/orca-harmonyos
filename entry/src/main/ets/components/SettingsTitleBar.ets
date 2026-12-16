import { LengthMetrics } from '@kit.ArkUI';
import { getTheme } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

export function settingsTitleOptions(isDark: boolean): NavigationTitleOptions {
  return {
    barStyle: BarStyle.STANDARD,
    backgroundColor: Color.Transparent,
    paddingStart: LengthMetrics.vp(0),
    paddingEnd: LengthMetrics.vp(0),
    systemMaterial: ImmersiveMaterialHelper.floatingButton(isDark)
  };
}

@Component
export struct SettingsTitleBar {
  @Prop title: string = '';
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;

  build() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(18)
          .fontColor([getTheme(this.colorScheme).textPrimary])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(getTheme(this.colorScheme).isDark))
      .accessibilityText('返回')
      .onClick(() => this.getUIContext().getRouter().back())

      Text(this.title)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(getTheme(this.colorScheme).textPrimary)

      Blank()
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
  }
}
