import { MarkdownView } from './MarkdownView';

export class LiveAssistantTextState {
  private currentValue: string = '';
  private listener: ((next: string) => void) | null = null;

  constructor(text: string = '') {
    this.currentValue = text;
  }

  get text(): string {
    return this.currentValue;
  }

  set text(next: string) {
    if (this.currentValue === next) {
      return;
    }
    this.currentValue = next;
    if (this.listener) {
      this.listener(next);
    }
  }

  bind(listener: (next: string) => void): void {
    this.listener = listener;
  }

  unbind(listener: (next: string) => void): void {
    if (this.listener === listener) {
      this.listener = null;
    }
  }
}

@Component
export struct LiveAssistantMarkdown {
  state: LiveAssistantTextState = new LiveAssistantTextState('');
  @Prop baseFontSize: number = 15;
  @Prop worktreePath: string = '';
  @Prop sessionId: string = '';
  @Prop imageCacheRevision: number = 0;
  @Prop visualCacheRevision: number = 0;
  onLinkClick: (url: string, label: string) => void = () => {};
  onDocumentActions?: (url: string, label: string) => void;
  onTablePreview?: (markdown: string) => void;
  onImageClick: (rawUrl: string, resolvedUri: string, alt: string) => void = () => {};
  onImageRetry: (rawUrl: string) => void = () => {};
  onSvgRetry: (rawUrl: string) => void = () => {};
  onVisualRetry: (file: string) => void = () => {};
  @State private renderedText: string = '';
  private handleTextUpdate: (next: string) => void = (next: string) => {
    this.renderedText = next;
  };

  aboutToAppear(): void {
    this.renderedText = this.state.text;
    this.state.bind(this.handleTextUpdate);
  }

  aboutToDisappear(): void {
    this.state.unbind(this.handleTextUpdate);
  }

  build() {
    if (this.renderedText.length > 0) {
      MarkdownView({
        content: this.renderedText,
        baseFontSize: this.baseFontSize,
        worktreePath: this.worktreePath,
        sessionId: this.sessionId,
        imageCacheRevision: this.imageCacheRevision,
        visualCacheRevision: this.visualCacheRevision,
        onLinkClick: this.onLinkClick,
        onDocumentActions: this.onDocumentActions,
        onTablePreview: this.onTablePreview,
        onImageClick: this.onImageClick,
        onImageRetry: this.onImageRetry,
        onSvgRetry: this.onSvgRetry,
        onVisualRetry: this.onVisualRetry
      })
    }
  }
}
