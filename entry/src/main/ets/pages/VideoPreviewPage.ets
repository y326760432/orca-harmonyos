import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VideoFileActions } from '../components/VideoFileActions';
import { FilePreviewRouteParams } from '../services/OrcaModels';
import { FilePreviewService, ParsedFileLink } from '../services/FilePreviewService';
import { formatFileSize } from '../services/FileTransferService';
import {
  CachedVideo,
  VideoCancelledError,
  VideoDownloadProgress,
  VideoDownloadToken,
  VideoEmptyError,
  VideoTransferService
} from '../services/VideoTransferService';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { applyWindowThemeForContext, getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

const PLAYBACK_RATES: number[] = [0.75, 1, 1.25, 1.5, 2];

function formatDuration(seconds: number): string {
  const s = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0));
  const hours = Math.floor(s / 3600);
  const mins = Math.floor((s % 3600) / 60);
  const secs = s % 60;
  const mm = String(mins).padStart(2, '0');
  const ss = String(secs).padStart(2, '0');
  return hours > 0 ? `${hours}:${mm}:${ss}` : `${mm}:${ss}`;
}

@Entry
@Component
struct VideoPreviewPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;

  @State title: string = '视频预览';
  @State extension: string = 'mp4';
  @State hostPath: string = '';
  @State phase: 'loading' | 'ready' | 'empty' | 'missing' | 'error' | 'unsupported' = 'loading';
  @State errorMessage: string = '';
  @State loadedBytes: number = 0;
  @State totalBytes: number = 0;
  @State loadPercent: number = 0;

  @State video: CachedVideo | null = null;
  @State playing: boolean = false;
  @State muted: boolean = false;
  @State rateIndex: number = 1;
  @State durationSec: number = 0;
  @State currentTimeSec: number = 0;
  @State scrubbing: boolean = false;
  @State scrubValue: number = 0;
  @State landscape: boolean = false;
  @State chromeVisible: boolean = true;

  @State showActions: boolean = false;
  @State savingGallery: boolean = false;
  @State savingLocal: boolean = false;
  @State openingSystemPreview: boolean = false;

  private params: FilePreviewRouteParams | undefined;
  private parsedLink: ParsedFileLink | null = null;
  private videoController: VideoController = new VideoController();
  private downloadToken: VideoDownloadToken = { cancelled: false };
  private autoHideTimer: number = -1;
  private disposed: boolean = false;

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private currentRate(): number {
    return PLAYBACK_RATES[this.rateIndex] ?? 1;
  }

  private currentRateLabel(): string {
    const r = this.currentRate();
    return `${r}x`;
  }

  private applyTheaterBars(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(context)
        .then((win: window.Window) => {
          win.setWindowSystemBarProperties({
            statusBarColor: '#00000000',
            navigationBarColor: '#00000000',
            statusBarContentColor: '#F1F5F9',
            navigationBarContentColor: '#F1F5F9'
          }).catch(() => {});
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private restoreWindowBarsAndOrientation(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      applyWindowThemeForContext(context, this.colorScheme);
      window.getLastWindow(context)
        .then((win: window.Window) => {
          win.setPreferredOrientation(window.Orientation.UNSPECIFIED).catch(() => {});
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private setOrientation(toLandscape: boolean): void {
    this.landscape = toLandscape;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(context)
        .then((win: window.Window) => {
          win.setPreferredOrientation(
            toLandscape ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT
          ).catch(() => {});
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private clearAutoHideTimer(): void {
    if (this.autoHideTimer >= 0) {
      clearTimeout(this.autoHideTimer);
      this.autoHideTimer = -1;
    }
  }

  private scheduleAutoHideChrome(): void {
    this.clearAutoHideTimer();
    if (!this.playing || this.scrubbing || this.showActions || this.phase !== 'ready') {
      return;
    }
    this.autoHideTimer = setTimeout(() => {
      if (!this.disposed && this.playing && !this.scrubbing && !this.showActions && this.phase === 'ready') {
        this.chromeVisible = false;
      }
    }, 3500);
  }

  aboutToAppear(): void {
    this.disposed = false;
    this.params = this.getUIContext().getRouter().getParams() as FilePreviewRouteParams | undefined;
    this.applyTheaterBars();
    this.loadVideo();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.downloadToken.cancelled = true;
    this.clearAutoHideTimer();
    try {
      this.videoController.pause();
    } catch {
      // ignore
    }
    this.restoreWindowBarsAndOrientation();
  }

  onBackPress(): boolean {
    if (this.showActions) {
      this.showActions = false;
      return true;
    }
    if (this.landscape) {
      this.setOrientation(false);
      return true;
    }
    return false;
  }

  private showToast(message: string): void {
    if (!this.disposed) {
      try {
        this.getUIContext().getPromptAction().showToast({ message, duration: 2000 });
      } catch {
        // ignore
      }
    }
  }

  private copyPath(): void {
    const text = this.video?.resolvedPath || this.hostPath || this.params?.url || '';
    if (text.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data)
        .then(() => {
          this.showToast('路径已复制');
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private metaDetails(): string {
    const parts: string[] = [];
    if (this.extension.length > 0) {
      parts.push(VideoTransferService.formatName(this.extension));
    }
    if (this.video && this.video.byteLength > 0) {
      parts.push(formatFileSize(this.video.byteLength));
    } else if (this.totalBytes > 0) {
      parts.push(formatFileSize(this.totalBytes));
    } else if (this.phase === 'empty') {
      parts.push('0 B');
    }
    if (this.durationSec > 0) {
      parts.push(formatDuration(this.durationSec));
    }
    return parts.join(' · ');
  }

  private async loadVideo(): Promise<void> {
    const params = this.params;
    if (!params || !params.hostId || !params.url) {
      this.phase = 'error';
      this.errorMessage = '缺少视频或主机连接信息';
      return;
    }
    const link = FilePreviewService.parseLink(params.url, params.label || '', params.worktreePath || '');
    this.parsedLink = link;
    this.title = link.displayTitle || '视频预览';
    this.extension = link.extension || 'mp4';
    this.hostPath = link.hostPath;

    if (!VideoTransferService.isVideoLink(link)) {
      this.phase = 'error';
      this.errorMessage = '暂不支持该视频格式';
      return;
    }

    this.downloadToken.cancelled = true;
    const token: VideoDownloadToken = { cancelled: false };
    this.downloadToken = token;

    this.phase = 'loading';
    this.errorMessage = '';
    this.loadedBytes = 0;
    this.totalBytes = 0;
    this.loadPercent = 0;
    this.durationSec = 0;
    this.currentTimeSec = 0;
    this.playing = false;
    this.chromeVisible = true;

    try {
      const host = await HostSessionManager.getInstance().ensureConnected(params.hostId);
      if (this.disposed || token.cancelled) {
        return;
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const cached = await VideoTransferService.download(
        context,
        host.rpc,
        link,
        params.worktreeSelector || '',
        params.worktreePath || '',
        token,
        (progress: VideoDownloadProgress) => {
          if (this.disposed || token.cancelled) {
            return;
          }
          this.loadedBytes = progress.loadedBytes;
          this.totalBytes = progress.totalBytes;
          this.loadPercent = progress.percent;
        }
      );
      if (this.disposed || token.cancelled) {
        return;
      }
      this.video = cached;
      this.totalBytes = cached.byteLength;
      this.loadedBytes = cached.byteLength;
      this.loadPercent = 100;
      this.phase = 'ready';
    } catch (err) {
      if (this.disposed || token.cancelled || err instanceof VideoCancelledError) {
        return;
      }
      if (err instanceof VideoEmptyError) {
        this.phase = 'empty';
        this.errorMessage = '该视频文件大小为 0 B，暂无可播放内容。';
        return;
      }
      const message = (err as Error).message || '与桌面主机连接中断，读取已停止。';
      hilog.warn(0xFF00, 'OrcaVideo', 'loadVideo failed: %{public}s', message);
      if (/ENOENT|no such file|file not found|未找到可读取的文件/i.test(message)) {
        this.phase = 'missing';
        this.errorMessage = '文件可能已在桌面主机上移动或删除。';
      } else {
        this.phase = 'error';
        this.errorMessage = message;
      }
    }
  }

  private togglePlayPause(): void {
    if (this.phase !== 'ready') {
      return;
    }
    try {
      if (this.playing) {
        this.videoController.pause();
        this.playing = false;
        this.chromeVisible = true;
        this.clearAutoHideTimer();
      } else {
        if (this.durationSec > 0 && this.currentTimeSec >= this.durationSec) {
          this.videoController.setCurrentTime(0, SeekMode.Accurate);
          this.currentTimeSec = 0;
        }
        this.videoController.start();
        this.playing = true;
        this.scheduleAutoHideChrome();
      }
    } catch {
      // ignore
    }
  }

  private toggleMute(): void {
    this.muted = !this.muted;
    this.showToast(this.muted ? '已静音' : '已开启声音');
    this.scheduleAutoHideChrome();
  }

  private cyclePlaybackRate(): void {
    this.rateIndex = (this.rateIndex + 1) % PLAYBACK_RATES.length;
    this.showToast(`倍速 ${this.currentRateLabel()}`);
    this.scheduleAutoHideChrome();
  }

  private toggleChrome(): void {
    if (this.phase !== 'ready') {
      return;
    }
    this.chromeVisible = !this.chromeVisible;
    if (this.chromeVisible) {
      this.scheduleAutoHideChrome();
    } else {
      this.clearAutoHideTimer();
    }
  }

  private async saveToGallery(): Promise<void> {
    const file = this.video;
    if (!file || this.savingGallery) {
      return;
    }
    this.savingGallery = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await VideoTransferService.saveToGallery(context, file);
      this.showActions = false;
      this.showToast('已保存到相册');
    } catch (e) {
      const msg = (e as Error)?.message || '请重试';
      this.showToast(`保存失败：${msg}`);
    } finally {
      this.savingGallery = false;
    }
  }

  private async saveToLocalFile(): Promise<void> {
    const file = this.video;
    if (!file || this.savingLocal) {
      return;
    }
    this.showActions = false;
    this.savingLocal = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (await VideoTransferService.saveToLocalFile(context, file)) {
        this.showToast('已保存到手机');
      }
    } catch {
      this.showToast('保存失败，请重试或选择其他位置');
    } finally {
      this.savingLocal = false;
    }
  }

  private async openSystemPreview(): Promise<void> {
    const file = this.video;
    if (!file || this.openingSystemPreview) {
      return;
    }
    this.showActions = false;
    this.openingSystemPreview = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (await VideoTransferService.openSystemPreview(context, file)) {
        return;
      }
    } catch {
      // Fallback to toast below
    } finally {
      this.openingSystemPreview = false;
    }
    this.showToast('系统暂时无法预览，可保存到相册或本地文件');
  }

  @Builder
  private buildTopBar() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(18)
          .fontColor(['#F8FAFC'])
      }
      .width(40)
      .height(40)
      .backgroundColor('#24FFFFFF')
      .border({ width: 1, color: '#33FFFFFF' })
      .accessibilityText('返回')
      .onClick(() => {
        if (this.landscape) {
          this.setOrientation(false);
        } else {
          this.getUIContext().getRouter().back();
        }
      })

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F8FAFC')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.metaDetails().length > 0) {
          Text(this.metaDetails())
            .fontSize(11)
            .fontColor('#B8E2E8F0')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ left: 13, right: 13, top: 6, bottom: 6 })
      .borderRadius(18)
      .backgroundColor('#1EFFFFFF')
      .border({ width: 1, color: '#28FFFFFF' })

      if (this.video !== null && (this.phase === 'ready' || this.phase === 'unsupported')) {
        Button('…', { type: ButtonType.Circle })
          .width(40)
          .height(40)
          .padding(0)
          .fontSize(20)
          .fontColor('#F8FAFC')
          .backgroundColor('#24FFFFFF')
          .border({ width: 1, color: '#33FFFFFF' })
          .accessibilityText('更多视频操作')
          .onClick(() => {
            this.clearAutoHideTimer();
            this.showActions = true;
          })
      }
    }
    .width('100%')
    .padding({
      left: 14,
      right: 14,
      top: (this.landscape ? 12 : this.statusBarHeightVp + 8),
      bottom: 14
    })
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [['#DC060A12', 0.0], ['#60060A12', 0.68], ['#00060A12', 1.0]]
    })
    .opacity(this.phase !== 'ready' || this.chromeVisible ? 1 : 0)
    .hitTestBehavior(this.phase !== 'ready' || this.chromeVisible ? HitTestMode.Default : HitTestMode.None)
    .animation({ duration: 200, curve: Curve.EaseOut })
  }

  @Builder
  private buildBottomControls() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Slider({
          value: this.scrubbing ? this.scrubValue : this.currentTimeSec,
          min: 0,
          max: Math.max(1, this.durationSec),
          step: 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .blockColor('#FFFFFF')
          .trackColor('#3DFFFFFF')
          .selectedColor('#60A5FA')
          .trackThickness(4)
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.scrubbing = true;
              this.scrubValue = value;
              this.clearAutoHideTimer();
            } else {
              this.scrubbing = false;
              this.currentTimeSec = value;
              try {
                this.videoController.setCurrentTime(Math.floor(value), SeekMode.Accurate);
              } catch {
                // ignore
              }
              this.scheduleAutoHideChrome();
            }
          })

        Text(`${formatDuration(this.scrubbing ? this.scrubValue : this.currentTimeSec)} / ${formatDuration(this.durationSec)}`)
          .fontSize(11)
          .fontFamily('monospace')
          .fontColor('#E0E2E8F0')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(15)
            .fontColor(['#FFFFFF'])
        }
        .width(34)
        .height(34)
        .backgroundColor('#20FFFFFF')
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => this.togglePlayPause())

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.muted ? $r('sys.symbol.speaker_slash_fill') : $r('sys.symbol.speaker_wave_2_fill'))
            .fontSize(15)
            .fontColor(['#FFFFFF'])
        }
        .width(34)
        .height(34)
        .backgroundColor('#20FFFFFF')
        .accessibilityText(this.muted ? '取消静音' : '静音')
        .onClick(() => this.toggleMute())

        Button(this.currentRateLabel(), { type: ButtonType.Capsule })
          .height(30)
          .padding({ left: 11, right: 11 })
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F1F5F9')
          .backgroundColor('#1CFFFFFF')
          .border({ width: 1, color: '#2BFFFFFF' })
          .onClick(() => this.cyclePlaybackRate())

        Blank()

        Button(this.landscape ? '竖屏' : '横屏', { type: ButtonType.Capsule })
          .height(30)
          .padding({ left: 12, right: 12 })
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F1F5F9')
          .backgroundColor('#1CFFFFFF')
          .border({ width: 1, color: '#2BFFFFFF' })
          .onClick(() => this.setOrientation(!this.landscape))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(20)
    .backgroundColor('#C2111827')
    .border({ width: 1, color: '#26FFFFFF' })
    .margin({
      left: 12,
      right: 12,
      bottom: (this.landscape ? 12 : Math.max(16, this.navBarHeightVp + 10))
    })
    .opacity(this.chromeVisible ? 1 : 0)
    .hitTestBehavior(this.chromeVisible ? HitTestMode.Default : HitTestMode.None)
    .animation({ duration: 200, curve: Curve.EaseOut })
  }

  @Builder
  private buildLoadingState() {
    Column() {
      Column({ space: 12 }) {
        LoadingProgress()
          .width(34)
          .height(34)
          .color('#60A5FA')

        Text('正在读取视频…')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F8FAFC')

        Progress({
          value: this.loadPercent,
          total: 100,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(6)
          .color('#60A5FA')
          .backgroundColor('#29FFFFFF')

        Text(
          this.totalBytes > 0
            ? `${formatFileSize(this.loadedBytes)} / ${formatFileSize(this.totalBytes)} · ${this.loadPercent}%`
            : '正在连接桌面主机…'
        )
          .fontSize(12)
          .fontFamily('monospace')
          .fontColor('#E2E8F0')

        Text('正在从桌面主机分段缓冲，完成后本地缓存秒开')
          .fontSize(11.5)
          .fontColor('#94A3B8')
          .textAlign(TextAlign.Center)

        Button('取消', { type: ButtonType.Capsule })
          .height(36)
          .padding({ left: 20, right: 20 })
          .fontSize(13)
          .fontColor('#F8FAFC')
          .backgroundColor('#24FFFFFF')
          .border({ width: 1, color: '#33FFFFFF' })
          .margin({ top: 4 })
          .onClick(() => {
            this.downloadToken.cancelled = true;
            this.getUIContext().getRouter().back();
          })
      }
      .width('82%')
      .constraintSize({ maxWidth: 300 })
      .padding({ left: 20, right: 20, top: 22, bottom: 20 })
      .borderRadius(20)
      .backgroundColor('#16FFFFFF')
      .border({ width: 1, color: '#26FFFFFF' })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private buildStatusState() {
    Column({ space: 12 }) {
      Text(
        this.phase === 'empty'
          ? '视频文件为空'
          : (this.phase === 'missing'
            ? '找不到视频文件'
            : (this.phase === 'unsupported' ? '暂不支持应用内播放此视频' : '无法读取视频'))
      )
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#F8FAFC')

      Text(
        this.phase === 'unsupported' && this.video
          ? `原视频已缓存到本地（${VideoTransferService.formatName(this.extension)} · ${formatFileSize(this.video.byteLength)}），可使用系统预览打开或保存到手机。`
          : this.errorMessage
      )
        .fontSize(13)
        .fontColor('#CBD5E1')
        .textAlign(TextAlign.Center)
        .lineHeight(20)
        .constraintSize({ maxWidth: 290 })

      Row({ space: 10 }) {
        if (this.phase === 'empty') {
          Button('返回', { type: ButtonType.Capsule })
            .height(38)
            .padding({ left: 22, right: 22 })
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor('#060A12')
            .backgroundColor('#FFFFFF')
            .onClick(() => this.getUIContext().getRouter().back())
        } else if (this.phase === 'unsupported') {
          Button('使用系统预览', { type: ButtonType.Capsule })
            .height(38)
            .padding({ left: 18, right: 18 })
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor('#060A12')
            .backgroundColor('#FFFFFF')
            .enabled(!this.openingSystemPreview)
            .onClick(() => this.openSystemPreview())

          Button('保存为本地文件', { type: ButtonType.Capsule })
            .height(38)
            .padding({ left: 16, right: 16 })
            .fontSize(13.5)
            .fontColor('#F8FAFC')
            .backgroundColor('#24FFFFFF')
            .border({ width: 1, color: '#33FFFFFF' })
            .enabled(!this.savingLocal)
            .onClick(() => this.saveToLocalFile())
        } else {
          Button('重试', { type: ButtonType.Capsule })
            .height(38)
            .padding({ left: 22, right: 22 })
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor('#060A12')
            .backgroundColor('#FFFFFF')
            .onClick(() => this.loadVideo())

          Button('复制路径', { type: ButtonType.Capsule })
            .height(38)
            .padding({ left: 18, right: 18 })
            .fontSize(13.5)
            .fontColor('#F8FAFC')
            .backgroundColor('#24FFFFFF')
            .border({ width: 1, color: '#33FFFFFF' })
            .onClick(() => this.copyPath())
        }
      }
      .margin({ top: 4 })
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private buildActions() {
    VideoFileActions({
      fileName: this.title,
      format: VideoTransferService.formatName(this.extension),
      detail: this.metaDetails(),
      allowSystemPreview: this.video !== null,
      savingGallery: this.savingGallery,
      savingLocal: this.savingLocal,
      onSaveGallery: () => { this.saveToGallery(); },
      onSaveGalleryDenied: () => { this.showToast('保存失败：未获得相册临时授权，请重试'); },
      onSaveLocal: () => { this.saveToLocalFile(); },
      onSystemPreview: () => { this.openSystemPreview(); },
      onClose: () => {
        this.showActions = false;
        this.scheduleAutoHideChrome();
      }
    })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // Dark theater background
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#060A12')

      if (this.phase === 'ready' && this.video !== null) {
        Video({
          src: this.video.uri,
          currentProgressRate: this.currentRate(),
          controller: this.videoController
        })
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .autoPlay(true)
          .muted(this.muted)
          .controls(false)
          .onPrepared((event) => {
            if (event && typeof event.duration === 'number' && event.duration >= 0) {
              this.durationSec = event.duration;
            }
            this.playing = true;
            this.scheduleAutoHideChrome();
          })
          .onStart(() => {
            this.playing = true;
            this.scheduleAutoHideChrome();
          })
          .onPause(() => {
            this.playing = false;
            this.chromeVisible = true;
            this.clearAutoHideTimer();
          })
          .onFinish(() => {
            this.playing = false;
            this.currentTimeSec = this.durationSec;
            this.chromeVisible = true;
            this.clearAutoHideTimer();
          })
          .onUpdate((event) => {
            if (!this.scrubbing && event && typeof event.time === 'number') {
              this.currentTimeSec = event.time;
            }
          })
          .onError(() => {
            if (!this.disposed && this.phase === 'ready') {
              this.playing = false;
              this.chromeVisible = true;
              this.clearAutoHideTimer();
              this.phase = 'unsupported';
            }
          })
          .onClick(() => this.toggleChrome())

        if (!this.playing || this.chromeVisible) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(24)
              .fontColor(['#FFFFFF'])
          }
          .width(56)
          .height(56)
          .backgroundColor('#94060A12')
          .border({ width: 1, color: '#3DFFFFFF' })
          .accessibilityText(this.playing ? '暂停' : '播放')
          .onClick(() => this.togglePlayPause())
        }
      } else if (this.phase === 'loading') {
        this.buildLoadingState()
      } else {
        this.buildStatusState()
      }

      // Floating top bar
      Column() {
        this.buildTopBar()
        Blank()
        if (this.phase === 'ready' && this.video !== null) {
          this.buildBottomControls()
        }
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.Transparent)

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
    .backgroundColor('#060A12')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
