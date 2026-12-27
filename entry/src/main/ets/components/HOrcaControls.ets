import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

// Tint only the SVG strokes. Filling the path closes open outlines, and
// inverting an entire layer also changes the glass behind transparent pixels.
@Component
export struct HOrcaAction {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @Prop label: string = '';
  @Prop primary: boolean = true;
  @Prop busy: boolean = false;
  @Prop available: boolean = true;
  icon?: Resource;
  action: () => void = () => {};

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private ink(): string {
    return this.primary ? this.theme().buttonPrimaryText : this.theme().textPrimary;
  }

  build() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 9 }) {
        if (this.busy) {
          LoadingProgress().width(19).height(19).color(this.ink())
        } else if (this.icon) {
          Image(this.icon).width(21).height(21).colorFilter(this.ink())
        }
        Text(this.label).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.ink())
      }
    }
    .width('100%')
    .height(54)
    .backgroundColor(this.primary ? this.theme().buttonPrimaryBg : this.theme().glassCardBg)
    .linearGradient({
      angle: 168,
      colors: this.primary
        ? (this.theme().isDark
          ? [['#FFFFFF', 0], ['#F3F4F6', 0.54], ['#E3E5EA', 1]]
          : [['#343539', 0], ['#18191C', 0.54], ['#111215', 1]])
        : [['#32FFFFFF', 0], ['#00FFFFFF', 1]]
    })
    .border({ width: 1, color: this.primary ? '#30FFFFFF' : this.theme().glassBorder })
    .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
    .enabled(this.available && !this.busy)
    .accessibilityText(this.label)
    .onClick(() => this.action())
  }
}

@Component
export struct HOrcaHero {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @Prop title: string = '你好，我是 KoraDeck';
  @Prop subtitle: string = '今天想一起做点什么？';
  @Prop compact: boolean = false;
  @Prop pairing: boolean = false;

  build() {
    Column() {
      if (!this.compact) {
        Image(this.pairing ? $r('app.media.horca_pair') : $r('app.media.horca_orca'))
          .width(this.pairing ? 236 : 188)
          .aspectRatio(1.5)
          .objectFit(ImageFit.Contain)
          .accessibilityLevel('no')
          .margin({ bottom: 28 })
      }
      Text(this.title)
        .fontSize(this.compact ? 20 : (this.pairing ? 29 : 27))
        .fontWeight(FontWeight.Bold)
        .fontColor(getTheme(this.colorScheme).textPrimary)
        .textAlign(TextAlign.Center)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.subtitle)
        .fontSize(this.pairing ? 15 : 16)
        .lineHeight(26)
        .fontColor(getTheme(this.colorScheme).textMuted)
        .textAlign(TextAlign.Center)
        .margin({ top: this.compact ? 4 : 12 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}
