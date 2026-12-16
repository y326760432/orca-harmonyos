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
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(getTheme(this.colorScheme).isDark))
      .accessibilityText('返回')
      .onClick(() => this.getUIContext().getRouter().back())

      Text(this.title)
        .fontSize(18)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .fontWeight(FontWeight.Medium)
        .fontColor(getTheme(this.colorScheme).textPrimary)

      Blank().width(44)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
  }
}
