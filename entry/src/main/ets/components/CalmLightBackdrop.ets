import { getTheme, ThemePalette } from '../theme/AppTheme';

@Component
export struct CalmLightBackdrop {
  @Prop colorScheme: string = 'dark';
  @Prop quiet: boolean = false;
  @Prop waveStrength: number = 1;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  build() {
    // Match RGB at both gradient stops so the transparent edge cannot darken the page.
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['8%', '0%'], radius: '88%',
          colors: [[this.theme().ambientGlowTop, 0], [this.theme().isDark ? '#00134173' : '#00BADDFF', 1]]
        })
        .opacity(this.quiet ? 0.32 : 0.66)
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['99%', '10%'], radius: '76%',
          colors: [[this.theme().ambientGlowMid, 0], [this.theme().isDark ? '#00302F66' : '#00D6D2FF', 1]]
        })
        .opacity(this.quiet ? 0.24 : 0.48)
      Column()
        .width('100%')
        .height('44%')
        .linearGradient({
          angle: 180,
          colors: [[this.theme().isDark ? '#00134173' : '#00BADDFF', 0], [this.theme().ambientGlowTop, 1]]
        })
        .opacity(this.quiet ? 0.08 : 0.35)
      // The wave is static. Keep scrolling text off the live blur path.
      Image($r('app.media.horca_tide'))
        .width('100%')
        .height('55%')
        .objectFit(ImageFit.Fill)
        .opacity(this.quiet ? 0.09 : this.waveStrength * (this.theme().isDark ? 0.27 : 0.84))
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no-hide-descendants')
  }
}
