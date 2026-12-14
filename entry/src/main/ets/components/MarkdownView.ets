import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { MarkdownBlock, MarkdownInlineSpan, MarkdownParser } from './MarkdownParser';
import { getTheme, ThemePalette } from '../theme/AppTheme';

@Component
export struct MarkdownView {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @Prop @Watch('onContentChange') content: string = '';
  @Prop baseFontSize: number = 15;
  onLinkClick: (url: string, label: string) => void = () => {};
  @State private blocks: MarkdownBlock[] = [];

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.blocks = MarkdownParser.parseBlocks(this.content);
  }

  onContentChange(): void {
    this.blocks = MarkdownParser.parseBlocks(this.content);
  }

  private copyCode(code: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, code);
      pasteboard.getSystemPasteboard().setData(data)
        .then(() => {
          try {
            promptAction.showToast({ message: '代码已复制', duration: 1600 });
          } catch {
            // ignore
          }
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private headingFontSize(level: number): number {
    if (level === 1) {
      return 19;
    }
    if (level === 2) {
      return 17;
    }
    if (level === 3) {
      return 16;
    }
    return 15;
  }

  @Builder
  private buildRichSpans(spans: MarkdownInlineSpan[], fontSize: number, defaultColor: string, forceBold: boolean) {
    Text() {
      ForEach(spans, (span: MarkdownInlineSpan, idx: number) => {
        if (span.kind === 'bold') {
          Span(span.text)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .fontSize(fontSize)
        } else if (span.kind === 'italic') {
          Span(span.text)
            .fontStyle(FontStyle.Italic)
            .fontWeight(forceBold ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(defaultColor)
            .fontSize(fontSize)
        } else if (span.kind === 'bold-italic') {
          Span(span.text)
            .fontWeight(FontWeight.Bold)
            .fontStyle(FontStyle.Italic)
            .fontColor(this.theme().textPrimary)
            .fontSize(fontSize)
        } else if (span.kind === 'code') {
          Span(` ${span.text} `)
            .fontFamily('monospace')
            .fontColor(this.theme().inlineCodeText)
            .fontSize(Math.max(12, fontSize - 1))
            .fontWeight(FontWeight.Medium)
            .textBackgroundStyle({ color: this.theme().inlineCodeBg, radius: 4 })
        } else if (span.kind === 'strike') {
          Span(span.text)
            .decoration({ type: TextDecorationType.LineThrough, color: this.theme().textMuted })
            .fontColor(this.theme().textMuted)
            .fontSize(fontSize)
        } else if (span.kind === 'link') {
          Span(span.text)
            .fontColor(this.theme().accentSoftText)
            .decoration({ type: TextDecorationType.Underline, color: this.theme().accentSoftText })
            .fontSize(fontSize)
            .onClick(() => {
              this.onLinkClick(span.url, span.text);
            })
        } else {
          Span(span.text)
            .fontWeight(forceBold ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(defaultColor)
            .fontSize(fontSize)
        }
      }, (_span: MarkdownInlineSpan, idx: number) => `${idx}_${_span.kind}_${_span.text.length}_${_span.url.length}_${this.colorScheme}`)
    }
    .width('100%')
    .lineHeight(Math.round(fontSize * 1.55))
    .wordBreak(WordBreak.BREAK_WORD)
    .copyOption(CopyOptions.LocalDevice)
  }

  build() {
    Column({ space: 8 }) {
      ForEach(this.blocks, (block: MarkdownBlock, bIdx: number) => {
        if (block.kind === 'heading') {
          Column() {
            this.buildRichSpans(block.spans, this.headingFontSize(block.level), this.theme().textPrimary, true)
          }
          .width('100%')
          .margin({ top: bIdx === 0 ? 0 : 4 })
          .alignItems(HorizontalAlign.Start)
        } else if (block.kind === 'code') {
          Column({ space: 0 }) {
            Row() {
              Text(block.language.length > 0 ? block.language : 'code')
                .fontSize(11)
                .fontColor(this.theme().textMuted)
                .fontFamily('monospace')
              Blank()
              Text('复制代码')
                .fontSize(11)
                .fontColor(this.theme().accentSoftText)
                .onClick(() => {
                  this.copyCode(block.rawText);
                })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor(this.theme().codeHeaderBg)
            .border({ width: { bottom: 1 }, color: this.theme().border })

            Scroll() {
              Text(block.rawText)
                .fontSize(12)
                .fontColor(this.theme().codeText)
                .fontFamily('monospace')
                .lineHeight(19)
                .copyOption(CopyOptions.LocalDevice)
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
            .padding(10)
            .align(Alignment.TopStart)
          }
          .width('100%')
          .backgroundColor(this.theme().codeBlockBg)
          .borderRadius(10)
          .border({ width: 1, color: this.theme().border })
          .clip(true)
        } else if (block.kind === 'quote') {
          Row({ space: 10 }) {
            Column()
              .width(3)
              .constraintSize({ minHeight: 20 })
              .backgroundColor('#58A6FF')
              .borderRadius(2)
            Column() {
              this.buildRichSpans(block.spans, Math.max(13, this.baseFontSize - 1), this.theme().quoteText, false)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .backgroundColor(this.theme().quoteBg)
          .borderRadius(8)
          .alignItems(VerticalAlign.Top)
        } else if (block.kind === 'list-item') {
          Row({ space: 6 }) {
            Text(block.marker)
              .fontSize(block.ordered ? this.baseFontSize - 1 : this.baseFontSize)
              .fontColor(block.ordered ? this.theme().accentSoftText : this.theme().textMuted)
              .fontWeight(FontWeight.Medium)
              .lineHeight(Math.round(this.baseFontSize * 1.55))
              .constraintSize({ minWidth: block.ordered ? 20 : 12 })

            Column() {
              this.buildRichSpans(block.spans, this.baseFontSize, this.theme().textPrimary, false)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding({ left: block.level * 14 })
          .alignItems(VerticalAlign.Top)
        } else if (block.kind === 'hr') {
          Divider()
            .color(this.theme().divider)
            .strokeWidth(1)
            .width('100%')
            .margin({ top: 4, bottom: 4 })
        } else if (block.kind === 'table') {
          Scroll() {
            Column() {
              // Header row
              Row() {
                ForEach(block.tableHeaders, (cell: string, hIdx: number) => {
                  Column() {
                    this.buildRichSpans(MarkdownParser.parseInline(cell), 12, this.theme().textPrimary, true)
                  }
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .constraintSize({ minWidth: 84, maxWidth: 180 })
                  .alignItems(HorizontalAlign.Start)
                }, (cell: string, hIdx: number) => `th_${hIdx}_${cell.length}_${this.colorScheme}`)
              }
              .backgroundColor(this.theme().tableHeaderBg)
              .border({ width: { bottom: 1 }, color: this.theme().border })

              // Data rows
              ForEach(block.tableRows, (row: string[], rIdx: number) => {
                Row() {
                  ForEach(row, (cell: string, cIdx: number) => {
                    Column() {
                      this.buildRichSpans(MarkdownParser.parseInline(cell), 12, this.theme().textSecondary, false)
                    }
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .constraintSize({ minWidth: 84, maxWidth: 180 })
                    .alignItems(HorizontalAlign.Start)
                  }, (cell: string, cIdx: number) => `td_${rIdx}_${cIdx}_${cell.length}_${this.colorScheme}`)
                }
                .border({ width: { bottom: 1 }, color: this.theme().divider })
              }, (_row: string[], rIdx: number) => `tr_${rIdx}_${this.colorScheme}`)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .backgroundColor(this.theme().codeBlockBg)
          .borderRadius(8)
          .border({ width: 1, color: this.theme().border })
        } else {
          // Normal paragraph
          this.buildRichSpans(block.spans, this.baseFontSize, this.theme().textPrimary, false)
        }
      }, (block: MarkdownBlock, bIdx: number) => `${bIdx}_${block.kind}_${block.rawText.length}_${this.colorScheme}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
