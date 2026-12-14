import { getTheme, ThemePalette } from '../theme/AppTheme';

/**
 * Unified HarmonyOS 7.0 Calm-Light (沉静光感) seamless atmospheric backdrop.
 * Uses full-bleed radial gradients (zero bounding-box blur seams) so all translucent
 * glass surfaces (ImmersiveMaterial title bars, frosted drawer, composer, cards, bindSheets)
 * reflect consistent luminous depth across every page in the app.
 */
@Component
export struct CalmLightBackdrop {
  @Prop colorScheme: string = 'dark';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  build() {
    Stack() {
      // Base calm atmospheric wash
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 160,
          colors: [
            [this.theme().ambientGlowTop, 0.0],
            [this.theme().ambientGlowMid, 0.46],
            [this.theme().pageBg, 0.92]
          ]
        })

      // Seamless top-right sky-blue light bloom
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['86%', '8%'],
          radius: '76%',
          colors: [
            [this.theme().isDark ? '#402B6CB0' : '#75A8CEFF', 0.0],
            [this.theme().isDark ? '#1A24508A' : '#2CC0DAFF', 0.48],
            [Color.Transparent, 1.0]
          ]
        })

      // Seamless lower-left soft lavender-ice ambient glow
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['10%', '72%'],
          radius: '72%',
          colors: [
            [this.theme().isDark ? '#334C3B99' : '#4FC4BAFF', 0.0],
            [this.theme().isDark ? '#14332A6B' : '#1CD6CEFF', 0.50],
            [Color.Transparent, 1.0]
          ]
        })
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }
}
