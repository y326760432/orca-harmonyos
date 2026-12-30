import { LengthMetrics, promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { webview } from '@kit.ArkWeb';
import { ArkWebProxyManager } from '../transport/proxy/ArkWebProxyManager';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { utf8Encode } from '../transport/crypto/CryptoPrimitives';
import { FilePreviewRouteParams } from '../services/OrcaModels';
import {
  FilePreviewKind,
  FilePreviewService,
  ParsedFileLink,
  PreloadedHtmlAsset
} from '../services/FilePreviewService';
import { formatFileSize } from '../services/FileTransferService';
import { DocumentTransferService } from '../services/DocumentTransferService';
import { VideoTransferService } from '../services/VideoTransferService';
import { CodeSyntaxHighlighter, SyntaxToken } from '../components/CodeSyntaxHighlighter';
import { MarkdownParser } from '../components/MarkdownParser';
import { MarkdownView } from '../components/MarkdownView';
import { SettingsTitleBar } from '../components/SettingsTitleBar';
import { ImagePreviewCache } from '../services/ImagePreviewCache';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';

const PREVIEW_VIRTUAL_ORIGIN = 'https://orca-preview.local';
const REVIEW_VIRTUAL_ORIGIN = 'https://horca-review.invalid';
const REVIEW_PREVIEW_POLICY = "sandbox allow-scripts allow-same-origin; default-src 'none'; " +
  "script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; " +
  "media-src data: blob:; connect-src 'none'; form-action 'none'; base-uri 'none'";
const CODE_FONT_SIZE: number = 12.5;
const CODE_LINE_HEIGHT: number = 21;
const CODE_ROW_HEIGHT: number = 23;
const GUTTER_FONT_SIZE: number = 11;

interface CodeLineItem {
  num: number;
  text: string;
  tokens: SyntaxToken[];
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
  @State isTablePreview: boolean = false;
  @State isolatedReview: boolean = false;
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
  @State wrapLines: boolean = false;
  @State webLoadingProgress: number = 0;
  @State webEntryUrl: string = '';
  @State imageCacheRevision: number = 0;
  @State lightboxImageUri: string = '';
  @State lightboxImageTitle: string = '';

  private webController: webview.WebviewController = new webview.WebviewController();
  private htmlEntryVirtualPath: string = '__preview__.html';
  private htmlAssetMap: Map<string, PreloadedHtmlAsset> = new Map();
  private codeScroller: Scroller = new Scroller();
  private codeVerticalScroller: Scroller = new Scroller();
  private parsedLink: ParsedFileLink | null = null;
  private navStack: NavPathStack = new NavPathStack();

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    const params = router.getParams() as FilePreviewRouteParams | undefined;
    if (!params || (!params.url && typeof params.tableMarkdown !== 'string')) {
      this.phase = 'error';
      this.errorMessage = '缺少文件链接参数';
      return;
    }

    this.hostId = params.hostId || '';
    this.worktreeSelector = params.worktreeSelector || '';
    this.worktreePath = params.worktreePath || '';
    this.sessionId = params.sessionId || '';
    this.isolatedReview = params.isolatedReview === true;

    if (typeof params.tableMarkdown === 'string') {
      this.isTablePreview = true;
      this.title = '表格';
      this.previewKind = 'markdown';
      const blocks = MarkdownParser.parseBlocks(params.tableMarkdown);
      if (blocks.length === 1 && blocks[0].kind === 'table') {
        this.fileContent = blocks[0].rawText;
        this.phase = 'ready';
      } else {
        this.phase = 'error';
      }
      return;
    }

    this.rawUrl = params.url;

    const parsed = FilePreviewService.parseLink(params.url, params.label || '', this.worktreePath);
    this.parsedLink = parsed;
    this.title = parsed.displayTitle || '文件预览';
    this.previewKind = parsed.previewKind;
    this.extension = parsed.extension;
    this.startLine = parsed.startLine;
    this.endLine = parsed.endLine;
    this.subtitle = parsed.relativePath.length > 0 ? parsed.relativePath : parsed.hostPath;

    if (this.isolatedReview && parsed.previewKind !== 'html') {
      this.phase = 'error';
      this.errorMessage = '只支持本地 HTML 审核原型';
      return;
    }
    if (!parsed.supported) {
      this.phase = 'error';
      this.errorMessage = '暂不支持预览该类型文件';
      return;
    }

    if (parsed.previewKind === 'web') {
      this.webEntryUrl = parsed.rawUrl;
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
    if (this.lightboxImageUri.length > 0) {
      this.lightboxImageUri = '';
      return true;
    }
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
    if (content.length === 0) {
      return [];
    }
    const raw = content.replace(/\r\n/g, '\n').split('\n');
    const out: CodeLineItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      const lineText = raw[i];
      out.push({
        num: i + 1,
        text: lineText,
        tokens: CodeSyntaxHighlighter.tokenizeLine(lineText, this.extension)
      });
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
    const headMatch = /<head\b[^>]*>/i.exec(rawHtml);
    if (headMatch && headMatch.index !== undefined) {
      const insertPos = headMatch.index + headMatch[0].length;
      return `${rawHtml.slice(0, insertPos)}${viewportTag}${rawHtml.slice(insertPos)}`;
    }
    const htmlMatch = /<html\b[^>]*>/i.exec(rawHtml);
    if (htmlMatch && htmlMatch.index !== undefined) {
      const insertPos = htmlMatch.index + htmlMatch[0].length;
      return `${rawHtml.slice(0, insertPos)}<head><meta charset="utf-8">${viewportTag}</head>${rawHtml.slice(insertPos)}`;
    }
    const bg = this.theme().isDark ? '#0D1117' : '#FFFFFF';
    const fg = this.theme().isDark ? '#E6EDF3' : '#111827';
    return `<!DOCTYPE html><html><head><meta charset="utf-8">${viewportTag}<style>body{margin:0;padding:14px;background:${bg};color:${fg};font-family:-apple-system,BlinkMacSystemFont,sans-serif;line-height:1.6;}</style></head><body>${rawHtml}</body></html>`;
  }

  private buildVirtualEntryPath(resolvedPath: string): string {
    const rel = FilePreviewService.computeRelativePath(resolvedPath, this.worktreePath);
    const candidate = rel.length > 0 ? rel : FilePreviewService.extractBasename(resolvedPath);
    const cleaned = FilePreviewService.normalizeSlashes(candidate)
      .split('/')
      .filter((seg: string) => seg.length > 0 && seg !== '.' && seg !== '..')
      .join('/');
    return cleaned.length > 0 ? cleaned : '__preview__.html';
  }

  private buildVirtualOriginUrl(virtualPath: string): string {
    const encoded = virtualPath
      .split('/')
      .map((seg: string) => encodeURIComponent(seg))
      .join('/');
    return `${this.isolatedReview ? REVIEW_VIRTUAL_ORIGIN : PREVIEW_VIRTUAL_ORIGIN}/${encoded}`;
  }

  private buildWebTextResponse(statusCode: number, reason: string, mimeType: string, text: string): WebResourceResponse {
    const resp = new WebResourceResponse();
    resp.setResponseCode(statusCode);
    resp.setReasonMessage(reason);
    resp.setResponseMimeType(mimeType);
    resp.setResponseEncoding('utf-8');
    if (this.isolatedReview) {
      resp.setResponseHeader([
        { headerKey: 'Cache-Control', headerValue: 'no-store' },
        { headerKey: 'Content-Security-Policy', headerValue: REVIEW_PREVIEW_POLICY },
        { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' }
      ]);
    } else {
      resp.setResponseHeader([{ headerKey: 'Cache-Control', headerValue: 'no-store' }]);
    }
    const bytes = utf8Encode(text);
    const buf = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    resp.setResponseData(buf);
    resp.setResponseIsReady(true);
    return resp;
  }

  private handleWebInterceptRequest(request: WebResourceRequest): WebResourceResponse | null {
    if (this.previewKind !== 'html') {
      return null;
    }
    const url = request.getRequestUrl();
    if (this.isolatedReview) {
      return url.split('#')[0] === this.webEntryUrl
        ? this.buildWebTextResponse(200, 'OK', 'text/html', this.prepareHtmlForMobile(this.fileContent))
        : this.buildWebTextResponse(403, 'Forbidden', 'text/plain', 'Forbidden');
    }
    const prefix = `${PREVIEW_VIRTUAL_ORIGIN}/`;
    if (!url.startsWith(prefix)) {
      return null;
    }

    let reqPath = url.slice(prefix.length);
    const qIdx = reqPath.indexOf('?');
    if (qIdx >= 0) {
      reqPath = reqPath.slice(0, qIdx);
    }
    const hIdx = reqPath.indexOf('#');
    if (hIdx >= 0) {
      reqPath = reqPath.slice(0, hIdx);
    }
    try {
      reqPath = decodeURIComponent(reqPath);
    } catch {
      // keep raw path
    }
    reqPath = reqPath.replace(/^\/+/, '');

    if (reqPath.length === 0 || reqPath === this.htmlEntryVirtualPath) {
      const preparedHtml = this.prepareHtmlForMobile(this.fileContent);
      return this.buildWebTextResponse(200, 'OK', 'text/html', preparedHtml);
    }

    const asset = this.htmlAssetMap.get(reqPath);
    if (asset) {
      return this.buildWebTextResponse(200, 'OK', asset.mimeType, asset.content);
    }

    hilog.warn(0xFF00, 'OrcaPreview', 'Missing local HTML sub-resource: %{public}s', reqPath);
    return this.buildWebTextResponse(404, 'Not Found', 'text/plain', 'Not Found');
  }

  private scrollToTargetLine(): void {
    if (this.startLine <= 0 || this.codeLines.length === 0) {
      return;
    }
    const targetIdx = Math.max(0, Math.min(this.codeLines.length - 1, this.startLine - 3));
    setTimeout(() => {
      try {
        if (this.wrapLines) {
          this.codeScroller.scrollToIndex(targetIdx, false, ScrollAlign.START);
        } else {
          const yOffset = 8 + targetIdx * CODE_ROW_HEIGHT;
          this.codeVerticalScroller.scrollTo({
            xOffset: 0,
            yOffset,
            animation: { duration: 180, curve: Curve.EaseOut }
          });
        }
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
      if (this.isolatedReview && (!rpc || rpc.getSnapshot().state !== 'connected')) {
        throw new Error('审核原型所在主机已离线，请回到会话重试');
      }
      if (!rpc || rpc.getSnapshot().state !== 'connected') {
        const bundle = await HostSessionManager.getInstance().ensureConnected(this.hostId);
        rpc = bundle.rpc;
      }

      const res = this.isolatedReview
        ? await FilePreviewService.loadReviewHtml(rpc, this.worktreeSelector, this.rawUrl)
        : await FilePreviewService.loadRemoteFileContent(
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

      if (this.previewKind === 'html') {
        const effectivePath = res.resolvedPath.length > 0 ? res.resolvedPath : this.parsedLink.hostPath;
        this.htmlEntryVirtualPath = this.buildVirtualEntryPath(effectivePath);
        this.htmlAssetMap = this.isolatedReview ? new Map<string, PreloadedHtmlAsset>() :
          await FilePreviewService.loadHtmlRelativeAssets(
            rpc,
            this.worktreeSelector,
            this.worktreePath,
            effectivePath,
            res.content,
            this.sessionId
          );
        this.webController = new webview.WebviewController();
        this.webEntryUrl = this.buildVirtualOriginUrl(this.htmlEntryVirtualPath);
      }

      this.phase = 'ready';

      if (this.previewKind === 'markdown' && res.content.length > 0) {
        const inlineImgs = MarkdownParser.extractInlineImageRefs(res.content);
        const ctx = getContext(this);
        for (let k = 0; k < inlineImgs.length; k++) {
          const imgUrl = inlineImgs[k].url;
          ImagePreviewCache.fetchPreviewUri(ctx, rpc, imgUrl, this.worktreeSelector, this.worktreePath)
            .then(() => {
              this.imageCacheRevision += 1;
            })
            .catch(() => {
              this.imageCacheRevision += 1;
            });
        }
      }

      if (this.isShowingCodeView()) {
        this.scrollToTargetLine();
      }
    } catch (e) {
      this.phase = 'error';
      this.errorMessage = (e as Error).message;
    }
  }

  private openNestedLink(url: string, label: string): void {
    const parsed = FilePreviewService.parseLink(url, label, this.worktreePath);
    if (parsed.previewKind === 'image' || ImagePreviewCache.isImageUrlOrPath(url)) {
      const ctx = getContext(this);
      const cached = ImagePreviewCache.getCachedUri(ctx, url, this.worktreePath);
      if (cached.length > 0) {
        this.lightboxImageTitle = label || parsed.displayTitle;
        this.lightboxImageUri = cached;
        return;
      }
      const rpc = HostSessionManager.getInstance().getActiveRpc(this.hostId);
      if (rpc) {
        this.showToast('正在加载图片...');
        ImagePreviewCache.fetchPreviewUri(ctx, rpc, url, this.worktreeSelector, this.worktreePath, true)
          .then((uri: string) => {
            if (uri.length > 0) {
              this.lightboxImageTitle = label || parsed.displayTitle;
              this.lightboxImageUri = uri;
            } else {
              this.showToast('无法加载该图片');
            }
          })
          .catch(() => {
            this.showToast('加载图片失败');
          });
      }
      return;
    }
    if (!parsed.supported && (this.isolatedReview || (!DocumentTransferService.isDocumentLink(parsed) && !VideoTransferService.isVideoLink(parsed)))) {
      this.showToast('暂不支持预览该类型链接');
      return;
    }
    if (this.isolatedReview && VideoTransferService.isVideoLink(parsed)) {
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
    const nextUrl = VideoTransferService.isVideoLink(parsed)
      ? 'pages/VideoPreviewPage'
      : (DocumentTransferService.isDocumentLink(parsed) ? 'pages/DocumentPreviewPage' : 'pages/FilePreviewPage');
    router.pushUrl({
      url: nextUrl,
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
      return 56;
    }
    if (total >= 1000) {
      return 50;
    }
    if (total >= 100) {
      return 44;
    }
    return 40;
  }

  private togglePreviewSource(): void {
    const nextShowSource = !this.showSource;
    if (!nextShowSource && this.previewKind === 'html') {
      // Allocate a fresh WebviewController before re-mounting the Web component
      this.webController = new webview.WebviewController();
      this.webLoadingProgress = 0;
    }
    this.showSource = nextShowSource;
    if (this.showSource) {
      this.scrollToTargetLine();
    }
  }

  @Builder
  private buildHighlightedCodeText(line: CodeLineItem, wrap: boolean) {
    if (wrap) {
      Text() {
        ForEach(line.tokens, (tok: SyntaxToken, idx: number) => {
          Span(tok.text)
            .fontColor(CodeSyntaxHighlighter.colorForToken(tok.kind, this.theme()))
            .fontWeight(tok.kind === 'keyword' ? FontWeight.Medium : FontWeight.Normal)
            .fontStyle(tok.kind === 'comment' ? FontStyle.Italic : FontStyle.Normal)
        }, (_tok: SyntaxToken, idx: number) => `${line.num}_${idx}_${this.colorScheme}`)
      }
      .fontSize(CODE_FONT_SIZE)
      .fontFamily('monospace')
      .lineHeight(CODE_LINE_HEIGHT)
      .layoutWeight(1)
      .padding({ left: 12, right: 14, top: 1, bottom: 1 })
      .wordBreak(WordBreak.BREAK_WORD)
      .copyOption(CopyOptions.LocalDevice)
    } else {
      Text() {
        ForEach(line.tokens, (tok: SyntaxToken, idx: number) => {
          Span(tok.text)
            .fontColor(CodeSyntaxHighlighter.colorForToken(tok.kind, this.theme()))
            .fontWeight(tok.kind === 'keyword' ? FontWeight.Medium : FontWeight.Normal)
            .fontStyle(tok.kind === 'comment' ? FontStyle.Italic : FontStyle.Normal)
        }, (_tok: SyntaxToken, idx: number) => `h_${line.num}_${idx}_${this.colorScheme}`)
      }
      .fontSize(CODE_FONT_SIZE)
      .fontFamily('monospace')
      .lineHeight(CODE_LINE_HEIGHT)
      .maxLines(1)
      .padding({ left: 12, right: 18 })
      .copyOption(CopyOptions.LocalDevice)
    }
  }

  @Builder
  private buildCodeLineRow(line: CodeLineItem) {
    Row({ space: 0 }) {
      Text(`${line.num}`)
        .width(this.gutterWidthVp())
        .fontSize(GUTTER_FONT_SIZE)
        .fontFamily('monospace')
        .fontWeight(this.isHighlightedLine(line.num) ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftText : this.theme().codeGutterText)
        .lineHeight(CODE_LINE_HEIGHT)
        .textAlign(TextAlign.End)
        .padding({ left: 4, right: 10, top: 1, bottom: 1 })
        .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftBg : this.theme().codeGutterBg)
        .border({ width: { right: 1 }, color: this.theme().divider })

      this.buildHighlightedCodeText(line, true)
    }
    .width('100%')
    .border({
      width: { left: 3 },
      color: this.isHighlightedLine(line.num) ? this.theme().accent : Color.Transparent
    })
    .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().codeMarkBg : Color.Transparent)
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  private buildTopBar() {
    if (this.isTablePreview) {
      SettingsTitleBar({ title: this.title })
    } else {
      this.buildFileTopBar()
    }
  }

  @Builder
  private buildFileTopBar() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(18)
          .fontColor([this.theme().textPrimary])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .onClick(() => {
        router.back();
      })

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(14.5)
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
      .padding({ left: 14, right: 12, top: 6, bottom: 6 })
      .borderRadius(20)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingCapsule(this.theme().isDark))

      if (this.phase === 'ready' && (this.previewKind === 'html' || this.previewKind === 'markdown')) {
        Button(this.showSource ? (this.previewKind === 'html' ? '预览' : '渲染') : '源码')
          .fontSize(12)
          .fontColor(this.theme().accentSoftText)
          .backgroundColor(Color.Transparent)
          .borderRadius(18)
          .height(36)
          .padding({ left: 10, right: 10 })
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .onClick(() => {
            this.togglePreviewSource();
          })
      }

      if (this.phase === 'ready' && this.isShowingCodeView()) {
        Button(this.wrapLines ? '横滚' : '换行')
          .fontSize(12)
          .fontColor(this.theme().textPrimary)
          .backgroundColor(Color.Transparent)
          .borderRadius(18)
          .height(36)
          .padding({ left: 10, right: 10 })
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .onClick(() => {
            this.wrapLines = !this.wrapLines;
          })
      }

      if (this.phase === 'ready') {
        Button('复制')
          .fontSize(12)
          .fontColor(this.theme().textPrimary)
          .backgroundColor(Color.Transparent)
          .borderRadius(18)
          .height(36)
          .padding({ left: 10, right: 10 })
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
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
    .height('100%')
    .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Stack() {
      // Unified HarmonyOS Immersive Light seamless atmospheric backdrop
      CalmLightBackdrop({ colorScheme: this.colorScheme, quiet: true })

      Navigation(this.navStack) {
        Column() {
          // Code metadata strip (language pill, line count, truncated warning, target line jump)
          if (this.phase === 'ready' && (this.isShowingCodeView() || this.truncated)) {
            Row({ space: 8 }) {
              if (this.isShowingCodeView()) {
                Text(CodeSyntaxHighlighter.languageLabelFor(this.extension))
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontFamily('monospace')
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(6)
                  .padding({ left: 8, right: 8, top: 2, bottom: 2 })

                Text(`${this.codeLines.length} 行`)
                  .fontSize(11)
                  .fontColor(this.theme().textMuted)
              }
              if (this.truncated) {
                Text('仅展示前段内容')
                  .fontSize(11)
                  .fontColor('#D29922')
              }
              Blank()
              if (this.startLine > 0 && this.isShowingCodeView() && this.codeLines.length > 0) {
                Text(`定位 ${this.lineRangeBadgeText()}`)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(8)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .onClick(() => {
                    this.scrollToTargetLine();
                  })
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
            .border({ width: { bottom: 1 }, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .alignItems(VerticalAlign.Center)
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
      } else if (this.isTablePreview && this.phase === 'error') {
        Column() {
          Text('表格已不可用')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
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
      } else if (this.isTablePreview) {
        Scroll() {
          MarkdownView({
            content: this.fileContent,
            worktreePath: this.worktreePath,
            sessionId: this.sessionId,
            fullScreenTable: true,
            onLinkClick: (url: string, label: string) => {
              this.openNestedLink(url, label);
            }
          })
        }
        .id('table-preview-body')
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8, bottom: this.navBarHeightVp + 16 })
        .align(Alignment.TopStart)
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
            src: this.webEntryUrl.length > 0 ? this.webEntryUrl : this.rawUrl,
            controller: this.webController
          })
            .javaScriptAccess(true)
            .domStorageAccess(!this.isolatedReview)
            .fileAccess(false)
            .zoomAccess(true)
            .overviewModeAccess(true)
            .mixedMode(this.isolatedReview ? MixedMode.None : MixedMode.All)
            .backgroundColor(this.theme().pageBg)
            .width('100%')
            .layoutWeight(1)
            .onInterceptRequest((event) => {
              if (event) {
                const reqUrl = event.request.getRequestUrl();
                if (this.previewKind === 'html') {
                  const localResp = this.handleWebInterceptRequest(event.request);
                  if (localResp) {
                    return localResp;
                  }
                }
                if (ArkWebProxyManager.getInstance().shouldBlockPublicWebRequest(reqUrl)) {
                  const blocked = new WebResourceResponse();
                  blocked.setResponseCode(403);
                  blocked.setReasonMessage('Blocked by strict proxy policy');
                  blocked.setResponseMimeType('text/plain');
                  blocked.setResponseEncoding('utf-8');
                  blocked.setResponseData('Blocked by strict proxy policy');
                  blocked.setResponseIsReady(true);
                  return blocked;
                }
              }
              return null;
            })
            .onLoadIntercept((event) => this.isolatedReview &&
              Boolean(event && event.data.getRequestUrl().split('#')[0] !== this.webEntryUrl))
            .onProgressChange((event) => {
              if (event) {
                this.webLoadingProgress = event.newProgress;
              }
            })
            .onErrorReceive((event) => {
              if (event) {
                hilog.warn(
                  0xFF00,
                  'OrcaPreview',
                  'Web error: %{public}s (code=%{public}d)',
                  event.error.getErrorInfo(),
                  event.error.getErrorCode()
                );
              }
            })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ bottom: this.navBarHeightVp })
      } else if (this.previewKind === 'markdown' && !this.showSource) {
        // Native rendered Markdown viewer inside translucent glass card
        Scroll() {
          Column() {
            MarkdownView({
              content: this.fileContent,
              baseFontSize: 15,
              worktreePath: this.worktreePath,
              imageCacheRevision: this.imageCacheRevision,
              onLinkClick: (url: string, label: string) => {
                this.openNestedLink(url, label);
              },
              onImageClick: (_rawUrl: string, resolvedUri: string, alt: string) => {
                if (resolvedUri.length > 0) {
                  this.lightboxImageTitle = alt;
                  this.lightboxImageUri = resolvedUri;
                }
              }
            })
          }
          .width('100%')
          .padding(16)
          .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
          .borderRadius(24)
          .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
          .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12, top: 8, bottom: Math.max(24, this.navBarHeightVp + 16) })
        .align(Alignment.TopStart)
      } else if (this.codeLines.length === 0) {
        Column({ space: 8 }) {
          Text('文件为空')
            .fontSize(14)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().codeBlockBg)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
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
        // Line-numbered Code / Text viewer (default horizontal scroll mode with pinned left gutter)
        Scroll(this.codeVerticalScroller) {
          Row({ space: 0 }) {
            Column({ space: 0 }) {
              ForEach(this.codeLines, (line: CodeLineItem) => {
                Row() {
                  Text(`${line.num}`)
                    .width(this.gutterWidthVp())
                    .height(CODE_ROW_HEIGHT)
                    .fontSize(GUTTER_FONT_SIZE)
                    .fontFamily('monospace')
                    .fontWeight(this.isHighlightedLine(line.num) ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftText : this.theme().codeGutterText)
                    .lineHeight(CODE_LINE_HEIGHT)
                    .textAlign(TextAlign.End)
                    .padding({ left: 4, right: 10 })
                    .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().accentSoftBg : this.theme().codeGutterBg)
                    .border({
                      width: { left: 3, right: 1 },
                      color: {
                        left: this.isHighlightedLine(line.num) ? this.theme().accent : Color.Transparent,
                        right: this.theme().divider
                      }
                    })
                }
                .height(CODE_ROW_HEIGHT)
                .alignItems(VerticalAlign.Center)
              }, (line: CodeLineItem) => `g_${line.num}_${this.isHighlightedLine(line.num) ? '1' : '0'}_${this.colorScheme}`)
            }
            .alignItems(HorizontalAlign.Start)

            Scroll() {
              Column({ space: 0 }) {
                ForEach(this.codeLines, (line: CodeLineItem) => {
                  Row() {
                    this.buildHighlightedCodeText(line, false)
                  }
                  .height(CODE_ROW_HEIGHT)
                  .constraintSize({ minWidth: '100%' })
                  .backgroundColor(this.isHighlightedLine(line.num) ? this.theme().codeMarkBg : Color.Transparent)
                  .alignItems(VerticalAlign.Center)
                }, (line: CodeLineItem) => `h_${line.num}_${line.text.length}_${this.isHighlightedLine(line.num) ? '1' : '0'}_${this.colorScheme}`)
              }
              .constraintSize({ minWidth: '100%' })
              .alignItems(HorizontalAlign.Start)
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Auto)
            .layoutWeight(1)
            .align(Alignment.TopStart)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ top: 8, bottom: Math.max(20, this.navBarHeightVp + 12) })
        }
        .scrollable(ScrollDirection.Vertical)
        .scrollBar(BarState.Auto)
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().codeBlockBg)
        .align(Alignment.TopStart)
      }
        }
        .width('100%')
        .height('100%')
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title(
        { builder: this.buildTopBar(), height: this.statusBarHeightVp + 66 },
        {
          barStyle: BarStyle.STANDARD,
          backgroundColor: Color.Transparent,
          paddingStart: LengthMetrics.vp(0),
          paddingEnd: LengthMetrics.vp(0),
          systemMaterial: ImmersiveMaterialHelper.floatingButton(this.theme().isDark)
        }
      )
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)

      if (this.lightboxImageUri.length > 0) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Image(this.lightboxImageUri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .backgroundColor('#F2060A12')
            .onClick(() => {
              this.lightboxImageUri = '';
            })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(16)
              .fontColor(['#FFFFFF'])
          }
          .width(36)
          .height(36)
          .backgroundColor('#661A2233')
          .border({ width: 1, color: '#40FFFFFF' })
          .margin({ top: this.statusBarHeightVp + 10, right: 16 })
          .onClick(() => {
            this.lightboxImageUri = '';
          })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
