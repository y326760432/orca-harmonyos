import { getTheme } from '../theme/AppTheme';
import { DocumentFormatIcon } from './DocumentFormatIcon';

@Component
export struct DocumentFileActions {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @Prop fileName: string = '';
  @Prop format: string = '';
  @Prop detail: string = '';
  @Prop allowSystemPreview: boolean = false;
  onSave: () => void = () => {};
  onSystemPreview: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column({ space: 14 }) {
      Row() {
        Text('文件操作')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.colorScheme).textPrimary)
        Blank()
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(15)
            .fontColor([getTheme(this.colorScheme).textPrimary])
        }
        .width(40)
        .height(40)
        .backgroundColor(getTheme(this.colorScheme).buttonSecondaryBg)
        .accessibilityText('关闭')
        .onClick(() => this.onClose())
      }
      .width('100%')

      Row({ space: 10 }) {
        DocumentFormatIcon({ format: this.format })

        Column({ space: 4 }) {
          Text(this.fileName)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(getTheme(this.colorScheme).textPrimary)
          if (this.detail.length > 0 || this.format.length > 0) {
            Text(this.detail || this.format)
              .fontSize(12)
              .fontColor(getTheme(this.colorScheme).textMuted)
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(12)
      .borderRadius(12)
      .backgroundColor(getTheme(this.colorScheme).subCardBg)

      Button('保存为本地文件', { type: ButtonType.Capsule })
        .width('100%')
        .height(44)
        .fontColor(getTheme(this.colorScheme).buttonPrimaryText)
        .backgroundColor(getTheme(this.colorScheme).buttonPrimaryBg)
        .onClick(() => this.onSave())

      if (this.allowSystemPreview) {
        Button('使用系统预览', { type: ButtonType.Capsule })
          .width('100%')
          .height(44)
          .fontColor(getTheme(this.colorScheme).textPrimary)
          .backgroundColor(getTheme(this.colorScheme).buttonSecondaryBg)
          .onClick(() => this.onSystemPreview())
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 20, bottom: Math.max(24, this.navBarHeightVp + 12) })
  }
}
