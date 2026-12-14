import { promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { webview } from '@kit.ArkWeb';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { FilePreviewRouteParams } from '../services/OrcaModels';
import { FilePreviewKind, FilePreviewService, ParsedFileLink } from '../services/FilePreviewService';
import { formatFileSize } from '../services/FileTransferService';
import { MarkdownView } from '../components/MarkdownView';
import { getTheme, ThemePalette } from '../theme/AppTheme';

interface CodeLineItem {
  num: number;
  text: string;
}

@Entry
@Component
struct FilePreviewPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;

  @State hostId: string = '';
  @State worktreeSelector: string = '';
  @State worktreePath: string = '';
  @State sessionId: string = '';
  @State rawUrl: string = '';
  @State title: string = '文件预览';
  @State subtitle: string = '';
  @State previewKind: FilePreviewKind = 'code';
  @State extension: string = '';
  @State startLine: number = 0;
  @State endLine: number = 0;

  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State errorMessage: string = '';
  @State fileContent: string = '';
  @State codeLines: CodeLineItem[] = [];
  @State truncated: boolean = false;
  @State byteLength: number = 0;
  @State showSource: boolean = false;
  @State wrapLines: boolean = true;
  @State webLoadingProgress: number = 0;

  private webController: webview.WebviewController = new webview.WebviewController();
  private webAttached: boolean = false;
  private codeScroller: Scroller = new Scroller();
  private parsedLink: ParsedFileLink | null = null;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    const params = router.getParams() as FilePreviewRouteParams | undefined;
    if (!params || !params.url) {
      this.phase = 'error';
      this.errorMessage = '缺少文件链接参数';
      return;
    }

    this.hostId = params.hostId || '';
    this.worktreeSelector = params.worktreeSelector || '';
    this.worktreePath = params.worktreePath || '';
    this.sessionId = params.sessionId || '';
    this.rawUrl = params.url;

    const parsed = FilePreviewService.parseLink(params.url, params.label || '', this.worktreePath);
    this.parsedLink = parsed;
    this.title = parsed.displayTitle || '文件预览';
    this.previewKind = parsed.previewKind;
    this.extension = parsed.extension;
    this.startLine = parsed.startLine;
    this.endLine = parsed.endLine;
    this.subtitle = parsed.relativePath.length > 0 ? parsed.relativePath : parsed.hostPath;

    if (!parsed.supported) {
      this.phase = 'error';
      this.errorMessage = '暂不支持预览该类型文件';
      return;
    }

    if (parsed.previewKind === 'web') {
      this.phase = 'ready';
      return;
    }

    // If a specific line range (#L10-L20) was linked on a markdown/html file, default to source view so the user lands right on those lines
    if ((parsed.previewKind === 'markdown' || parsed.previewKind === 'html') && parsed.startLine > 0) {
      this.showSource = true;
    }

    this.loadFile();
  }

  onBackPress(): boolean {
    if (this.phase === 'ready' && this.isShowingWebView()) {
      try {
        if (this.webController.accessBackward()) {
          this.webController.backward();
          return true;
        }
      } catch {
        // ignore
      }
    }
    return false;
  }

  private isShowingWebView(): boolean {
    return this.previewKind === 'web' || (this.previewKind === 'html' && !this.showSource);
  }

  private isShowingCodeView(): boolean {
    return this.previewKind === 'code' || (this.previewKind !== 'web' && this.showSource);
  }

  private showToast(message: string): void {
    try {
      promptAction.showToast({ message, duration: 2000 });
    } catch {
      // ignore
    }
  }

  private copyText(text: string, hint: string = '已复制到剪贴板'): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data)
        .then(() => {
          this.showToast(hint);
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private buildCodeLines(content: string): CodeLineItem[] {
    const raw = content.replace(/\r\n/g, '\n').split('\n');
    const out: CodeLineItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      out.push({ num: i + 1, text: raw[i] });
    }
    return out;
  }

  private prepareHtmlForMobile(rawHtml: string): string {
    const trimmed = rawHtml.trim();
    if (this.extension === 'svg' && !trimmed.toLowerCase().includes('<html')) {
      const bg = this.theme().isDark ? '#0D1117' : '#FFFFFF';
      return `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"><style>html,body{margin:0;padding:16px;background:${bg};display:flex;justify-content:center;align-items:flex-start;min-height:100vh;box-sizing:border-box;}svg{max-width:100%;height:auto;}</style></head><body>${rawHtml}</body></html>`;
    }
    const lower = trimmed.toLowerCase();
    if (lower.includes('<meta') && lower.includes('viewport')) {
      return rawHtml;
    }
    const viewportTag = '<meta name="viewport" content="width=device-width, initial-scale=1.0">';
    const headIdx = lower.indexOf('<head>');
    if (headIdx >= 0) {
      return `${rawHtml.slice(0, headIdx + 6)}${viewportTag}${rawHtml.slice(headIdx + 6)}`;
    }
    if (lower.includes('<html')) {
      return `${viewportTag}${rawHtml}`;
    }
    const bg = this.theme().isDark ? '#0D1117' : '#FFFFFF';
    const fg = this.theme().isDark ? '#E6EDF3' : '#111827';
    return `<!DOCTYPE html><html><head><meta charset="utf-8">${viewportTag}<style>body{margin:0;padding:14px;background:${bg};color:${fg};font-family:-apple-system,BlinkMacSystemFont,sans-serif;line-height:1.6;}</style></head><body>${rawHtml}</body></html>`;
  }

  private loadHtmlIntoWebView(): void {
    if (!this.webAttached || this.previewKind !== 'html' || this.showSource || this.phase !== 'ready') {
      return;
    }
    try {
      const html = this.prepareHtmlForMobile(this.fileContent);
      this.webController.loadData(html, 'text/html', 'UTF-8', 'https://orca-preview.local/', '');
    } catch (e) {
      this.showToast(`HTML 渲染异常：${(e as Error).message}`);
    }
  }

  private scrollToTargetLine(): void {
    if (this.startLine <= 0 || this.codeLines.length === 0) {
      return;
    }
    const targetIdx = Math.max(0, Math.min(this.codeLines.length - 1, this.startLine - 3));
    setTimeout(() => {
      try {
        this.codeScroller.scrollToIndex(targetIdx, false, ScrollAlign.START);
      } catch {
        // ignore
      }
    }, 80);
  }

  private async loadFile(): Promise<void> {
    if (!this.parsedLink) {
      return;
    }
    this.phase = 'loading';
    this.errorMessage = '';

    try {
      if (this.hostId.length === 0) {
        throw new Error('缺少主机连接信息');
      }
      let rpc = HostSessionManager.getInstance().getActiveRpc(this.hostId);
      if (!rpc || rpc.getSnapshot().state !== 'connected') {
        const bundle = await HostSessionManager.getInstance().ensureConnected(this.hostId);
        rpc = bundle.rpc;
      }

      const res = await FilePreviewService.loadRemoteFileContent(
        rpc,
        this.worktreeSelector,
        this.worktreePath,
        this.parsedLink,
        this.sessionId
      );
      if (!res.ok) {
        this.phase = 'error';
        this.errorMessage = res.errorMessage;
        return;
      }

      this.fileContent = res.content;
      this.codeLines = this.buildCodeLines(res.content);
      this.truncated = res.truncated;
      this.byteLength = res.byteLength;
      if (res.resolvedPath.length > 0) {
        this.subtitle = res.resolvedPath;
      }
      this.phase = 'ready';

      if (this.isShowingCodeView()) {
        this.scrollToTargetLine();
      } else if (this.previewKind === 'html') {
        setTimeout(() => {
          this.loadHtmlIntoWebView();
        }, 60);
      }
    } catch (e) {
      this.phase = 'error';
      this.errorMessage = (e as Error).message;
    }
  }

  private openNestedLink(url: string, label: string): void {
    const parsed = FilePreviewService.parseLink(url, label, this.worktreePath);
    if (!parsed.supported) {
      this.showToast('暂不支持预览该类型链接');
      return;
    }
    const nextParams: FilePreviewRouteParams = {
      hostId: this.hostId,
      worktreeSelector: this.worktreeSelector,
      worktreePath: this.worktreePath,
      sessionId: this.sessionId,
      url,
      label
    };
    router.pushUrl({
      url: 'pages/FilePreviewPage',
      params: nextParams
    }).catch((err: Error) => {
      this.showToast(`打开链接失败：${err.message}`);
    });
  }

  private isHighlightedLine(lineNum: number): boolean {
    if (this.startLine <= 0) {
      return false;
    }
    const upper = this.endLine >= this.startLine ? this.endLine : this.startLine;
    return lineNum >= this.startLine && lineNum <= upper;
  }

  private lineRangeBadgeText(): string {
    if (this.startLine <= 0) {
      return '';
    }
    if (this.endLine > this.startLine) {
      return `L${this.startLine}-L${this.endLine}`;
    }
    return `L${this.startLine}`;
  }

  private metaSubtitleText(): string {
    const parts: string[] = [];
    if (this.subtitle.length > 0) {
      parts.push(this.subtitle);
    }
    const range = this.lineRangeBadgeText();
    if (range.length > 0) {
      parts.push(range);
    }
    if (this.byteLength > 0) {
      parts.push(formatFileSize(this.byteLength));
    }
    return parts.join(' · ');
  }

  private gutterWidthVp(): number {
    const total = this.codeLines.length;
    if (total >= 10000) {
      return 50;
    }
    if (total >= 1000) {
      return 44;
    }
    if (total >= 100) {
      return 38;
    }
    return 32;
  }

  private togglePreviewSource(): void {
    this.showSource = !this.showSource;
    if (this.showSource) {
      this.scrollToTargetLine();
    } else if (this.previewKind === 'html') {
      this.webAttached = false;
    }
  }

  @Builder
  private buildCodeLineRow(line: CodeLineItem) {
    Row({ space: 0 }) {
      Column()
        .width(3)
        .height('100%')
        .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().accent : Color.Transparent)

      Text(`${line.num}`)
        .width(this.gutterWidthVp())
        .fontSize(11)
        .fontFamily('monospace')
        .fontColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftText : this.theme().textMuted)
        .textAlign(TextAlign.End)
        .padding({ right: 10, top: 2, bottom: 2 })

      if (this.wrapLines) {
        Text(line.text.length > 0 ? line.text : ' ')
          .fontSize(12)
          .fontFamily('monospace')
          .fontColor(this.theme().codeText)
          .lineHeight(19)
          .layoutWeight(1)
          .padding({ right: 12, top: 2, bottom: 2 })
          .wordBreak(WordBreak.BREAK_WORD)
          .copyOption(CopyOptions.LocalDevice)
      } else {
        Text(line.text.length > 0 ? line.text : ' ')
          .fontSize(12)
          .fontFamily('monospace')
          .fontColor(this.theme().codeText)
          .lineHeight(19)
          .padding({ right: 16, top: 2, bottom: 2 })
          .copyOption(CopyOptions.LocalDevice)
      }
    }
    .width(this.wrapLines ? '100%' : undefined)
    .constraintSize({ minWidth: '100%', minHeight: 22 })
    .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftBg : Color.Transparent)
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Column() {
      // Top Navigation Bar
      Row({ space: 8 }) {
        Button('‹')
          .fontSize(22)
          .fontColor(this.theme().textPrimary)
          .backgroundColor(this.theme().buttonSecondaryBg)
          .borderRadius(18)
          .width(34)
          .height(34)
          .padding(0)
          .onClick(() => {
            router.back();
          })

        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          Text(this.metaSubtitleText())
            .fontSize(11)
            .fontColor(this.theme().textMuted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.phase === 'ready' && (this.previewKind === 'html' || this.previewKind === 'markdown')) {
          Button(this.showSource ? (this.previewKind === 'html' ? '预览' : '渲染') : '源码')
            .fontSize(12)
            .fontColor(this.theme().accentSoftText)
            .backgroundColor(this.theme().accentSoftBg)
            .borderRadius(9)
            .height(30)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              this.togglePreviewSource();
            })
        }

        if (this.phase === 'ready' && this.isShowingCodeView()) {
          Button(this.wrapLines ? '横滚' : '换行')
            .fontSize(12)
            .fontColor(this.theme().textSecondary)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(9)
            .height(30)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              this.wrapLines = !this.wrapLines;
            })
        }

        if (this.phase === 'ready') {
          Button('复制')
            .fontSize(12)
            .fontColor(this.theme().textSecondary)
            .backgroundColor(this.theme().buttonSecondaryBg)
            .borderRadius(9)
            .height(30)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              if (this.previewKind === 'web') {
                this.copyText(this.rawUrl, '链接已复制');
              } else {
                this.copyText(this.fileContent, '文件内容已复制');
              }
            })
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 8, bottom: 10 })
      .backgroundColor(this.theme().headerBg)
      .border({ width: { bottom: 1 }, color: this.theme().divider })

      // Optional info strip (truncated notice or target line jump)
      if (this.phase === 'ready' && (this.truncated || (this.startLine > 0 && this.isShowingCodeView()))) {
        Row({ space: 8 }) {
          if (this.truncated) {
            Text('文件较大，仅展示前段内容')
              .fontSize(11)
              .fontColor('#D29922')
          }
          Blank()
          if (this.startLine > 0 && this.isShowingCodeView()) {
            Text(`定位 ${this.lineRangeBadgeText()}`)
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
              .onClick(() => {
                this.scrollToTargetLine();
              })
          }
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .backgroundColor(this.theme().subCardBg)
        .border({ width: { bottom: 1 }, color: this.theme().divider })
      }

      // Main Preview Area
      if (this.phase === 'loading') {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(34)
            .height(34)
            .color(this.theme().accent)
          Text('正在读取文件内容...')
            .fontSize(14)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.phase === 'error') {
        Column({ space: 12 }) {
          Text('无法打开文件预览')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
          Text(this.errorMessage)
            .fontSize(13)
            .fontColor(this.theme().dangerSoftText)
            .textAlign(TextAlign.Center)
            .padding(14)
            .backgroundColor(this.theme().dangerSoftBg)
            .borderRadius(12)
            .width('86%')
          Row({ space: 10 }) {
            Button('重试')
              .height(38)
              .fontSize(13)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(10)
              .padding({ left: 20, right: 20 })
              .onClick(() => {
                this.loadFile();
              })
            Button('复制路径')
              .height(38)
              .fontSize(13)
              .fontColor(this.theme().textPrimary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(10)
              .padding({ left: 16, right: 16 })
              .onClick(() => {
                this.copyText(this.subtitle || this.rawUrl, '路径已复制');
              })
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.isShowingWebView()) {
        // HTML local content preview or Web URL preview via ArkWeb
        Column() {
          if (this.webLoadingProgress > 0 && this.webLoadingProgress < 100) {
            Progress({ value: this.webLoadingProgress, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(2)
              .color(this.theme().accent)
          }

          Web({
            src: this.previewKind === 'web' ? this.rawUrl : '',
            controller: this.webController
          })
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .zoomAccess(true)
            .overviewModeAccess(true)
            .mixedMode(MixedMode.All)
            .backgroundColor(this.theme().pageBg)
            .width('100%')
            .layoutWeight(1)
            .onControllerAttached(() => {
              this.webAttached = true;
              if (this.previewKind === 'html') {
                this.loadHtmlIntoWebView();
              }
            })
            .onProgressChange((event) => {
              if (event) {
                this.webLoadingProgress = event.newProgress;
              }
            })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ bottom: this.navBarHeightVp })
      } else if (this.previewKind === 'markdown' && !this.showSource) {
        // Native rendered Markdown viewer
        Scroll() {
          Column() {
            MarkdownView({
              content: this.fileContent,
              baseFontSize: 15,
              onLinkClick: (url: string, label: string) => {
                this.openNestedLink(url, label);
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: Math.max(24, this.navBarHeightVp + 16) })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().cardBg)
        .align(Alignment.TopStart)
      } else if (this.wrapLines) {
        // Line-numbered Code / Text viewer (word-wrap mode with smooth List virtualization)
        List({ scroller: this.codeScroller }) {
          ForEach(this.codeLines, (line: CodeLineItem) => {
            ListItem() {
              this.buildCodeLineRow(line)
            }
          }, (line: CodeLineItem) => `${line.num}_${line.text.length}_${this.isHighlightedLine(line.num) ? '1' : '0'}_${this.colorScheme}`)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().codeBlockBg)
        .padding({ top: 8, bottom: Math.max(20, this.navBarHeightVp + 12) })
      } else {
        // Line-numbered Code / Text viewer (horizontal scroll mode for wide code lines)
        Scroll() {
          Scroll() {
            Column() {
              ForEach(this.codeLines, (line: CodeLineItem) => {
                this.buildCodeLineRow(line)
              }, (line: CodeLineItem) => `h_${line.num}_${line.text.length}_${this.isHighlightedLine(line.num) ? '1' : '0'}_${this.colorScheme}`)
            }
            .alignItems(HorizontalAlign.Start)
            .padding({ top: 8, bottom: Math.max(20, this.navBarHeightVp + 12) })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Auto)
          .align(Alignment.TopStart)
        }
        .scrollable(ScrollDirection.Vertical)
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().codeBlockBg)
        .align(Alignment.TopStart)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
