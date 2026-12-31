import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { MarkdownBlock, MarkdownInlineSpan, MarkdownParser } from './MarkdownParser';
import { CodeSyntaxHighlighter, SyntaxToken } from './CodeSyntaxHighlighter';
import { ImagePreviewCache } from '../services/ImagePreviewCache';
import { CachedInlineVisual, InlineVisualCache } from '../services/InlineVisualCache';
import { InlineWebVisualCard } from './InlineWebVisualCard';
import { DocumentFileCard } from './DocumentFileCard';
import { DocumentTransferService } from '../services/DocumentTransferService';
import { VideoTransferService } from '../services/VideoTransferService';
import { FilePreviewService, ParsedFileLink } from '../services/FilePreviewService';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

@Component
export struct MarkdownView {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @Prop @Watch('onContentChange') content: string = '';
  @Prop baseFontSize: number = 15;
  @Prop worktreePath: string = '';
  @Prop sessionId: string = '';
  @Prop imageCacheRevision: number = 0;
  @Prop visualCacheRevision: number = 0;
  @Prop fullScreenTable: boolean = false;
  onLinkClick: (url: string, label: string) => void = () => {};
  onDocumentActions?: (url: string, label: string) => void;
  onTablePreview?: (markdown: string) => void;
  onImageClick: (rawUrl: string, resolvedUri: string, alt: string) => void = () => {};
  onImageRetry: (rawUrl: string) => void = () => {};
  onSvgRetry: (rawUrl: string) => void = () => {};
  onVisualRetry: (file: string) => void = () => {};
  @State private blocks: MarkdownBlock[] = [];
  @State private contentWidth: number = 0;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.blocks = MarkdownParser.parseBlocks(this.content);
  }

  onContentChange(): void {
    this.blocks = MarkdownParser.parseBlocks(this.content);
  }

  private fastHash(text: string): string {
    let hash = 5381;
    const len = text.length;
    for (let i = 0; i < len; i++) {
      hash = ((hash << 5) + hash + text.charCodeAt(i)) | 0;
    }
    return `${len}_${hash >>> 0}`;
  }

  private codeLineKey(tokens: SyntaxToken[]): string {
    let hash = 5381;
    let totalLen = 0;
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      totalLen += t.text.length;
      for (let j = 0; j < t.kind.length; j++) {
        hash = ((hash << 5) + hash + t.kind.charCodeAt(j)) | 0;
      }
      hash = ((hash << 5) + hash + 31) | 0;
      for (let j = 0; j < t.text.length; j++) {
        hash = ((hash << 5) + hash + t.text.charCodeAt(j)) | 0;
      }
    }
    return `${tokens.length}_${totalLen}_${hash >>> 0}`;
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

  private buildCodeBlockLines(rawText: string, language: string): SyntaxToken[][] {
    const lines = rawText.replace(/\r\n/g, '\n').split('\n');
    const out: SyntaxToken[][] = [];
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].length > 0) {
        const lineToks = CodeSyntaxHighlighter.tokenizeLine(lines[i], language);
        out.push(lineToks.length > 0 ? lineToks : [{ kind: 'plain', text: ' ' }]);
      } else {
        out.push([{ kind: 'plain', text: ' ' }]);
      }
    }
    return out.length > 0 ? out : [[{ kind: 'plain', text: ' ' }]];
  }

  private standaloneDocument(block: MarkdownBlock): boolean {
    if (!this.onDocumentActions || (block.kind !== 'paragraph' && block.kind !== 'list-item')) {
      return false;
    }
    const spans = block.spans.filter((span: MarkdownInlineSpan) => span.kind !== 'text' || span.text.trim().length > 0);
    if (spans.length !== 1 || spans[0].kind !== 'link') {
      return false;
    }
    const link = this.documentLink(spans[0]);
    return DocumentTransferService.isDocumentLink(link) || VideoTransferService.isVideoLink(link);
  }

  private documentSpan(block: MarkdownBlock): MarkdownInlineSpan {
    return block.spans.find((span: MarkdownInlineSpan) => span.kind === 'link') as MarkdownInlineSpan;
  }

  private documentLink(span: MarkdownInlineSpan): ParsedFileLink {
    return FilePreviewService.parseLink(span.url, span.text, this.worktreePath);
  }

  private formatForCard(link: ParsedFileLink): string {
    return VideoTransferService.isVideoLink(link)
      ? VideoTransferService.formatName(link.extension)
      : DocumentTransferService.formatName(link.extension);
  }

  @Builder
  private buildDocumentCard(span: MarkdownInlineSpan) {
    DocumentFileCard({
      fileName: this.documentLink(span).displayTitle,
      format: this.formatForCard(this.documentLink(span)),
      onOpen: () => this.onLinkClick(span.url, span.text),
      onActions: () => this.onDocumentActions?.(span.url, span.text)
    })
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
      }, (span: MarkdownInlineSpan, idx: number) => `${idx}_${span.kind}_${this.fastHash(span.text)}_${this.fastHash(span.url)}_${this.colorScheme}`)
    }
    .width('100%')
    .lineHeight(Math.round(fontSize * 1.55))
    .wordBreak(WordBreak.BREAK_WORD)
    .copyOption(CopyOptions.LocalDevice)
  }

  private tableWidth(columnCount: number): number {
    // Use measured width when ready; fall back to a safe width on frame 0 so streaming tables never flash blank.
    const measured = this.contentWidth > 2 ? this.contentWidth : 340;
    const viewportWidth = Math.max(0, measured - 2);
    const fittedColumns = this.fullScreenTable ? 3 : 2;
    return columnCount <= fittedColumns ? viewportWidth : Math.max(viewportWidth, columnCount * 112);
  }

  @Builder
  private buildTableRow(cells: string[], header: boolean) {
    Flex({ alignItems: ItemAlign.Stretch }) {
      ForEach(cells, (cell: string, index: number) => {
        Column() {
          this.buildRichSpans(MarkdownParser.parseInline(cell, true),
            this.fullScreenTable ? this.baseFontSize : Math.max(12, this.baseFontSize - 2),
            header ? this.theme().textPrimary : this.theme().textSecondary, header)
        }
        .layoutWeight(cells.length === 2 ? (index === 0 ? 2 : 3) : 1)
        .alignItems(HorizontalAlign.Start)
        .padding(this.fullScreenTable ? { left: 12, right: 12, top: 10, bottom: 10 } :
          { left: 9, right: 9, top: 7, bottom: 7 })
        .border({ width: { left: index === 0 ? 0 : 1 }, color: this.theme().border })
        .clip(true)
      }, (cell: string, index: number) => `${index}_${this.fastHash(cell)}_${this.colorScheme}`)
    }
    .width('100%')
    .backgroundColor(header ? this.theme().tableHeaderBg :
      (this.fullScreenTable ? this.theme().assistantBubbleBg : this.theme().codeBlockBg))
    .border({ width: { top: header ? 0 : 1 }, color: this.theme().border })
  }

  @Builder
  private buildTable(block: MarkdownBlock) {
    Column() {
      if (this.onTablePreview && !this.fullScreenTable) {
        Row() {
          Text('表格')
            .fontSize(13)
            .fontColor(this.theme().textSecondary)
          Blank()
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
              .fontSize(18)
              .rotate({ angle: 90 })
              .fontColor([this.theme().textPrimary])
          }
          .width(44)
          .height(44)
          .padding(0)
          .borderRadius(10)
          .backgroundColor(Color.Transparent)
          .accessibilityText('全屏查看表格')
          .onClick(() => this.onTablePreview?.(block.rawText))
        }
        .width('100%')
        .padding({ left: 12, right: 4 })
        .backgroundColor(this.theme().tableHeaderBg)
        .border({ width: { bottom: 1 }, color: this.theme().border })
      }

      Scroll() {
        Column() {
          this.buildTableRow(block.tableHeaders, true)
          ForEach(block.tableRows, (row: string[]) => {
            this.buildTableRow(row, false)
          }, (row: string[], index: number) => `${index}_${this.fastHash(row.join('\u0001'))}_${this.colorScheme}`)
        }
        .width(this.tableWidth(block.tableHeaders.length))
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(this.tableWidth(block.tableHeaders.length) > (this.contentWidth > 2 ? this.contentWidth : 340) - 2 ? BarState.Auto : BarState.Off)
      .align(Alignment.TopStart)
      .width('100%')
    }
    .width('100%')
    .backgroundColor(this.fullScreenTable ? this.theme().assistantBubbleBg : this.theme().codeBlockBg)
    .borderRadius(this.fullScreenTable ? 14 : (this.onTablePreview ? 12 : 8))
    .border({ width: 1, color: this.theme().border })
    .clip(true)
  }

  private resolveInlineImageUri(rawUrl: string): string {
    return ImagePreviewCache.getCachedUri(getContext(this), rawUrl, this.worktreePath);
  }

  private displayImageCaption(block: MarkdownBlock): string {
    if (block.imageAlt && block.imageAlt.length > 0) {
      return block.imageAlt;
    }
    const clean = block.imageUrl.split('#')[0].split('?')[0].replace(/\\/g, '/');
    const idx = clean.lastIndexOf('/');
    return idx >= 0 && idx + 1 < clean.length ? clean.slice(idx + 1) : '';
  }

  @Builder
  private buildInlineImageBlock(block: MarkdownBlock) {
    Column({ space: 6 }) {
      if (this.resolveInlineImageUri(block.imageUrl).length > 0) {
        Image(this.resolveInlineImageUri(block.imageUrl))
          .width('100%')
          .constraintSize({ minHeight: 96, maxHeight: 340 })
          .objectFit(ImageFit.Contain)
          .autoResize(true)
          .borderRadius(12)
          .backgroundColor(this.theme().subCardBg)
          .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
          .onClick(() => {
            const uri = this.resolveInlineImageUri(block.imageUrl);
            this.onImageClick(block.imageUrl, uri, this.displayImageCaption(block));
          })
      } else if (ImagePreviewCache.hasFailed(block.imageUrl, this.worktreePath)) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.picture'))
            .fontSize(18)
            .fontColor([this.theme().textMuted])
          Column({ space: 2 }) {
            Text(this.displayImageCaption(block) || '图片')
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('图片加载失败 · 点击重试')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
        .onClick(() => {
          this.onImageRetry(block.imageUrl);
        })
      } else {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(24)
            .height(24)
            .color(this.theme().accent)
          Text('正在加载图片...')
            .fontSize(11.5)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .height(148)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
      }

      if (block.imageAlt && block.imageAlt.length > 0 && this.resolveInlineImageUri(block.imageUrl).length > 0) {
        Text(block.imageAlt)
          .fontSize(11.5)
          .fontColor(this.theme().textMuted)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .padding({ left: block.level * 14, top: 2, bottom: 2 })
    .alignItems(HorizontalAlign.Start)
  }

  private resolveInlineSvg(rawUrl: string): CachedInlineVisual | undefined {
    // Reference visualCacheRevision so ArkUI tracks state updates when cache populates
    const rev = this.visualCacheRevision;
    if (rev < 0) {
      return undefined;
    }
    return InlineVisualCache.getSvg(rawUrl, this.worktreePath);
  }

  private resolveInlineVisual(file: string): CachedInlineVisual | undefined {
    const rev = this.visualCacheRevision;
    if (rev < 0) {
      return undefined;
    }
    return InlineVisualCache.getVisual(this.sessionId, file);
  }

  private blockVisualStateSignature(block: MarkdownBlock, visualRev: number): string {
    if (block.kind === 'svg') {
      const entry = InlineVisualCache.getSvg(block.imageUrl, this.worktreePath);
      return entry ? `${entry.state}_${entry.content.length}` : `loading_0_${visualRev >= 0 ? 'v' : ''}`;
    }
    if (block.kind === 'visual') {
      const entry = InlineVisualCache.getVisual(this.sessionId, block.visualFile);
      return entry ? `${entry.state}_${entry.content.length}` : `loading_0_${visualRev >= 0 ? 'v' : ''}`;
    }
    return '0';
  }

  @Builder
  private buildInlineSvgBlock(block: MarkdownBlock) {
    Column({ space: 4 }) {
      if (this.resolveInlineSvg(block.imageUrl)?.state === 'ready') {
        InlineWebVisualCard({
          mode: 'svg',
          title: this.displayImageCaption(block) || 'SVG 图像',
          htmlDocument: InlineVisualCache.wrapSvgForInlineWeb(
            this.resolveInlineSvg(block.imageUrl)!.content,
            this.theme().isDark
          ),
          contentAspectRatio: this.resolveInlineSvg(block.imageUrl)!.aspectRatio,
          interactive: false,
          onOpenFullscreen: () => {
            this.onLinkClick(block.imageUrl, this.displayImageCaption(block));
          }
        })
      } else if (this.resolveInlineSvg(block.imageUrl)?.state === 'empty') {
        Row({ space: 10 }) {
          Stack({ alignContent: Alignment.Center }) {
            Text('◇')
              .fontSize(14)
              .fontColor(this.theme().textMuted)
          }
          .width(32)
          .height(32)
          .borderRadius(9)
          .backgroundColor(this.theme().cardBg)
          .border({ width: 1, color: this.theme().border })

          Column({ space: 2 }) {
            Text(this.displayImageCaption(block) || 'SVG 图像')
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('SVG 内容为空或无法渲染 · 点击查看源码')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
        .onClick(() => {
          this.onLinkClick(block.imageUrl, this.displayImageCaption(block));
        })
      } else if (this.resolveInlineSvg(block.imageUrl)?.state === 'error') {
        Row({ space: 10 }) {
          Stack({ alignContent: Alignment.Center }) {
            Text('!')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().dangerSoftText)
          }
          .width(32)
          .height(32)
          .borderRadius(9)
          .backgroundColor(this.theme().dangerSoftBg)

          Column({ space: 2 }) {
            Text(this.displayImageCaption(block) || 'SVG 图像')
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('SVG 加载失败 · 点击重试')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
        .onClick(() => {
          this.onSvgRetry(block.imageUrl);
        })
      } else {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(24)
            .height(24)
            .color(this.theme().accent)
          Text('正在加载 SVG...')
            .fontSize(11.5)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .height(136)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
      }
    }
    .width('100%')
    .padding({ left: block.level * 14, top: 2, bottom: 2 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildInlineVisualBlock(block: MarkdownBlock) {
    Column({ space: 4 }) {
      if (this.resolveInlineVisual(block.visualFile)?.state === 'ready') {
        InlineWebVisualCard({
          mode: 'visual',
          title: block.visualTitle.length > 0 ? block.visualTitle : block.visualFile,
          htmlDocument: InlineVisualCache.prepareVisualHtmlForInlineWeb(
            this.resolveInlineVisual(block.visualFile)!.content,
            this.theme().isDark
          ),
          contentAspectRatio: 16 / 9,
          interactive: true,
          onOpenFullscreen: () => {
            this.onLinkClick(block.visualFile, block.visualTitle.length > 0 ? block.visualTitle : block.visualFile);
          }
        })
      } else if (this.resolveInlineVisual(block.visualFile)?.state === 'empty') {
        Row({ space: 10 }) {
          Stack({ alignContent: Alignment.Center }) {
            Text('◇')
              .fontSize(14)
              .fontColor(this.theme().textMuted)
          }
          .width(32)
          .height(32)
          .borderRadius(9)
          .backgroundColor(this.theme().cardBg)
          .border({ width: 1, color: this.theme().border })

          Column({ space: 2 }) {
            Text(block.visualTitle.length > 0 ? block.visualTitle : block.visualFile)
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('画布内容为空 · 点击查看源码')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
        .onClick(() => {
          this.onLinkClick(block.visualFile, block.visualTitle.length > 0 ? block.visualTitle : block.visualFile);
        })
      } else if (this.resolveInlineVisual(block.visualFile)?.state === 'error') {
        Row({ space: 10 }) {
          Stack({ alignContent: Alignment.Center }) {
            Text('!')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().dangerSoftText)
          }
          .width(32)
          .height(32)
          .borderRadius(9)
          .backgroundColor(this.theme().dangerSoftBg)

          Column({ space: 2 }) {
            Text(block.visualTitle.length > 0 ? block.visualTitle : block.visualFile)
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('交互画布加载失败 · 点击重试')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
        .onClick(() => {
          this.onVisualRetry(block.visualFile);
        })
      } else {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(24)
            .height(24)
            .color(this.theme().accent)
          Text('正在加载交互画布...')
            .fontSize(11.5)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .height(148)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(this.theme().subCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().border })
      }
    }
    .width('100%')
    .padding({ top: 2, bottom: 2 })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 8 }) {
      ForEach(this.blocks, (block: MarkdownBlock, bIdx: number) => {
        if (this.standaloneDocument(block)) {
          this.buildDocumentCard(this.documentSpan(block))
        } else if (block.kind === 'image') {
          this.buildInlineImageBlock(block)
        } else if (block.kind === 'svg') {
          this.buildInlineSvgBlock(block)
        } else if (block.kind === 'visual') {
          this.buildInlineVisualBlock(block)
        } else if (block.kind === 'heading') {
          Column() {
            this.buildRichSpans(block.spans, this.headingFontSize(block.level), this.theme().textPrimary, true)
          }
          .width('100%')
          .margin({ top: bIdx === 0 ? 0 : 4 })
          .alignItems(HorizontalAlign.Start)
        } else if (block.kind === 'code') {
          Column({ space: 0 }) {
            Row({ space: 6 }) {
              Circle({ width: 6, height: 6 })
                .fill(this.theme().accent)
              Text(CodeSyntaxHighlighter.languageLabelFor(block.language))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textSecondary)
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
            .border({ width: { bottom: 1 }, color: this.theme().divider })
            .alignItems(VerticalAlign.Center)

            Scroll() {
              Column({ space: 0 }) {
                ForEach(this.buildCodeBlockLines(block.rawText, block.language), (lineTokens: SyntaxToken[], lIdx: number) => {
                  Text() {
                    ForEach(lineTokens, (tok: SyntaxToken, tIdx: number) => {
                      Span(tok.text)
                        .fontColor(CodeSyntaxHighlighter.colorForToken(tok.kind, this.theme()))
                        .fontWeight(tok.kind === 'keyword' ? FontWeight.Medium : FontWeight.Normal)
                        .fontStyle(tok.kind === 'comment' ? FontStyle.Italic : FontStyle.Normal)
                    }, (tok: SyntaxToken, tIdx: number) => `cb_${bIdx}_${lIdx}_${tIdx}_${tok.kind}_${this.fastHash(tok.text)}_${this.colorScheme}`)
                  }
                  .fontSize(12.5)
                  .fontFamily('monospace')
                  .lineHeight(20)
                  .maxLines(1)
                  .copyOption(CopyOptions.LocalDevice)
                }, (lineTokens: SyntaxToken[], lIdx: number) => `cbl_${bIdx}_${lIdx}_${this.codeLineKey(lineTokens)}_${this.colorScheme}`)
              }
              .constraintSize({ minWidth: '100%' })
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Auto)
            .width('100%')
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
          this.buildTable(block)
        } else {
          // Normal paragraph
          this.buildRichSpans(block.spans, this.baseFontSize, this.theme().textPrimary, false)
        }
      }, (block: MarkdownBlock, bIdx: number) => `${bIdx}_${block.kind}_${block.level}_${block.language}_${this.fastHash(block.rawText)}_${block.kind === 'image' ? this.imageCacheRevision : 0}_${this.blockVisualStateSignature(block, this.visualCacheRevision)}_${this.colorScheme}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const width = Number(newArea.width);
      if (Number.isFinite(width) && width !== this.contentWidth) {
        this.contentWidth = width;
      }
    })
  }
}
