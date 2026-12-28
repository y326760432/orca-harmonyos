import { getTheme } from '../theme/AppTheme';

@Component
export struct DocumentFileCard {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @Prop fileName: string = '';
  @Prop format: string = '';
  @Prop detail: string = '';
  onOpen: () => void = () => {};
  onActions: () => void = () => {};

  build() {
    Row({ space: 8 }) {
      Row({ space: 9 }) {
        Text(this.format === 'Excel' ? 'XLS' : (this.format === 'Word' ? 'DOC' : 'PDF'))
          .width(37)
          .height(34)
          .textAlign(TextAlign.Center)
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.format === 'PDF' ? getTheme(this.colorScheme).dangerSoftText :
            getTheme(this.colorScheme).accentSoftText)
          .borderRadius(8)
          .backgroundColor(this.format === 'PDF' ? getTheme(this.colorScheme).dangerSoftBg :
            getTheme(this.colorScheme).accentSoftBg)
        Column({ space: 3 }) {
          Text(this.fileName)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.colorScheme).textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.detail || this.format)
            .fontSize(11)
            .fontColor(getTheme(this.colorScheme).textMuted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .height(46)
      .layoutWeight(1)
      .accessibilityText(`预览 ${this.fileName}`)
      .onClick(() => this.onOpen())

      Button('…', { type: ButtonType.Circle })
        .width(44)
        .height(44)
        .padding(0)
        .fontSize(19)
        .fontColor(getTheme(this.colorScheme).textPrimary)
        .backgroundColor(getTheme(this.colorScheme).buttonSecondaryBg)
        .accessibilityText(`${this.fileName}的文件操作`)
        .onClick(() => this.onActions())
    }
    .width('100%')
    .padding({ left: 10, right: 8, top: 5, bottom: 5 })
    .backgroundColor(getTheme(this.colorScheme).subCardBg)
    .borderRadius(12)
    .border({ width: 1, color: getTheme(this.colorScheme).border })
  }
}
