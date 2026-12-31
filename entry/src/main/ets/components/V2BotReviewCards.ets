import { router } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { BotReviewAttachment, BotReviewCard, OrcaBotReviewService } from '../services/OrcaBotReviewService';
import { FilePreviewRouteParams } from '../services/OrcaModels';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

interface ReviewSubmission {
  card: BotReviewCard;
  answer: string;
  requestId: string;
  opinion: boolean;
}

interface ReviewReceipt {
  card: BotReviewCard;
  answer: string;
  eventId: string;
  summary: string;
}

@Component
export struct V2BotReviewCards {
  @Prop colorScheme: string = 'dark';
  @Prop hostId: string = '';
  @Prop botId: string = '';
  @Prop sessionId: string = '';
  @Prop worktree: string = '';
  @Prop @Watch('onAvailabilityChange') available: boolean = false;
  @Prop @Watch('onAvailabilityChange') foreground: boolean = true;
  onCardsChanged: () => void = () => {};
  @State cards: BotReviewCard[] = [];
  @State receipts: ReviewReceipt[] = [];
  @State canAnswer: boolean = false;
  @State loading: boolean = false;
  @State notice: string = '';
  @State sendingKey: string = '';
  @State showFeedback: boolean = false;
  @State editing: BotReviewCard | null = null;
  @State opinion: string = '';
  @State answerError: string = '';
  private drafts: Map<string, string> = new Map();
  @State submissions: ReviewSubmission[] = [];
  private mounted: boolean = false;
  private poll: number = -1;
  private request: number = 0;

  aboutToAppear(): void {
    this.mounted = true;
    this.onAvailabilityChange();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.request += 1;
    this.stopPolling();
  }

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private cardKey(card: BotReviewCard): string {
    return `${card.uid}:${card.questionId}`;
  }

  private activeRpc(): OrcaRpcClient | null {
    const rpc = HostSessionManager.getInstance().getActiveRpc(this.hostId);
    return this.available && rpc?.getSnapshot().state === 'connected' ? rpc : null;
  }

  private stopPolling(): void {
    if (this.poll >= 0) {
      clearInterval(this.poll);
      this.poll = -1;
    }
  }

  private onAvailabilityChange(): void {
    this.stopPolling();
    if (this.mounted && this.available && this.foreground && this.botId && this.sessionId) {
      this.refresh();
      this.poll = setInterval(() => this.refresh(), 15000);
    }
  }

  private isSameConnection(rpc: OrcaRpcClient, generation: number): boolean {
    return this.mounted && this.activeRpc() === rpc && rpc.getSnapshot().generation === generation;
  }

  private async refresh(): Promise<void> {
    const rpc = this.activeRpc();
    if (!this.mounted || !rpc || this.loading || !this.botId || !this.sessionId) {
      return;
    }
    const request = ++this.request;
    const generation = rpc.getSnapshot().generation;
    this.loading = true;
    try {
      const catalog = await OrcaBotReviewService.list(rpc, this.botId, this.sessionId, this.submissions.length > 0);
      if (request === this.request && this.isSameConnection(rpc, generation)) {
        if (JSON.stringify(this.cards) !== JSON.stringify(catalog.cards)) {
          this.onCardsChanged();
          this.cards = catalog.cards;
        }
        this.canAnswer = catalog.canAnswer;
        this.notice = '';
        if (this.editing && !this.hasCard(this.editing) && !this.submissionFor(this.editing)) {
          this.answerError = OrcaBotReviewService.expired;
        }
      }
    } catch (e) {
      if (request === this.request && this.isSameConnection(rpc, generation)) {
        const message = (e as Error).message;
        this.notice = message === OrcaBotReviewService.unsupported ? message : '无法读取 Bot 审核';
        this.canAnswer = false;
      }
    } finally {
      if (request === this.request) {
        this.loading = false;
      }
    }
  }

  private hasCard(card: BotReviewCard): boolean {
    return this.cards.some((candidate: BotReviewCard) =>
      candidate.uid === card.uid && candidate.questionId === card.questionId);
  }

  private openFeedback(card: BotReviewCard): void {
    this.editing = card;
    this.opinion = this.drafts.get(this.cardKey(card)) || '';
    this.answerError = '';
    this.showFeedback = true;
  }

  private isChangeReply(reply: string): boolean {
    return /^(需要修改|请修改|要求修改|request changes|needs changes)([\s，,。.!！]|$)/i.test(reply);
  }

  private submissionFor(card: BotReviewCard): ReviewSubmission | undefined {
    const key = this.cardKey(card);
    return this.submissions.find((submission: ReviewSubmission) => this.cardKey(submission.card) === key);
  }

  private clearSubmission(key: string): void {
    this.submissions = this.submissions.filter((submission: ReviewSubmission) => this.cardKey(submission.card) !== key);
  }

  private async submit(card: BotReviewCard, input: string, opinion: boolean = false): Promise<void> {
    if (this.sendingKey) {
      return;
    }
    const answer = input.trim();
    if (!answer) {
      this.answerError = '请输入修改说明';
      return;
    }
    const rpc = this.activeRpc();
    let submission = this.submissionFor(card);
    if (!rpc || !this.canAnswer || (!this.hasCard(card) && submission?.answer !== answer) || !card.singleAnswer) {
      this.answerError = rpc ? OrcaBotReviewService.expired : '主机离线，草稿已保留';
      return;
    }
    const key = this.cardKey(card);
    const generation = rpc.getSnapshot().generation;
    // A retry of the same intent must keep the same host deduplication key.
    if (submission?.answer !== answer) {
      submission = { card, answer, requestId: util.generateRandomUUID(), opinion };
      this.clearSubmission(key);
      this.submissions = [...this.submissions, submission];
    }
    this.sendingKey = key;
    this.answerError = '';
    try {
      const eventId = await OrcaBotReviewService.answer(rpc, this.botId, card, answer, submission.requestId);
      if (this.isSameConnection(rpc, generation)) {
        const summary = opinion ? '已记录修改意见' :
          (/^(通过|同意|approve)([\s，,。.!！]|$)/i.test(answer) ? '已记录通过' : '主机已记录审核回复');
        this.onCardsChanged();
        this.receipts = [...this.receipts, { card, answer, eventId, summary }];
        this.drafts.delete(key);
        this.clearSubmission(key);
        this.showFeedback = false;
        this.editing = null;
        // Discard reads started before the host committed this comment.
        this.request += 1;
        this.loading = false;
        this.refresh();
      }
    } catch (e) {
      if (this.mounted) {
        const message = (e as Error).message;
        this.answerError = message === OrcaBotReviewService.expired ? message : '主机未确认审核结果，可重试';
        if (message === OrcaBotReviewService.expired) {
          this.clearSubmission(key);
        }
        this.refresh();
      }
    } finally {
      this.sendingKey = '';
    }
  }

  private preview(file: BotReviewAttachment): void {
    if (!this.activeRpc()) {
      this.answerError = '主机离线，暂时无法打开原型';
      return;
    }
    const params: FilePreviewRouteParams = {
      hostId: this.hostId,
      worktreeSelector: this.worktree,
      worktreePath: '',
      sessionId: this.sessionId,
      url: file.path,
      label: file.name,
      isolatedReview: true
    };
    router.pushUrl({ url: 'pages/FilePreviewPage', params }).catch(() => {
      this.answerError = '无法打开原型，请重试';
    });
  }

  @Builder
  private feedbackSheet() {
    Column({ space: 12 }) {
      Text('需要修改').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
      Text(this.editing?.title || '').fontSize(13).fontColor(this.theme().textMuted)
      TextArea({ text: this.opinion, placeholder: '填写修改说明' })
        .height(112)
        .maxLength(500)
        .fontSize(15)
        .fontColor(this.theme().textPrimary)
        .backgroundColor(this.theme().glassCardBg)
        .borderRadius(12)
        .onChange((value: string) => {
          this.opinion = value;
          if (this.editing) {
            this.drafts.set(this.cardKey(this.editing), value);
          }
        })
      if (this.answerError || !this.available) {
        Text(!this.available ? '主机离线，草稿已保留' : this.answerError)
          .fontSize(13).fontColor(this.theme().dangerSoftText)
      }
      Row({ space: 8 }) {
        Button('取消').layoutWeight(1).enabled(!this.sendingKey).onClick(() => { this.showFeedback = false; })
        Button(this.sendingKey ? '正在提交…' : '提交修改意见').layoutWeight(1)
          .enabled(this.available && this.canAnswer && !this.sendingKey &&
            (!this.editing || this.hasCard(this.editing) || this.submissionFor(this.editing)?.answer === this.opinion.trim()))
          .onClick(() => {
            if (this.editing) {
              this.submit(this.editing, this.opinion, true);
            }
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: 24 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private attachmentRows(card: BotReviewCard) {
    ForEach(card.attachments, (file: BotReviewAttachment) => {
      Column({ space: 6 }) {
        Text(file.name).fontSize(14).fontColor(this.theme().textPrimary).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button('打开原型').width('100%').height(42)
          .fontColor(this.theme().buttonPrimaryText).backgroundColor(this.theme().buttonPrimaryBg)
          .enabled(this.available)
          .onClick(() => this.preview(file))
      }
      .width('100%')
      .padding(10)
      .backgroundColor(this.theme().glassCardBg)
      .borderRadius(12)
      .alignItems(HorizontalAlign.Start)
    }, (file: BotReviewAttachment) => file.path)
  }

  @Builder
  private reviewCard(card: BotReviewCard) {
    Column({ space: 8 }) {
      Text('待你审核').fontSize(12).fontColor(this.theme().accentSoftText)
      Text(card.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
      if (card.description) {
        Text(card.description).fontSize(14).fontColor(this.theme().textPrimary)
      }
      if (card.question && card.question !== card.description) {
        Text(card.question).fontSize(14).fontColor(this.theme().textSecondary)
      }
      this.attachmentRows(card)
      if (this.sendingKey === this.cardKey(card)) {
        Text('正在提交审核…').fontSize(13).fontColor(this.theme().textMuted)
      }
      if (!card.singleAnswer || !this.canAnswer) {
        Text(card.singleAnswer ? OrcaBotReviewService.unsupported : '请在电脑端回答这条多选或多问题审核')
          .fontSize(13).fontColor(this.theme().textMuted)
      } else {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(card.replies, (reply: string) => {
            if (!this.isChangeReply(reply)) {
              Button(reply).height(42).margin({ right: 6, bottom: 4 })
                .enabled(this.available && !this.sendingKey)
                .onClick(() => this.submit(card, reply))
            }
          }, (reply: string) => reply)
          Button('需要修改').height(42).margin({ bottom: 4 })
            .enabled(this.available && !this.sendingKey)
            .onClick(() => this.openFeedback(card))
        }
        .width('100%')
        if (this.drafts.get(this.cardKey(card))) {
          Text('修改意见草稿已保留').fontSize(12).fontColor(this.theme().textMuted)
        }
      }
    }
    .width('100%')
    .padding(14)
    .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
    .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      if (this.notice || this.answerError || (!this.available && this.cards.length > 0)) {
        Row({ space: 8 }) {
          Text(!this.available ? '主机离线，暂时无法审核' : (this.answerError || this.notice))
            .fontSize(13).fontColor(this.theme().textMuted).layoutWeight(1)
          if (this.available && this.notice !== OrcaBotReviewService.unsupported) {
            Button('刷新').height(36).onClick(() => this.refresh())
          }
        }
        .width('100%')
      }
      ForEach(this.cards, (card: BotReviewCard) => {
        if (!this.receipts.some((receipt: ReviewReceipt) => this.cardKey(receipt.card) === this.cardKey(card))) {
          this.reviewCard(card)
        }
      }, (card: BotReviewCard) => this.cardKey(card))
      ForEach(this.submissions, (submission: ReviewSubmission) => {
        if (!this.hasCard(submission.card)) {
          Column({ space: 7 }) {
            Text(submission.card.title).fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
            Text('等待确认审核结果').fontSize(13).fontColor(this.theme().textMuted)
            Button('重试确认').height(40).enabled(this.available && this.canAnswer && !this.sendingKey)
              .onClick(() => this.submit(submission.card, submission.answer, submission.opinion))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }, (submission: ReviewSubmission) => submission.requestId)
      ForEach(this.receipts, (receipt: ReviewReceipt) => {
        Column({ space: 6 }) {
          Text(receipt.card.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
          Text(receipt.summary).fontSize(13).fontColor(this.theme().accentSoftText)
          Text(receipt.answer).fontSize(14).fontColor(this.theme().textPrimary)
          this.attachmentRows(receipt.card)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor(this.theme().glassCardBg)
        .alignItems(HorizontalAlign.Start)
      }, (receipt: ReviewReceipt) => receipt.eventId)
    }
    .width('100%')
    .bindSheet($$this.showFeedback, this.feedbackSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: false,
      showClose: false,
      systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
    })
  }
}
