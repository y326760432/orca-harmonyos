import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { utf8Encode } from '../transport/crypto/CryptoPrimitives';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';
import { ArkWebProxyManager } from '../transport/proxy/ArkWebProxyManager';

const INLINE_VISUAL_ORIGIN = 'https://orca-inline-visual.local';

/**
 * Self-contained ArkWeb card for rendering inline animated `.svg` graphics and
 * interactive `::orca-visual` HTML canvases directly inside chat messages.
 */
@Component
export struct InlineWebVisualCard {
  @StorageProp('colorScheme') @Watch('onVisualSourceChanged') colorScheme: string = 'dark';
  @Prop mode: 'svg' | 'visual' = 'svg';
  @Prop title: string = '';
  @Prop @Watch('onVisualSourceChanged') htmlDocument: string = '';
  @Prop contentAspectRatio: number = 1.78;
  @Prop interactive: boolean = false;
  onOpenFullscreen: () => void = () => {};

  private webController: webview.WebviewController = new webview.WebviewController();
  private instanceSeq: number = Math.floor(Math.random() * 1000000);
  private webReady: boolean = false;
  private reloadCounter: number = 0;

  @State private containerWidthVp: number = 300;
  @State private measuredVisualHeightVp: number = 250;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private currentEntryUrl(): string {
    return `${INLINE_VISUAL_ORIGIN}/inline_${this.instanceSeq}_${this.reloadCounter}.html`;
  }

  private computedHeightVp(): number {
    if (this.mode === 'svg') {
      const ratio = this.contentAspectRatio > 0.2 ? this.contentAspectRatio : 1.78;
      const width = this.containerWidthVp > 100 ? this.containerWidthVp : 300;
      const raw = Math.round(width / ratio) + 16;
      return Math.max(120, Math.min(280, raw));
    }
    return Math.max(180, Math.min(440, this.measuredVisualHeightVp));
  }

  onVisualSourceChanged(): void {
    if (!this.webReady || this.htmlDocument.length === 0) {
      return;
    }
    this.reloadCounter += 1;
    try {
      this.webController.loadUrl(this.currentEntryUrl());
    } catch {
      // ignore if controller not attached yet
    }
  }

  private buildHtmlResponse(): WebResourceResponse {
    const resp = new WebResourceResponse();
    resp.setResponseCode(200);
    resp.setReasonMessage('OK');
    resp.setResponseMimeType('text/html');
    resp.setResponseEncoding('utf-8');
    resp.setResponseHeader([
      { headerKey: 'Cache-Control', headerValue: 'no-store' }
    ]);
    const bytes = utf8Encode(this.htmlDocument);
    const buf = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    resp.setResponseData(buf);
    resp.setResponseIsReady(true);
    return resp;
  }

  private handleInterceptRequest(request: WebResourceRequest): WebResourceResponse | null {
    const url = request.getRequestUrl();
    if (url.startsWith(`${INLINE_VISUAL_ORIGIN}/`)) {
      return this.buildHtmlResponse();
    }
    if (ArkWebProxyManager.getInstance().shouldBlockPublicWebRequest(url)) {
      const blocked = new WebResourceResponse();
      blocked.setResponseCode(403);
      blocked.setReasonMessage('Blocked by strict proxy policy');
      blocked.setResponseMimeType('text/plain');
      blocked.setResponseEncoding('utf-8');
      blocked.setResponseData('Blocked by strict proxy policy');
      blocked.setResponseIsReady(true);
      return blocked;
    }
    return null;
  }

  private measureVisualHeight(): void {
    if (this.mode !== 'visual') {
      return;
    }
    const script =
      '(function(){' +
      'var b=document.body,d=document.documentElement;' +
      'var h=Math.max(b?b.scrollHeight:0,d?d.scrollHeight:0,b?Math.ceil(b.getBoundingClientRect().height):0);' +
      'return String(h||0);' +
      '})();';
    try {
      this.webController.runJavaScript(script)
        .then((raw: string) => {
          const cleaned = (raw || '').replace(/["'\s]/g, '');
          const parsed = parseInt(cleaned, 10);
          if (Number.isFinite(parsed) && parsed >= 120) {
            const clamped = Math.max(180, Math.min(440, parsed + 6));
            if (Math.abs(clamped - this.measuredVisualHeightVp) >= 6) {
              this.measuredVisualHeightVp = clamped;
            }
          }
        })
        .catch(() => {
          // ignore
        });
    } catch {
      // ignore
    }
  }

  build() {
    Column({ space: 0 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Web({
          src: this.currentEntryUrl(),
          controller: this.webController
        })
          .javaScriptAccess(this.interactive)
          .domStorageAccess(this.interactive)
          .zoomAccess(false)
          .overviewModeAccess(true)
          .mixedMode(MixedMode.All)
          .nestedScroll({
            scrollForward: NestedScrollMode.PARENT_FIRST,
            scrollBackward: NestedScrollMode.PARENT_FIRST
          })
          .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
          .backgroundColor(this.theme().isDark ? '#141A24' : '#FFFFFF')
          .width('100%')
          .height(this.computedHeightVp())
          .onInterceptRequest((event) => {
            if (event) {
              return this.handleInterceptRequest(event.request);
            }
            return null;
          })
          .onPageEnd(() => {
            this.webReady = true;
            if (this.mode === 'visual') {
              this.measureVisualHeight();
              setTimeout(() => {
                this.measureVisualHeight();
              }, 350);
            }
          })
          .onErrorReceive((event) => {
            if (event) {
              hilog.warn(
                0xFF00,
                'OrcaVisual',
                'Inline Web error (%{public}s): %{public}s',
                this.mode,
                event.error.getErrorInfo()
              );
            }
          })

        if (this.mode === 'visual') {
          Button('全屏')
            .height(24)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor('#990F172A')
            .border({ width: 1, color: '#42FFFFFF' })
            .borderRadius(12)
            .padding({ left: 10, right: 10 })
            .margin({ top: 8, right: 8 })
            .onClick(() => {
              this.onOpenFullscreen();
            })
        }
      }
      .width('100%')
      .onClick(() => {
        if (!this.interactive) {
          this.onOpenFullscreen();
        }
      })

      if (this.mode === 'svg') {
        Row({ space: 8 }) {
          Text(this.title.length > 0 ? this.title : 'SVG 图像')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('SVG · 点击全屏')
            .fontSize(10.5)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .backgroundColor(this.theme().codeHeaderBg)
        .border({ width: { top: 1 }, color: this.theme().divider })
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.onOpenFullscreen();
        })
      }
    }
    .width('100%')
    .borderRadius(12)
    .backgroundColor(this.theme().subCardBg)
    .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
    .clip(true)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w = Number(newArea.width);
      if (Number.isFinite(w) && w > 80 && Math.abs(w - this.containerWidthVp) >= 4) {
        this.containerWidthVp = w;
      }
    })
  }
}
