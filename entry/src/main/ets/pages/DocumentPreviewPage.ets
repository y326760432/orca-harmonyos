import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { fileIo as fs } from '@kit.CoreFileKit';
import { PdfView, pdfService, pdfViewManager } from '@kit.PDFKit';
import { DocumentFileActions } from '../components/DocumentFileActions';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { FilePreviewRouteParams } from '../services/OrcaModels';
import { CachedDocument, DocumentTransferService } from '../services/DocumentTransferService';
import { FilePreviewService } from '../services/FilePreviewService';
import { formatFileSize } from '../services/FileTransferService';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

const DOCUMENT_ORIGIN = 'https://koradeck-document.invalid';
const DOCUMENT_POLICY = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
  "img-src data: blob:; font-src data: blob:; connect-src 'self'; base-uri 'none'; form-action 'none'";

@Entry
@Component
struct DocumentPreviewPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;

  @State title: string = '文件预览';
  @State extension: string = '';
  @State phase: 'loading' | 'ready' | 'unavailable' | 'missing' | 'error' = 'loading';
  @State errorMessage: string = '';
  @State document: CachedDocument | null = null;
  @State showActions: boolean = false;
  @State saving: boolean = false;
  @State openingSystemPreview: boolean = false;
  @State officeUrl: string = '';
  @State pdfController: pdfViewManager.PdfController | null = null;
  private params: FilePreviewRouteParams | undefined;
  private webController: webview.WebviewController = new webview.WebviewController();
  private disposed: boolean = false;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.params = this.getUIContext().getRouter().getParams() as FilePreviewRouteParams | undefined;
    this.disposed = false;
    this.loadDocument();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    if (this.pdfController) {
      this.pdfController.releaseDocument();
      this.pdfController = null;
    }
  }

  private async loadDocument(): Promise<void> {
    const params = this.params;
    if (!params || !params.hostId) {
      this.phase = 'error';
      this.errorMessage = '缺少文件或主机信息';
      return;
    }
    const link = FilePreviewService.parseLink(params.url, params.label, params.worktreePath);
    this.title = link.displayTitle;
    this.extension = link.extension;
    if (!DocumentTransferService.isDocumentLink(link)) {
      this.phase = 'error';
      this.errorMessage = '暂不支持该文档类型';
      return;
    }
    this.phase = 'loading';
    try {
      const host = await HostSessionManager.getInstance().ensureConnected(params.hostId);
      if (this.disposed) {
        return;
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const file = await DocumentTransferService.download(context, host.rpc, link,
        params.worktreeSelector, params.worktreePath);
      if (this.disposed) {
        return;
      }
      this.document = file;
      if (link.extension === 'pdf') {
        await this.loadPdf(file.path);
      } else {
        this.officeUrl = `${DOCUMENT_ORIGIN}/index.html?format=${link.extension}&theme=${this.theme().isDark ? 'dark' : 'light'}`;
        this.phase = 'ready';
      }
    } catch (error) {
      if (!this.disposed) {
        const message = (error as Error).message || '读取原文件失败';
        if (/ENOENT|no such file|file not found|未找到可读取的文件/i.test(message)) {
          this.phase = 'missing';
          this.errorMessage = '文件可能已在桌面主机上移动或删除。';
        } else {
          this.phase = 'error';
          this.errorMessage = message;
        }
      }
    }
  }

  private async loadPdf(path: string): Promise<void> {
    this.phase = 'unavailable';
    this.errorMessage = '此设备暂时无法在应用内预览 PDF';
    if (!canIUse('SystemCapability.OfficeService.PDFService.Core')) {
      return;
    }
    const controller = new pdfViewManager.PdfController();
    this.phase = 'loading';
    try {
      const result = await controller.loadDocument(path);
      if (this.disposed) {
        if (result === pdfService.ParseResult.PARSE_SUCCESS) {
          controller.releaseDocument();
        }
        return;
      }
      if (result === pdfService.ParseResult.PARSE_SUCCESS) {
        this.pdfController = controller;
        this.phase = 'ready';
      } else {
        this.phase = 'unavailable';
        this.errorMessage = result === pdfService.ParseResult.PARSE_ERROR_PASSWORD
          ? '此 PDF 需要密码，可保存原文件后使用支持密码的应用打开。'
          : '此 PDF 暂时无法显示，可保存原文件。';
      }
    } catch {
      if (!this.disposed) {
        this.phase = 'unavailable';
        this.errorMessage = '此 PDF 暂时无法显示，可保存原文件。';
      }
    }
  }

  private response(data: string | number | Resource, mime: string, status: number = 200): WebResourceResponse {
    const response = new WebResourceResponse();
    response.setResponseCode(status);
    response.setReasonMessage(status === 200 ? 'OK' : 'Not Found');
    response.setResponseMimeType(mime);
    if (mime.startsWith('text/') || mime === 'application/javascript') {
      response.setResponseEncoding('utf-8');
    }
    response.setResponseHeader([
      { headerKey: 'Content-Security-Policy', headerValue: DOCUMENT_POLICY },
      { headerKey: 'Cache-Control', headerValue: 'no-store' },
      { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' }
    ]);
    response.setResponseData(data);
    response.setResponseIsReady(true);
    return response;
  }

  private loadOfficeResource(request: WebResourceRequest): WebResourceResponse {
    const url = request.getRequestUrl();
    if (url === this.officeUrl) {
      return this.response($rawfile('document-preview/index.html'), 'text/html');
    }
    if (!url.startsWith(`${DOCUMENT_ORIGIN}/`)) {
      return this.response('Not Found', 'text/plain', 404);
    }
    switch (url.slice(DOCUMENT_ORIGIN.length)) {
      case '/preview.css':
        return this.response($rawfile('document-preview/preview.css'), 'text/css');
      case '/preview.js':
        return this.response($rawfile('document-preview/preview.js'), 'application/javascript');
      case '/workbook.js':
        return this.response($rawfile('document-preview/workbook.js'), 'application/javascript');
      case '/workbook-charts.js':
        return this.response($rawfile('document-preview/workbook-charts.js'), 'application/javascript');
      case '/legacy-word.js':
        return this.response($rawfile('document-preview/legacy-word.js'), 'application/javascript');
      case '/vendor/xlsx.full.min.js':
        return this.response($rawfile('document-preview/vendor/xlsx.full.min.js'), 'application/javascript');
      case '/vendor/jszip.min.js':
        return this.response($rawfile('document-preview/vendor/jszip.min.js'), 'application/javascript');
      case '/vendor/docx-preview.min.js':
        return this.response($rawfile('document-preview/vendor/docx-preview.min.js'), 'application/javascript');
      case '/vendor/chart.umd.js':
        return this.response($rawfile('document-preview/vendor/chart.umd.js'), 'application/javascript');
      case '/original':
        if (this.document) {
          try {
            // The Web component closes a descriptor used as response data.
            const file = fs.openSync(this.document.path, fs.OpenMode.READ_ONLY);
            return this.response(file.fd, this.document.mimeType);
          } catch {
            return this.response('Not Found', 'text/plain', 404);
          }
        }
        break;
    }
    return this.response('Not Found', 'text/plain', 404);
  }

  private details(): string {
    if (!this.extension) {
      return '';
    }
    const format = DocumentTransferService.formatName(this.extension);
    return this.document ? `${format} · ${formatFileSize(this.document.byteLength)}` : format;
  }

  private showToast(message: string): void {
    if (!this.disposed) {
      this.getUIContext().getPromptAction().showToast({ message });
    }
  }

  private async saveDocument(): Promise<void> {
    const file = this.document;
    if (!file || this.saving) {
      return;
    }
    this.showActions = false;
    this.saving = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (await DocumentTransferService.save(context, file)) {
        this.showToast('已保存到手机');
      }
    } catch {
      this.showToast('保存失败，请重试或选择其他位置');
    } finally {
      this.saving = false;
    }
  }

  private async openSystemPreview(): Promise<void> {
    const file = this.document;
    if (!file || this.openingSystemPreview) {
      return;
    }
    this.showActions = false;
    this.openingSystemPreview = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (await DocumentTransferService.preview(context, file)) {
        return;
      }
    } catch {
      // Saving the downloaded original remains available.
    } finally {
      this.openingSystemPreview = false;
    }
    this.showToast('系统暂时无法预览，可保存原文件');
  }

  @Builder
  private buildToolbar() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(18)
          .fontColor([this.theme().textPrimary])
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .accessibilityText('返回')
      .onClick(() => this.getUIContext().getRouter().back())

      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.extension.length > 0) {
          Text(this.details())
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.document) {
        Button('…', { type: ButtonType.Circle })
          .width(44)
          .height(44)
          .padding(0)
          .fontSize(22)
          .fontColor(this.theme().textPrimary)
          .backgroundColor(Color.Transparent)
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .enabled(!this.saving)
          .accessibilityText('更多文件操作')
          .onClick(() => this.showActions = true)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 6, bottom: 10 })
  }

  @Builder
  private buildActions() {
    DocumentFileActions({
      fileName: this.title,
      format: this.extension ? DocumentTransferService.formatName(this.extension) : '',
      detail: this.details(),
      allowSystemPreview: true,
      onSave: () => { this.saveDocument(); },
      onSystemPreview: () => { this.openSystemPreview(); },
      onClose: () => { this.showActions = false; }
    })
  }

  @Builder
  private buildStatus() {
    Column({ space: 12 }) {
      if (this.phase === 'loading') {
        LoadingProgress()
          .width(32)
          .height(32)
          .color(this.theme().accent)
        Text('正在读取原文件…')
          .fontSize(14)
          .fontColor(this.theme().textMuted)
      } else {
        Text(this.phase === 'missing' ? '找不到文件' : '无法预览文档')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
        Text(this.errorMessage)
          .fontSize(13)
          .textAlign(TextAlign.Center)
          .fontColor(this.theme().textMuted)
        if (this.document) {
          Button('保存为本地文件')
            .enabled(!this.saving)
            .onClick(() => this.saveDocument())
        } else {
          Button('重试')
            .onClick(() => this.loadDocument())
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding(20)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme, quiet: true })
      Column() {
        this.buildToolbar()

        if (this.phase === 'ready' && this.pdfController) {
          PdfView({
            controller: this.pdfController,
            pageLayout: pdfService.PageLayout.LAYOUT_SINGLE,
            isContinuous: true,
            showScroll: true,
            pageFit: pdfService.PageFit.FIT_WIDTH
          })
            .width('100%')
            .layoutWeight(1)
        } else if (this.phase === 'ready') {
          Web({ src: this.officeUrl, controller: this.webController })
            .width('100%')
            .layoutWeight(1)
            .backgroundColor(this.theme().pageBg)
            .javaScriptAccess(true)
            .fileAccess(false)
            .domStorageAccess(false)
            .mixedMode(MixedMode.None)
            .zoomAccess(true)
            .onLoadIntercept((event) => Boolean(event && event.data.isMainFrame() &&
              event.data.getRequestUrl() !== this.officeUrl))
            .onInterceptRequest((event) => event ? this.loadOfficeResource(event.request) :
              this.response('Not Found', 'text/plain', 404))
        } else {
          this.buildStatus()
        }
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: this.navBarHeightVp })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showActions, this.buildActions(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
