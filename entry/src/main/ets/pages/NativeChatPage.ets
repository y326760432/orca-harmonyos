import { KeyboardAvoidMode, promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from '../transport/rpc/OrcaRpcClient';
import {
  AgentSessionCursor,
  AgentSessionSnapshotResult,
  ChatActivityGroupPayload,
  ChatActivityStep,
  ChatAttachmentChip,
  ChatPromptOption,
  ChatQuestionAnswerInput,
  ChatQuestionItem,
  ChatQuestionPayload,
  FilePreviewRouteParams,
  NativeChatItem,
  NativeChatRouteParams,
  PendingLocalAttachment
} from '../services/OrcaModels';
import { ChatActivityGrouper } from '../services/ChatActivityGrouper';
import { FilePreviewService } from '../services/FilePreviewService';
import { LocalNotificationService } from '../services/LocalNotificationService';
import { OrcaNativeService } from '../services/OrcaNativeService';
import { FileTransferService, UploadedFileResult, formatFileSize } from '../services/FileTransferService';
import { ImagePreviewCache } from '../services/ImagePreviewCache';
import { TerminalTranscriptParser } from '../services/TerminalTranscriptParser';
import { MarkdownView } from '../components/MarkdownView';
import { getTheme, ThemePalette } from '../theme/AppTheme';

@Entry
@Component
struct NativeChatPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @StorageProp('keyboardVisible') keyboardVisible: boolean = false;
  @StorageLink('pendingNotificationChatJson') @Watch('onPendingNotifyChat') pendingNotificationChatJson: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }
  @State hostId: string = '';
  @State sessionKind: 'agent-chat' | 'terminal' = 'agent-chat';
  @State title: string = '对话';
  @State subtitle: string = '';
  @State worktreeId: string = '';
  @State worktreeSelector: string = '';
  @State worktreeName: string = '';
  @State worktreePath: string = '';
  @State repoName: string = '';
  @State sessionId: string = '';
  @State terminalHandle: string = '';
  @State agentName: string = '';

  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State errorMessage: string = '';
  @State connectionState: string = 'connected';
  @State isWorking: boolean = false;
  @State hasOlder: boolean = false;
  @State loadingOlder: boolean = false;
  @State messages: NativeChatItem[] = [];
  @State expandedCardIds: string[] = [];

  // Terminal raw console toggle
  @State terminalRawMode: boolean = false;
  @State terminalRawText: string = '';

  // Composer & attachments
  @State inputText: string = '';
  @State pendingAttachments: PendingLocalAttachment[] = [];
  @State showAttachMenu: boolean = false;
  @State isSending: boolean = false;
  @State sendStatusHint: string = '';
  @State respondingItemId: string = '';
  @State questionDraftRevision: number = 0;
  @State fullScreenImageUri: string = '';

  private listScroller: Scroller = new Scroller();
  private rawScroller: Scroller = new Scroller();
  private rpcClient: OrcaRpcClient | null = null;
  private activeSubId: string = '';
  private connListener: ConnectionListener | null = null;
  private currentFence: number = 1;
  private oldestCursor: AgentSessionCursor | null = null;
  private deviceClientId: string = 'harmonyos-native';
  private rawAgentItems: Map<string, NativeChatItem> = new Map();
  private questionSelectedOptions: Map<string, string[]> = new Map();
  private questionOtherText: Map<string, string> = new Map();

  // Terminal streaming state
  private terminalActiveReplyId: string = '';
  private terminalActiveRawChunks: string = '';
  private terminalFlushTimer: number = -1;
  private terminalSeq: number = 1;

  aboutToAppear(): void {
    this.setupKeyboardResize();
    const params = router.getParams() as NativeChatRouteParams | undefined;
    if (!params || !params.hostId) {
      this.phase = 'error';
      this.errorMessage = '缺少会话参数';
      return;
    }
    this.hostId = params.hostId;
    this.sessionKind = params.kind === 'terminal' ? 'terminal' : 'agent-chat';
    this.title = params.title || (this.sessionKind === 'agent-chat' ? 'Agent 对话' : '终端会话');
    this.worktreeId = params.worktreeId || '';
    this.worktreeSelector = params.worktreeSelector || '';
    this.worktreeName = params.worktreeName || '';
    this.worktreePath = params.worktreePath || '';
    this.repoName = params.repoName || '';
    this.sessionId = params.sessionId || '';
    this.terminalHandle = params.terminalHandle || '';
    this.agentName = params.agent || '';
    this.subtitle = this.repoName.length > 0 && this.worktreeName.length > 0
      ? `${this.repoName} · ${this.worktreeName}`
      : (this.worktreeName || this.repoName || this.agentName);

    const host = HostSessionManager.getInstance().getActiveHost(this.hostId);
    if (host && host.deviceId) {
      this.deviceClientId = host.deviceId;
    }

    this.initSession();
    LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
  }

  aboutToDisappear(): void {
    LocalNotificationService.getInstance().setActiveChatSession('');
    this.clearTerminalFlushTimer();
    this.teardownSubscriptions();
  }

  onPageShow(): void {
    LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
    LocalNotificationService.getInstance().consumePendingNotificationNavigation(this.sessionId);
    if (this.rpcClient && this.phase === 'ready') {
      this.rpcClient.probeOrReconnect();
    }
  }

  onPageHide(): void {
    LocalNotificationService.getInstance().setActiveChatSession('');
  }

  onPendingNotifyChat(): void {
    if (this.pendingNotificationChatJson.length > 0) {
      LocalNotificationService.getInstance().consumePendingNotificationNavigation(this.sessionId);
    }
  }

  onBackPress(): boolean {
    if (this.fullScreenImageUri.length > 0) {
      this.fullScreenImageUri = '';
      return true;
    }
    if (this.showAttachMenu) {
      this.showAttachMenu = false;
      return true;
    }
    return false;
  }

  private setupKeyboardResize(): void {
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        try {
          win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
        } catch {
          // ignore
        }
      })
      .catch(() => {});
  }

  private clearTerminalFlushTimer(): void {
    if (this.terminalFlushTimer >= 0) {
      clearTimeout(this.terminalFlushTimer);
      this.terminalFlushTimer = -1;
    }
  }

  private teardownSubscriptions(): void {
    if (this.rpcClient) {
      if (this.activeSubId.length > 0) {
        this.rpcClient.unsubscribe(this.activeSubId);
        this.activeSubId = '';
      }
      if (this.connListener) {
        this.rpcClient.removeListener(this.connListener);
        this.connListener = null;
      }
    }
  }

  private async initSession(): Promise<void> {
    this.teardownSubscriptions();
    this.phase = 'loading';
    this.errorMessage = '';

    try {
      let rpc = HostSessionManager.getInstance().getActiveRpc(this.hostId);
      if (!rpc || rpc.getSnapshot().state !== 'connected') {
        const bundle = await HostSessionManager.getInstance().ensureConnected(this.hostId);
        rpc = bundle.rpc;
      }
      this.rpcClient = rpc;
      this.connectionState = rpc.getSnapshot().state;

      const listener: ConnectionListener = {
        onStateChange: (snap: RpcConnectionSnapshot) => {
          const prev = this.connectionState;
          this.connectionState = snap.state;
          if (prev !== 'connected' && snap.state === 'connected' && this.phase === 'ready' && this.rpcClient) {
            this.resubscribeActiveStream();
          }
        }
      };
      this.connListener = listener;
      rpc.addListener(listener);

      if (this.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
        this.startAgentChatStream(rpc);
      } else if (this.terminalHandle.length > 0) {
        this.sessionKind = 'terminal';
        await this.startTerminalStream(rpc);
      } else {
        throw new Error('该会话缺少有效的 sessionId 或 terminalHandle');
      }
    } catch (e) {
      this.phase = 'error';
      this.errorMessage = (e as Error).message;
    }
  }

  private resubscribeActiveStream(): void {
    if (!this.rpcClient) {
      return;
    }
    if (this.activeSubId.length > 0) {
      this.rpcClient.unsubscribe(this.activeSubId);
      this.activeSubId = '';
    }
    if (this.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
      this.startAgentChatStream(this.rpcClient);
    } else if (this.terminalHandle.length > 0) {
      this.startTerminalStream(this.rpcClient).catch(() => {});
    }
  }

  private startAgentChatStream(rpc: OrcaRpcClient): void {
    this.activeSubId = OrcaNativeService.subscribeAgentSession(rpc, this.sessionId, {
      onSnapshot: (snap: AgentSessionSnapshotResult) => {
        this.currentFence = snap.fence;
        this.oldestCursor = snap.oldestCursor;
        this.hasOlder = snap.hasOlder;
        this.isWorking = snap.isWorking;
        this.rawAgentItems.clear();
        for (let i = 0; i < snap.items.length; i++) {
          this.rawAgentItems.set(snap.items[i].id, snap.items[i]);
        }
        this.rebuildDisplayedAgentMessages();
        this.phase = 'ready';
        this.scrollToBottom();
      },
      onBatch: (
        batchItems: NativeChatItem[],
        removedIds: string[],
        fence: number | null,
        _cursor: AgentSessionCursor | null,
        isWorking: boolean | null
      ) => {
        if (fence !== null && fence > 0) {
          this.currentFence = fence;
        }
        if (isWorking !== null) {
          this.isWorking = isWorking;
        }
        if (batchItems.length > 0 || removedIds.length > 0) {
          this.mergeAgentBatch(batchItems, removedIds);
          this.scrollToBottom();
        }
      },
      onConversationName: (name: string) => {
        if (name.length > 0) {
          this.title = name;
        }
      },
      onEnd: (_reason: string) => {
        this.isWorking = false;
      },
      onError: (msg: string) => {
        if (this.phase === 'loading') {
          this.phase = 'error';
          this.errorMessage = msg;
        } else {
          this.showToast(`连接异常：${msg}`);
        }
      }
    });
  }

  private async startTerminalStream(rpc: OrcaRpcClient): Promise<void> {
    this.activeSubId = OrcaNativeService.subscribeTerminal(
      rpc,
      this.terminalHandle,
      this.deviceClientId,
      {
        onSnapshot: (serialized: string) => {
          const clean = TerminalTranscriptParser.cleanForConversation(serialized);
          this.terminalRawText = TerminalTranscriptParser.stripAnsi(serialized);
          if (clean.length > 0) {
            this.upsertTerminalInitialBubble(clean, serialized);
          }
          this.phase = 'ready';
          this.scrollToBottom();
        },
        onOutput: (chunk: string) => {
          this.terminalRawText = this.appendTrimmedRaw(this.terminalRawText, TerminalTranscriptParser.stripAnsi(chunk));
          this.terminalActiveRawChunks += chunk;
          this.scheduleTerminalFlush();
        },
        onEnd: (_reason: string) => {
          this.isWorking = false;
        },
        onError: (msg: string) => {
          if (this.phase === 'loading') {
            this.phase = 'error';
            this.errorMessage = msg;
          } else {
            this.showToast(`终端流异常：${msg}`);
          }
        }
      }
    );

    // Also pull immediate rendered screen snapshot so page becomes ready fast
    try {
      const screen = await OrcaNativeService.readTerminalScreen(rpc, this.terminalHandle);
      if (screen.length > 0) {
        const clean = TerminalTranscriptParser.cleanForConversation(screen);
        this.terminalRawText = TerminalTranscriptParser.stripAnsi(screen);
        if (clean.length > 0 && this.messages.length === 0) {
          this.upsertTerminalInitialBubble(clean, screen);
        }
      }
    } catch {
      // ignore if subscribe already delivered snapshot
    }
    this.phase = 'ready';
    this.scrollToBottom();
  }

  private appendTrimmedRaw(base: string, extra: string): string {
    if (extra.length === 0) {
      return base;
    }
    const combined = base.length > 0 ? `${base}\n${extra}` : extra;
    const maxLen = 24000;
    return combined.length > maxLen ? combined.slice(combined.length - maxLen) : combined;
  }

  private upsertTerminalInitialBubble(cleanText: string, rawText: string): void {
    const id = 'term_initial_snapshot';
    const next = this.messages.slice();
    let found = false;
    for (let i = 0; i < next.length; i++) {
      if (next[i].id === id) {
        next[i] = {
          id,
          kind: 'assistant',
          text: cleanText,
          timestamp: next[i].timestamp,
          sequence: 0,
          sequenceIndex: 0,
          deliveryState: 'sent',
          attachments: [],
          rawText
        };
        found = true;
        break;
      }
    }
    if (!found) {
      next.unshift({
        id,
        kind: 'assistant',
        text: cleanText,
        timestamp: Date.now(),
        sequence: 0,
        sequenceIndex: 0,
        deliveryState: 'sent',
        attachments: [],
        rawText
      });
    }
    this.messages = next;
  }

  private scheduleTerminalFlush(): void {
    if (this.terminalFlushTimer >= 0) {
      return;
    }
    this.terminalFlushTimer = setTimeout(() => {
      this.terminalFlushTimer = -1;
      this.flushTerminalOutputBubble();
    }, 180);
  }

  private flushTerminalOutputBubble(): void {
    const cleaned = TerminalTranscriptParser.cleanForConversation(this.terminalActiveRawChunks);
    if (cleaned.length === 0) {
      return;
    }
    if (this.terminalActiveReplyId.length === 0) {
      this.terminalSeq += 1;
      this.terminalActiveReplyId = `term_reply_${Date.now().toString(36)}_${this.terminalSeq}`;
    }
    const replyId = this.terminalActiveReplyId;
    const next = this.messages.slice();
    let updated = false;
    for (let i = 0; i < next.length; i++) {
      if (next[i].id === replyId) {
        next[i] = {
          id: replyId,
          kind: 'assistant',
          text: cleaned,
          timestamp: Date.now(),
          sequence: next[i].sequence,
          sequenceIndex: 0,
          deliveryState: 'sent',
          attachments: [],
          rawText: this.terminalActiveRawChunks
        };
        updated = true;
        break;
      }
    }
    if (!updated) {
      next.push({
        id: replyId,
        kind: 'assistant',
        text: cleaned,
        timestamp: Date.now(),
        sequence: this.terminalSeq,
        sequenceIndex: 0,
        deliveryState: 'sent',
        attachments: [],
        rawText: this.terminalActiveRawChunks
      });
    }
    this.messages = next;
    this.scrollToBottom();
  }

  private sortChatItems(items: NativeChatItem[]): NativeChatItem[] {
    return items.slice().sort((a: NativeChatItem, b: NativeChatItem) => {
      if (a.sequence !== b.sequence) {
        return a.sequence - b.sequence;
      }
      if (a.sequenceIndex !== b.sequenceIndex) {
        return a.sequenceIndex - b.sequenceIndex;
      }
      return a.timestamp - b.timestamp;
    });
  }

  private foldToolResultItems(sorted: NativeChatItem[]): NativeChatItem[] {
    const out: NativeChatItem[] = [];
    const toolIndexByCallId: Map<string, number> = new Map();

    for (let i = 0; i < sorted.length; i++) {
      const m = sorted[i];
      if (m.kind === 'tool' && m.toolCall && m.toolCall.isResultOnly === true) {
        const cid = m.toolCall.callId ?? '';
        let targetIdx = -1;
        if (cid.length > 0 && toolIndexByCallId.has(cid)) {
          targetIdx = toolIndexByCallId.get(cid) ?? -1;
        } else if (out.length > 0) {
          const prev = out[out.length - 1];
          if (
            prev.kind === 'tool' &&
            prev.toolCall &&
            prev.toolCall.isResultOnly !== true &&
            prev.toolCall.outputSummary.length === 0
          ) {
            targetIdx = out.length - 1;
          }
        }
        if (targetIdx >= 0) {
          const target = out[targetIdx];
          if (target.toolCall) {
            const combinedOut = target.toolCall.outputSummary.length > 0
              ? `${target.toolCall.outputSummary}\n${m.toolCall.outputSummary}`
              : m.toolCall.outputSummary;
            out[targetIdx] = {
              id: target.id,
              revision: Math.max(target.revision ?? 0, m.revision ?? 0) + 1,
              kind: target.kind,
              text: target.text,
              timestamp: target.timestamp,
              sequence: target.sequence,
              sequenceIndex: target.sequenceIndex,
              deliveryState: target.deliveryState,
              attachments: target.attachments,
              toolCall: {
                name: target.toolCall.name,
                inputSummary: target.toolCall.inputSummary,
                outputSummary: combinedOut,
                state: m.toolCall.state === 'failed' ? 'failed' : (target.toolCall.state === 'running' ? 'completed' : target.toolCall.state),
                callId: target.toolCall.callId
              }
            };
          }
          continue;
        }
      }

      const idx = out.length;
      out.push(m);
      if (m.kind === 'tool' && m.toolCall && m.toolCall.isResultOnly !== true) {
        const cid = m.toolCall.callId ?? '';
        if (cid.length > 0) {
          toolIndexByCallId.set(cid, idx);
        }
      }
    }
    return out;
  }

  private rebuildDisplayedAgentMessages(): void {
    const list: NativeChatItem[] = [];
    this.rawAgentItems.forEach((item: NativeChatItem) => {
      list.push(item);
    });
    const folded = this.foldToolResultItems(this.sortChatItems(list));
    const hydrated = this.hydrateCachedImageUris(folded);
    const grouped = ChatActivityGrouper.groupActivityItems(hydrated);
    this.messages = grouped;
    this.prefetchRemoteImages(grouped);
  }

  private mergeAgentBatch(incoming: NativeChatItem[], removedIds: string[]): void {
    const removedSet: Set<string> = new Set(removedIds);

    // Seed rawAgentItems from current messages if empty (e.g. optimistic user bubble sent before snapshot)
    if (this.rawAgentItems.size === 0 && this.messages.length > 0) {
      for (let i = 0; i < this.messages.length; i++) {
        if (this.messages[i].kind !== 'activity-group') {
          this.rawAgentItems.set(this.messages[i].id, this.messages[i]);
        }
      }
    }

    // Remove optimistic local user bubbles once real server user rows arrive
    let hasIncomingUser = false;
    for (let i = 0; i < incoming.length; i++) {
      if (incoming[i].kind === 'user') {
        hasIncomingUser = true;
        break;
      }
    }

    removedSet.forEach((id: string) => {
      this.rawAgentItems.delete(id);
    });
    if (hasIncomingUser) {
      const toDrop: string[] = [];
      this.rawAgentItems.forEach((_v: NativeChatItem, key: string) => {
        if (key.startsWith('local_optimistic_')) {
          toDrop.push(key);
        }
      });
      for (let i = 0; i < toDrop.length; i++) {
        this.rawAgentItems.delete(toDrop[i]);
      }
    }

    for (let i = 0; i < incoming.length; i++) {
      const m = incoming[i];
      if (!removedSet.has(m.id)) {
        this.rawAgentItems.set(m.id, m);
      }
    }

    this.rebuildDisplayedAgentMessages();
  }

  private hydrateCachedImageUris(items: NativeChatItem[]): NativeChatItem[] {
    const ctx = getContext(this);
    const out: NativeChatItem[] = [];
    for (let i = 0; i < items.length; i++) {
      const m = items[i];
      if (m.attachments.length === 0) {
        out.push(m);
        continue;
      }
      let anyUpdated = false;
      const nextAtts: ChatAttachmentChip[] = [];
      for (let j = 0; j < m.attachments.length; j++) {
        const c = m.attachments[j];
        if (c.isImage && c.localUri.length === 0 && c.path.length > 0) {
          const cached = ImagePreviewCache.getCachedUri(ctx, c.path);
          if (cached.length > 0) {
            anyUpdated = true;
            nextAtts.push({
              name: c.name,
              path: c.path,
              isImage: c.isImage,
              localUri: cached,
              byteLength: c.byteLength
            });
            continue;
          }
        }
        nextAtts.push(c);
      }
      if (anyUpdated) {
        out.push({
          id: m.id,
          revision: m.revision,
          kind: m.kind,
          text: m.text,
          timestamp: m.timestamp,
          sequence: m.sequence,
          sequenceIndex: m.sequenceIndex,
          deliveryState: m.deliveryState,
          attachments: nextAtts,
          toolCall: m.toolCall,
          diff: m.diff,
          approval: m.approval,
          question: m.question,
          activityGroup: m.activityGroup,
          rawText: m.rawText
        });
      } else {
        out.push(m);
      }
    }
    return out;
  }

  private prefetchRemoteImages(items: NativeChatItem[]): void {
    if (!this.rpcClient) {
      return;
    }
    const rpc = this.rpcClient;
    const ctx = getContext(this);
    const pathsToFetch: string[] = [];
    for (let i = 0; i < items.length; i++) {
      const atts = items[i].attachments;
      for (let j = 0; j < atts.length; j++) {
        const c = atts[j];
        if (c.isImage && c.localUri.length === 0 && c.path.length > 0) {
          if (!pathsToFetch.includes(c.path)) {
            pathsToFetch.push(c.path);
          }
        }
      }
    }
    for (let i = 0; i < pathsToFetch.length; i++) {
      const hostPath = pathsToFetch[i];
      ImagePreviewCache.fetchPreviewUri(ctx, rpc, hostPath, this.worktreeSelector)
        .then((uri: string) => {
          if (uri.length > 0) {
            this.applyResolvedImageUri(hostPath, uri);
          }
        })
        .catch(() => {});
    }
  }

  private applyResolvedImageUri(hostPath: string, resolvedUri: string): void {
    let changed = false;
    const nextList: NativeChatItem[] = [];
    for (let i = 0; i < this.messages.length; i++) {
      const m = this.messages[i];
      let itemChanged = false;
      const nextAtts: ChatAttachmentChip[] = [];
      for (let j = 0; j < m.attachments.length; j++) {
        const c = m.attachments[j];
        if (c.isImage && c.path === hostPath && c.localUri !== resolvedUri) {
          itemChanged = true;
          changed = true;
          nextAtts.push({
            name: c.name,
            path: c.path,
            isImage: c.isImage,
            localUri: resolvedUri,
            byteLength: c.byteLength
          });
        } else {
          nextAtts.push(c);
        }
      }
      if (itemChanged) {
        nextList.push({
          id: m.id,
          revision: m.revision,
          kind: m.kind,
          text: m.text,
          timestamp: m.timestamp,
          sequence: m.sequence,
          sequenceIndex: m.sequenceIndex,
          deliveryState: m.deliveryState,
          attachments: nextAtts,
          toolCall: m.toolCall,
          diff: m.diff,
          approval: m.approval,
          question: m.question,
          activityGroup: m.activityGroup,
          rawText: m.rawText
        });
      } else {
        nextList.push(m);
      }
    }
    if (changed) {
      this.messages = nextList;
    }
  }

  private stepDetailKey(groupId: string, stepId: string): string {
    return `${groupId}::${stepId}`;
  }

  private isActivityGroupRunning(item: NativeChatItem, group: ChatActivityGroupPayload): boolean {
    if (group.runningCount > 0) {
      return true;
    }
    return (
      this.isWorking &&
      this.messages.length > 0 &&
      this.messages[this.messages.length - 1].id === item.id
    );
  }

  private isLastItemActiveActivityGroup(): boolean {
    if (this.messages.length === 0) {
      return false;
    }
    const last = this.messages[this.messages.length - 1];
    return last.kind === 'activity-group' && last.activityGroup !== undefined;
  }

  private activityGroupHeaderTitle(item: NativeChatItem, group: ChatActivityGroupPayload): string {
    return this.isActivityGroupRunning(item, group) ? group.runningTitle : group.collapsedTitle;
  }

  private hasStepDetail(step: ChatActivityStep): boolean {
    if (step.kind === 'reasoning') {
      return step.reasoningText.length > 0;
    }
    return step.fullInput.length > 0 || step.fullOutput.length > 0;
  }

  private canExpandActivityGroup(group: ChatActivityGroupPayload): boolean {
    if (group.steps.length > 1) {
      return true;
    }
    if (group.steps.length === 1) {
      return this.hasStepDetail(group.steps[0]);
    }
    return false;
  }

  private stepDotColor(step: ChatActivityStep): string {
    if (step.kind === 'reasoning') {
      return this.theme().purpleSoftText;
    }
    if (step.state === 'running') {
      return '#D29922';
    }
    if (step.state === 'failed') {
      return '#F85149';
    }
    return '#3FB950';
  }

  private activityGroupExpandedChildrenKey(groupId: string, steps: ChatActivityStep[]): string {
    let mask = '';
    for (let i = 0; i < steps.length; i++) {
      if (this.isCardExpanded(this.stepDetailKey(groupId, steps[i].id))) {
        mask += `_${i}`;
      }
    }
    return mask;
  }

  private chatItemRenderKey(item: NativeChatItem): string {
    if (item.kind === 'activity-group' && item.activityGroup) {
      const g = item.activityGroup;
      const exp = this.isCardExpanded(item.id) ? '1' : '0';
      const childExp = exp === '1' ? this.activityGroupExpandedChildrenKey(item.id, g.steps) : '';
      const liveTail = this.isActivityGroupRunning(item, g) ? '1' : '0';
      return `${item.id}_${g.steps.length}_${g.runningCount}_${g.failedCount}_${g.revisionSum}_${g.contentFootprint}_${liveTail}_${exp}_${childExp}_${this.colorScheme}`;
    }
    const tcKey = item.toolCall
      ? `${item.toolCall.state}_${item.toolCall.outputSummary.length}_${item.toolCall.inputSummary.length}`
      : '';
    const diffLen = item.diff ? item.diff.patchHead.length : 0;
    const exp = this.isCardExpanded(item.id) ? '1' : '0';
    const busy = this.respondingItemId === item.id ? '1' : '0';
    const qDraft = item.kind === 'question' ? `_${this.questionDraftRevision}` : '';
    return `${item.id}_${item.revision ?? 0}_${item.text.length}_${item.deliveryState}_${tcKey}_${diffLen}_${this.attachmentsRenderKey(item.attachments)}_${item.approval?.resolutionState ?? ''}_${item.question?.resolutionState ?? ''}_${busy}_${exp}${qDraft}_${this.colorScheme}`;
  }

  private attachmentsRenderKey(atts: ChatAttachmentChip[]): string {
    if (atts.length === 0) {
      return '0';
    }
    let key = `${atts.length}`;
    for (let i = 0; i < atts.length; i++) {
      key += `_${atts[i].localUri.length}`;
    }
    return key;
  }

  private getImageAttachments(atts: ChatAttachmentChip[]): ChatAttachmentChip[] {
    return atts.filter((c: ChatAttachmentChip) => c.isImage);
  }

  private getFileAttachments(atts: ChatAttachmentChip[]): ChatAttachmentChip[] {
    return atts.filter((c: ChatAttachmentChip) => !c.isImage);
  }

  private async loadOlderMessages(): Promise<void> {
    if (!this.rpcClient || this.loadingOlder || !this.oldestCursor || this.sessionKind !== 'agent-chat') {
      return;
    }
    this.loadingOlder = true;
    try {
      const page = await OrcaNativeService.loadOlderAgentHistory(
        this.rpcClient,
        this.sessionId,
        this.oldestCursor,
        40
      );
      if (page) {
        this.oldestCursor = page.oldestCursor;
        this.hasOlder = page.hasOlder;
        this.mergeAgentBatch(page.items, []);
      }
    } catch (e) {
      this.showToast(`加载历史失败：${(e as Error).message}`);
    } finally {
      this.loadingOlder = false;
    }
  }

  private scrollToBottom(): void {
    setTimeout(() => {
      try {
        if (this.terminalRawMode) {
          this.rawScroller.scrollEdge(Edge.Bottom);
        } else if (this.messages.length > 0) {
          this.listScroller.scrollToIndex(this.messages.length - 1, true, ScrollAlign.END);
        }
      } catch {
        // ignore
      }
    }, 60);
  }

  private showToast(message: string): void {
    try {
      promptAction.showToast({ message, duration: 2200 });
    } catch {
      // ignore
    }
  }

  private copyText(text: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data)
        .then(() => {
          this.showToast('已复制到剪贴板');
        })
        .catch(() => {});
    } catch {
      // ignore
    }
  }

  private isCardExpanded(id: string): boolean {
    return this.expandedCardIds.includes(id);
  }

  private toggleCardExpanded(id: string): void {
    if (this.expandedCardIds.includes(id)) {
      this.expandedCardIds = this.expandedCardIds.filter((item: string) => item !== id);
    } else {
      const next = this.expandedCardIds.slice();
      next.push(id);
      this.expandedCardIds = next;
    }
  }

  // ─── File & Image Picking ──────────────────────────────────────────────────

  private async handleTakePhoto(): Promise<void> {
    this.showAttachMenu = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const captured = await FileTransferService.takePhoto(ctx);
      if (captured !== null) {
        const next = this.pendingAttachments.slice();
        next.push(captured);
        this.pendingAttachments = next;
      }
    } catch (e) {
      this.showToast(`拍照失败：${(e as Error).message}`);
    }
  }

  private async handlePickMedia(): Promise<void> {
    this.showAttachMenu = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const picked = await FileTransferService.pickMedia(ctx, 6);
      if (picked.length > 0) {
        const next = this.pendingAttachments.slice();
        for (let i = 0; i < picked.length; i++) {
          next.push(picked[i]);
        }
        this.pendingAttachments = next;
      }
    } catch (e) {
      this.showToast(`选择照片/视频失败：${(e as Error).message}`);
    }
  }

  private async handlePickDocuments(): Promise<void> {
    this.showAttachMenu = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const picked = await FileTransferService.pickDocuments(ctx, 5);
      if (picked.length > 0) {
        const next = this.pendingAttachments.slice();
        for (let i = 0; i < picked.length; i++) {
          next.push(picked[i]);
        }
        this.pendingAttachments = next;
      }
    } catch (e) {
      this.showToast(`选择文件失败：${(e as Error).message}`);
    }
  }

  private removePendingAttachment(id: string): void {
    this.pendingAttachments = this.pendingAttachments.filter((a: PendingLocalAttachment) => a.id !== id);
  }

  private updateAttachmentProgress(id: string, uploading: boolean, progress: number, error: string = ''): void {
    const next: PendingLocalAttachment[] = [];
    for (let i = 0; i < this.pendingAttachments.length; i++) {
      const a = this.pendingAttachments[i];
      if (a.id === id) {
        next.push({
          id: a.id,
          uri: a.uri,
          name: a.name,
          byteLength: a.byteLength,
          isImage: a.isImage,
          uploading,
          progress,
          uploadedHostPath: a.uploadedHostPath,
          error
        });
      } else {
        next.push(a);
      }
    }
    this.pendingAttachments = next;
  }

  // ─── Sending Message & Files ───────────────────────────────────────────────

  private async handleSend(): Promise<void> {
    if (!this.rpcClient || this.isSending) {
      return;
    }
    const text = this.inputText.trim();
    const attachmentsToSend = this.pendingAttachments.slice();
    if (text.length === 0 && attachmentsToSend.length === 0) {
      return;
    }

    this.showAttachMenu = false;
    this.isSending = true;
    this.sendStatusHint = attachmentsToSend.length > 0 ? '正在上传附件...' : '正在发送...';

    const uploaded: UploadedFileResult[] = [];
    const chipList: ChatAttachmentChip[] = [];

    try {
      // 1. Upload every attached image/file over E2EE v2 RPC
      for (let i = 0; i < attachmentsToSend.length; i++) {
        const att = attachmentsToSend[i];
        this.sendStatusHint = `正在上传 (${i + 1}/${attachmentsToSend.length}) ${att.name}`;
        this.updateAttachmentProgress(att.id, true, 5);

        let res: UploadedFileResult;
        if (this.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
          res = await FileTransferService.uploadForAgentSession(
            this.rpcClient,
            this.sessionId,
            this.worktreeSelector,
            this.worktreePath,
            att,
            (sent: number, total: number) => {
              const pct = total > 0 ? Math.min(99, Math.floor((sent / total) * 100)) : 100;
              this.updateAttachmentProgress(att.id, true, pct);
            }
          );
        } else {
          if (this.worktreeSelector.length === 0) {
            throw new Error('当前终端缺少工作区标识，无法上传文件');
          }
          res = await FileTransferService.uploadToWorktree(
            this.rpcClient,
            this.worktreeSelector,
            this.worktreePath,
            att,
            (sent: number, total: number) => {
              const pct = total > 0 ? Math.min(99, Math.floor((sent / total) * 100)) : 100;
              this.updateAttachmentProgress(att.id, true, pct);
            }
          );
        }

        this.updateAttachmentProgress(att.id, false, 100);
        uploaded.push(res);
        let previewLocalUri = att.uri.startsWith('/') ? `file://${att.uri}` : att.uri;
        if (res.isImage) {
          previewLocalUri = ImagePreviewCache.cacheUploadedLocalFile(getContext(this), res.hostPath, att.uri);
        }
        chipList.push({
          name: res.name,
          path: res.hostPath,
          isImage: res.isImage,
          localUri: previewLocalUri,
          byteLength: res.byteLength
        });
      }

      // 2. Dispatch message
      this.sendStatusHint = '正在发送消息...';
      if (this.sessionKind === 'agent-chat') {
        await this.dispatchAgentChatMessage(text, uploaded, chipList);
      } else {
        await this.dispatchTerminalMessage(text, uploaded, chipList);
      }

      this.inputText = '';
      this.pendingAttachments = [];
    } catch (e) {
      this.showToast(`发送失败：${(e as Error).message}`);
    } finally {
      this.isSending = false;
      this.sendStatusHint = '';
    }
  }

  private async dispatchAgentChatMessage(
    text: string,
    uploaded: UploadedFileResult[],
    chips: ChatAttachmentChip[]
  ): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    const optimisticId = `local_optimistic_${Date.now().toString(36)}`;
    const maxSeq = this.messages.length > 0 ? this.messages[this.messages.length - 1].sequence + 1 : 1;
    const optimisticMsg: NativeChatItem = {
      id: optimisticId,
      kind: 'user',
      text: text,
      timestamp: Date.now(),
      sequence: maxSeq,
      sequenceIndex: 0,
      deliveryState: 'pending',
      attachments: chips
    };
    this.rawAgentItems.set(optimisticId, optimisticMsg);
    this.rebuildDisplayedAgentMessages();
    this.scrollToBottom();

    let sendRes = await OrcaNativeService.sendAgentMessage(
      this.rpcClient,
      this.sessionId,
      this.currentFence,
      text,
      uploaded
    );

    // Retry once if desktop host reported a newer runtime fence
    if (!sendRes.ok && sendRes.fence !== null && sendRes.fence !== this.currentFence) {
      this.currentFence = sendRes.fence;
      sendRes = await OrcaNativeService.sendAgentMessage(
        this.rpcClient,
        this.sessionId,
        this.currentFence,
        text,
        uploaded
      );
    }

    if (!sendRes.ok) {
      this.rawAgentItems.delete(optimisticId);
      this.rebuildDisplayedAgentMessages();
      throw new Error(sendRes.errorMessage || '桌面端拒绝发送');
    }

    if (sendRes.fence !== null) {
      this.currentFence = sendRes.fence;
    }
    this.isWorking = true;
    HostSessionManager.getInstance().markSessionWorking(this.sessionId);

    // Mark optimistic bubble as sent/queued until journal batch replaces it
    const existingOpt = this.rawAgentItems.get(optimisticId);
    if (existingOpt) {
      this.rawAgentItems.set(optimisticId, {
        id: existingOpt.id,
        revision: (existingOpt.revision ?? 0) + 1,
        kind: existingOpt.kind,
        text: existingOpt.text,
        timestamp: existingOpt.timestamp,
        sequence: existingOpt.sequence,
        sequenceIndex: existingOpt.sequenceIndex,
        deliveryState: sendRes.queued ? 'queued' : 'sent',
        attachments: existingOpt.attachments
      });
      this.rebuildDisplayedAgentMessages();
    }
  }

  private async dispatchTerminalMessage(
    text: string,
    uploaded: UploadedFileResult[],
    chips: ChatAttachmentChip[]
  ): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    // Build command/prompt text referencing uploaded files so CLI agents (Antigravity/Claude/Codex) can read them
    const fileRefs: string[] = [];
    for (let i = 0; i < uploaded.length; i++) {
      const f = uploaded[i];
      fileRefs.push(`@${f.hostPath}`);
    }
    let outbound = text;
    if (fileRefs.length > 0) {
      outbound = outbound.length > 0
        ? `${fileRefs.join(' ')} ${outbound}`
        : fileRefs.join(' ');
    }

    // Seal previous terminal output bubble and start a fresh conversational turn
    this.terminalActiveReplyId = '';
    this.terminalActiveRawChunks = '';
    this.terminalSeq += 1;

    const userMsg: NativeChatItem = {
      id: `term_user_${Date.now().toString(36)}_${this.terminalSeq}`,
      kind: 'user',
      text: text.length > 0 ? text : `已上传 ${chips.length} 个文件到桌面工作区`,
      timestamp: Date.now(),
      sequence: this.terminalSeq,
      sequenceIndex: 0,
      deliveryState: 'sent',
      attachments: chips
    };
    const next = this.messages.slice();
    next.push(userMsg);
    this.messages = next;
    this.scrollToBottom();

    const ok = await OrcaNativeService.sendTerminalInput(
      this.rpcClient,
      this.terminalHandle,
      this.deviceClientId,
      outbound,
      true,
      true
    );
    if (!ok) {
      throw new Error('terminal.send 失败');
    }
  }

  private async handleCancelTurn(): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    if (this.sessionKind === 'agent-chat') {
      const ok = await OrcaNativeService.cancelAgentTurn(this.rpcClient, this.sessionId, this.currentFence);
      this.showToast(ok ? '已发送停止指令' : '停止指令发送失败');
    } else {
      await this.sendTerminalQuickAction('ctrl-c');
    }
  }

  private async sendTerminalQuickAction(action: 'ctrl-c' | 'esc' | 'shift-tab' | 'enter' | 'refresh'): Promise<void> {
    if (!this.rpcClient || this.terminalHandle.length === 0) {
      return;
    }
    try {
      if (action === 'ctrl-c') {
        await OrcaNativeService.interruptTerminal(this.rpcClient, this.terminalHandle, this.deviceClientId);
        this.showToast('已发送 Ctrl+C');
      } else if (action === 'esc') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\x1b', false);
        this.showToast('已发送 Esc');
      } else if (action === 'shift-tab') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\x1b[Z', false);
        this.showToast('已发送 Shift+Tab');
      } else if (action === 'enter') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '', true);
      } else if (action === 'refresh') {
        const screen = await OrcaNativeService.readTerminalScreen(this.rpcClient, this.terminalHandle);
        if (screen.length > 0) {
          this.terminalRawText = TerminalTranscriptParser.stripAnsi(screen);
          const clean = TerminalTranscriptParser.cleanForConversation(screen);
          if (clean.length > 0) {
            this.terminalActiveReplyId = '';
            this.terminalActiveRawChunks = screen;
            this.flushTerminalOutputBubble();
          }
          this.showToast('已同步最新终端内容');
        }
      }
    } catch (e) {
      this.showToast(`操作失败：${(e as Error).message}`);
    }
  }

  private questionFieldKey(itemId: string, questionId: string): string {
    return `${itemId}::${questionId}`;
  }

  private getSelectedOptionIds(itemId: string, questionId: string): string[] {
    return this.questionSelectedOptions.get(this.questionFieldKey(itemId, questionId)) ?? [];
  }

  private isQuestionOptionSelected(itemId: string, questionId: string, optionId: string): boolean {
    return this.getSelectedOptionIds(itemId, questionId).includes(optionId);
  }

  private getQuestionOtherValue(itemId: string, questionId: string): string {
    return this.questionOtherText.get(this.questionFieldKey(itemId, questionId)) ?? '';
  }

  private isSingleTapQuestionCard(q: ChatQuestionPayload): boolean {
    return q.questions.length === 1 && !q.questions[0].multiSelect;
  }

  private handleQuestionOptionTap(q: ChatQuestionPayload, subQ: ChatQuestionItem, optId: string): void {
    if (this.respondingItemId.length > 0 || q.resolutionState !== 'pending') {
      return;
    }
    if (this.isSingleTapQuestionCard(q)) {
      const answers: ChatQuestionAnswerInput[] = [{
        questionId: subQ.id,
        optionIds: [optId]
      }];
      this.handleSubmitQuestionAnswers(q, answers);
      return;
    }

    const key = this.questionFieldKey(q.itemId, subQ.id);
    const current = this.getSelectedOptionIds(q.itemId, subQ.id);
    if (subQ.multiSelect) {
      if (current.includes(optId)) {
        this.questionSelectedOptions.set(key, current.filter((id: string) => id !== optId));
      } else {
        const next = current.slice();
        next.push(optId);
        this.questionSelectedOptions.set(key, next);
      }
    } else {
      this.questionSelectedOptions.set(key, [optId]);
      if ((this.questionOtherText.get(key) ?? '').length > 0) {
        this.questionOtherText.set(key, '');
      }
    }
    this.questionDraftRevision += 1;
  }

  private handleQuestionOtherChange(q: ChatQuestionPayload, subQ: ChatQuestionItem, val: string): void {
    const key = this.questionFieldKey(q.itemId, subQ.id);
    const prev = this.questionOtherText.get(key) ?? '';
    const wasNonEmpty = prev.trim().length > 0;
    const nowNonEmpty = val.trim().length > 0;
    this.questionOtherText.set(key, val);

    let clearedOption = false;
    if (!subQ.multiSelect && nowNonEmpty && this.getSelectedOptionIds(q.itemId, subQ.id).length > 0) {
      this.questionSelectedOptions.set(key, []);
      clearedOption = true;
    }
    // Only bump revision when validity/selection changes so TextInput never loses focus per keystroke
    if (wasNonEmpty !== nowNonEmpty || clearedOption) {
      this.questionDraftRevision += 1;
    }
  }

  private isSubQuestionAnswered(itemId: string, subQ: ChatQuestionItem): boolean {
    const selected = this.getSelectedOptionIds(itemId, subQ.id);
    const other = this.getQuestionOtherValue(itemId, subQ.id);
    const hasOther = subQ.freeTextQuestionId.length > 0 &&
      (subQ.allowEmptyFreeText ? other.length > 0 : other.trim().length > 0);
    return selected.length > 0 || hasOther;
  }

  private countAnsweredSubQuestions(q: ChatQuestionPayload): number {
    let count = 0;
    for (let i = 0; i < q.questions.length; i++) {
      if (this.isSubQuestionAnswered(q.itemId, q.questions[i])) {
        count += 1;
      }
    }
    return count;
  }

  private canSubmitQuestionDraft(q: ChatQuestionPayload): boolean {
    if (q.resolutionState !== 'pending' || q.questions.length === 0) {
      return false;
    }
    let answeredAny = false;
    for (let i = 0; i < q.questions.length; i++) {
      const subQ = q.questions[i];
      const answered = this.isSubQuestionAnswered(q.itemId, subQ);
      if (answered) {
        answeredAny = true;
      } else if (!subQ.skippable) {
        return false;
      }
    }
    return answeredAny;
  }

  private buildQuestionDraftAnswers(q: ChatQuestionPayload): ChatQuestionAnswerInput[] {
    const answers: ChatQuestionAnswerInput[] = [];
    for (let i = 0; i < q.questions.length; i++) {
      const subQ = q.questions[i];
      const selected = this.getSelectedOptionIds(q.itemId, subQ.id);
      const rawOther = this.getQuestionOtherValue(q.itemId, subQ.id);
      const trimmedOther = subQ.allowEmptyFreeText ? rawOther : rawOther.trim();
      const hasOther = subQ.freeTextQuestionId.length > 0 &&
        (subQ.allowEmptyFreeText ? rawOther.length > 0 : trimmedOther.length > 0);
      if (hasOther) {
        answers.push({
          questionId: subQ.id,
          optionIds: subQ.multiSelect ? selected.slice() : [],
          other: trimmedOther
        });
      } else {
        answers.push({
          questionId: subQ.id,
          optionIds: selected.slice()
        });
      }
    }
    return answers;
  }

  private clearQuestionDraft(itemId: string): void {
    const prefix = `${itemId}::`;
    const optKeys: string[] = [];
    this.questionSelectedOptions.forEach((_v: string[], k: string) => {
      if (k.startsWith(prefix)) {
        optKeys.push(k);
      }
    });
    for (let i = 0; i < optKeys.length; i++) {
      this.questionSelectedOptions.delete(optKeys[i]);
    }
    const textKeys: string[] = [];
    this.questionOtherText.forEach((_v: string, k: string) => {
      if (k.startsWith(prefix)) {
        textKeys.push(k);
      }
    });
    for (let i = 0; i < textKeys.length; i++) {
      this.questionOtherText.delete(textKeys[i]);
    }
  }

  private handleSubmitQuestionDraft(q: ChatQuestionPayload): void {
    if (!this.canSubmitQuestionDraft(q)) {
      this.showToast('请先完成所有必选问题');
      return;
    }
    const answers = this.buildQuestionDraftAnswers(q);
    this.handleSubmitQuestionAnswers(q, answers);
  }

  private async handleApprovalOption(itemId: string, revision: number, optionId: string): Promise<void> {
    if (!this.rpcClient || this.respondingItemId.length > 0) {
      return;
    }
    this.respondingItemId = itemId;
    try {
      let res = await OrcaNativeService.respondToApproval(
        this.rpcClient,
        this.sessionId,
        this.currentFence,
        itemId,
        revision,
        optionId
      );
      if (!res.ok && res.fence !== null && res.fence !== this.currentFence) {
        this.currentFence = res.fence;
        res = await OrcaNativeService.respondToApproval(
          this.rpcClient,
          this.sessionId,
          this.currentFence,
          itemId,
          revision,
          optionId
        );
      }
      if (res.ok && res.fence !== null) {
        this.currentFence = res.fence;
      }
      this.showToast(res.ok ? '已确认审批操作' : `审批提交失败：${res.errorMessage}`);
    } catch (e) {
      this.showToast(`审批失败：${(e as Error).message}`);
    } finally {
      this.respondingItemId = '';
    }
  }

  private async handleSubmitQuestionAnswers(
    q: ChatQuestionPayload,
    answers: ChatQuestionAnswerInput[]
  ): Promise<void> {
    if (!this.rpcClient || this.respondingItemId.length > 0) {
      return;
    }
    this.respondingItemId = q.itemId;
    try {
      let res = await OrcaNativeService.respondToQuestion(
        this.rpcClient,
        this.sessionId,
        this.currentFence,
        q.itemId,
        q.revision,
        answers,
        q.hasQuestionsGroup
      );
      if (!res.ok && res.fence !== null && res.fence !== this.currentFence) {
        this.currentFence = res.fence;
        res = await OrcaNativeService.respondToQuestion(
          this.rpcClient,
          this.sessionId,
          this.currentFence,
          q.itemId,
          q.revision,
          answers,
          q.hasQuestionsGroup
        );
      }
      if (res.ok) {
        if (res.fence !== null) {
          this.currentFence = res.fence;
        }
        this.clearQuestionDraft(q.itemId);
        this.questionDraftRevision += 1;
        this.showToast('已提交回答');
      } else {
        this.showToast(`回复失败：${res.errorMessage}`);
      }
    } catch (e) {
      this.showToast(`回复失败：${(e as Error).message}`);
    } finally {
      this.respondingItemId = '';
    }
  }

  private openFilePreview(url: string, label: string): void {
    const parsed = FilePreviewService.parseLink(url, label, this.worktreePath);
    if (!parsed.supported) {
      this.showToast('暂不支持预览该类型链接');
      return;
    }
    const routeParams: FilePreviewRouteParams = {
      hostId: this.hostId,
      worktreeSelector: this.worktreeSelector,
      worktreePath: this.worktreePath,
      sessionId: this.sessionId,
      url,
      label
    };
    router.pushUrl({
      url: 'pages/FilePreviewPage',
      params: routeParams
    }).catch((err: Error) => {
      this.showToast(`打开预览失败：${err.message}`);
    });
  }

  private formatMsgTime(ts: number): string {
    if (!ts || ts <= 0) {
      return '';
    }
    const d = new Date(ts);
    const hh = d.getHours().toString().padStart(2, '0');
    const mm = d.getMinutes().toString().padStart(2, '0');
    return `${hh}:${mm}`;
  }

  // ─── UI Builders ───────────────────────────────────────────────────────────

  @Builder
  private buildImagePreviews(images: ChatAttachmentChip[], alignEnd: boolean) {
    Flex({
      wrap: FlexWrap.Wrap,
      justifyContent: alignEnd ? FlexAlign.End : FlexAlign.Start
    }) {
      ForEach(images, (chip: ChatAttachmentChip, idx: number) => {
        if (chip.localUri.length > 0) {
          Image(chip.localUri.startsWith('/') ? `file://${chip.localUri}` : chip.localUri)
            .width(images.length === 1 ? 210 : 124)
            .height(images.length === 1 ? 220 : 124)
            .borderRadius(14)
            .objectFit(ImageFit.Cover)
            .backgroundColor(this.theme().cardBg)
            .border({ width: 1, color: this.theme().border })
            .margin({ left: alignEnd ? 6 : 0, right: alignEnd ? 0 : 6, bottom: 6 })
            .onClick(() => {
              this.fullScreenImageUri = chip.localUri.startsWith('/')
                ? `file://${chip.localUri}`
                : chip.localUri;
            })
        } else {
          Column({ space: 6 }) {
            LoadingProgress()
              .width(24)
              .height(24)
              .color(this.theme().accent)
            Text('加载图片中...')
              .fontSize(11)
              .fontColor(this.theme().textMuted)
          }
          .width(images.length === 1 ? 180 : 124)
          .height(images.length === 1 ? 150 : 124)
          .borderRadius(14)
          .backgroundColor(this.theme().cardBg)
          .border({ width: 1, color: this.theme().border })
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .margin({ left: alignEnd ? 6 : 0, right: alignEnd ? 0 : 6, bottom: 6 })
        }
      }, (chip: ChatAttachmentChip, idx: number) => `${chip.path}_${chip.localUri.length}_${idx}_${this.colorScheme}`)
    }
    .width('100%')
  }

  @Builder
  private buildFileChips(files: ChatAttachmentChip[], onDarkBlue: boolean) {
    Column({ space: 6 }) {
      ForEach(files, (chip: ChatAttachmentChip, idx: number) => {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.paperclip'))
            .fontSize(16)
            .fontColor([onDarkBlue ? '#E6F1FF' : this.theme().textMuted])

          Column({ space: 2 }) {
            Text(chip.name)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(onDarkBlue ? '#FFFFFF' : this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (chip.byteLength > 0) {
              Text(formatFileSize(chip.byteLength))
                .fontSize(10)
                .fontColor(onDarkBlue ? '#D0E4FF' : this.theme().textMuted)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .backgroundColor(onDarkBlue ? this.theme().userFileChipBg : this.theme().subCardBg)
        .borderRadius(10)
        .constraintSize({ maxWidth: 240 })
        .onClick(() => {
          if (chip.path.length > 0) {
            this.openFilePreview(chip.path, chip.name);
          }
        })
      }, (chip: ChatAttachmentChip, idx: number) => `${chip.name}_${idx}_${this.colorScheme}`)
    }
  }

  @Builder
  private buildActivityStepDetail(step: ChatActivityStep) {
    if (step.kind === 'reasoning') {
      if (step.reasoningText.length > 0) {
        Text(step.reasoningText)
          .fontSize(12)
          .fontColor(this.theme().textMuted)
          .lineHeight(19)
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .backgroundColor(this.theme().cardBg)
          .borderRadius(8)
          .wordBreak(WordBreak.BREAK_WORD)
          .copyOption(CopyOptions.LocalDevice)
      }
    } else {
      Column({ space: 6 }) {
        if (step.fullInput.length > 0) {
          Text(step.fullInput)
            .fontSize(11)
            .fontColor(this.theme().codeText)
            .fontFamily('monospace')
            .padding(8)
            .backgroundColor(this.theme().codeBlockBg)
            .borderRadius(8)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
            .copyOption(CopyOptions.LocalDevice)
        }
        if (step.fullOutput.length > 0) {
          Text(step.fullOutput)
            .fontSize(11)
            .fontColor(this.theme().textMuted)
            .fontFamily('monospace')
            .padding(8)
            .backgroundColor(this.theme().codeBlockBg)
            .borderRadius(8)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  private buildActivityGroupRow(item: NativeChatItem, group: ChatActivityGroupPayload) {
    Column({ space: 6 }) {
      // Compact Antigravity-style single-row summary bar (collapsed by default)
      Row({ space: 8 }) {
        if (this.isActivityGroupRunning(item, group)) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(this.theme().accent)
        } else if (group.failedCount > 0) {
          Circle({ width: 7, height: 7 })
            .fill('#F85149')
        } else {
          Text('✓')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().greenSoftText)
        }

        Text(this.activityGroupHeaderTitle(item, group))
          .fontSize(12)
          .fontWeight(this.isActivityGroupRunning(item, group) ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.isActivityGroupRunning(item, group) ? this.theme().textPrimary : this.theme().textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (group.failedCount > 0) {
          Text(`${group.failedCount} 失败`)
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().dangerSoftText)
            .backgroundColor(this.theme().dangerSoftBg)
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        } else if (group.steps.length > 1) {
          Text(`${group.steps.length} 步`)
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }

        if (this.canExpandActivityGroup(group)) {
          Text(this.isCardExpanded(item.id) ? '▴' : '▾')
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        if (this.canExpandActivityGroup(group)) {
          this.toggleCardExpanded(item.id);
        }
      })

      if (this.isCardExpanded(item.id) && this.canExpandActivityGroup(group)) {
        Row()
          .width('100%')
          .height(1)
          .backgroundColor(this.theme().divider)

        if (group.steps.length === 1) {
          // Single-step shortcut: reveal content directly on first tap
          this.buildActivityStepDetail(group.steps[0])
        } else {
          Column({ space: 2 }) {
            ForEach(group.steps, (step: ChatActivityStep) => {
              Column({ space: 4 }) {
                Row({ space: 7 }) {
                  Circle({ width: 6, height: 6 })
                    .fill(this.stepDotColor(step))

                  Text(step.actionLabel)
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(step.kind === 'reasoning' ? this.theme().textMuted : this.theme().textSecondary)

                  if (step.targetPreview.length > 0) {
                    if (step.kind === 'tool') {
                      Text(step.targetPreview)
                        .fontSize(11)
                        .fontColor(this.theme().textMuted)
                        .fontFamily('monospace')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                    } else {
                      Text(step.targetPreview)
                        .fontSize(11)
                        .fontColor(this.theme().textMuted)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                    }
                  } else {
                    Blank()
                  }

                  if (step.state === 'running') {
                    Text('执行中')
                      .fontSize(10)
                      .fontColor('#D29922')
                  } else if (step.state === 'failed') {
                    Text('失败')
                      .fontSize(10)
                      .fontColor(this.theme().dangerSoftText)
                  }

                  if (this.hasStepDetail(step)) {
                    Text(this.isCardExpanded(this.stepDetailKey(item.id, step.id)) ? '▾' : '▸')
                      .fontSize(11)
                      .fontColor(this.theme().textMuted)
                  }
                }
                .width('100%')
                .padding({ top: 5, bottom: 5, left: 2, right: 2 })
                .alignItems(VerticalAlign.Center)
                .onClick(() => {
                  if (this.hasStepDetail(step)) {
                    this.toggleCardExpanded(this.stepDetailKey(item.id, step.id));
                  }
                })

                if (this.isCardExpanded(this.stepDetailKey(item.id, step.id))) {
                  Column() {
                    this.buildActivityStepDetail(step)
                  }
                  .width('100%')
                  .padding({ left: 13, bottom: 4 })
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }, (step: ChatActivityStep, idx: number) => `${step.id}_${idx}_${step.state}_${step.fullOutput.length}_${this.isCardExpanded(this.stepDetailKey(item.id, step.id)) ? '1' : '0'}_${this.colorScheme}`)

            if (group.steps.length >= 6) {
              Row() {
                Text('收起执行过程 ▴')
                  .fontSize(11)
                  .fontColor(this.theme().textMuted)
                  .padding({ top: 6, bottom: 2 })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .onClick(() => {
                this.toggleCardExpanded(item.id);
              })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }
    }
    .width('94%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(this.theme().reasoningBg)
    .borderRadius(12)
    .border({ width: 1, color: this.theme().border })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildQuestionCard(q: ChatQuestionPayload) {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('Agent 提问')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().accentSoftText)
        if (q.questions.length > 1) {
          Text(`共 ${q.questions.length} 题`)
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }
        Blank()
        if (q.resolutionState === 'pending' && q.questions.length > 1) {
          Text(`已选 ${this.countAnsweredSubQuestions(q)}/${q.questions.length}`)
            .fontSize(11)
            .fontColor(this.theme().accentSoftText)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (q.resolutionState === 'pending') {
        Column({ space: 14 }) {
          ForEach(q.questions, (subQ: ChatQuestionItem, qIdx: number) => {
            Column({ space: 8 }) {
              Row({ space: 6 }) {
                Text(q.questions.length > 1 ? `${qIdx + 1}. ${subQ.question}` : subQ.question)
                  .fontSize(14)
                  .fontWeight(q.questions.length > 1 ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.theme().textPrimary)
                  .lineHeight(21)
                  .layoutWeight(1)
                  .wordBreak(WordBreak.BREAK_WORD)

                if (subQ.multiSelect) {
                  Text('多选')
                    .fontSize(10)
                    .fontColor(this.theme().accentSoftText)
                    .backgroundColor(this.theme().accentSoftBg)
                    .borderRadius(6)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                } else if (subQ.skippable) {
                  Text('可选')
                    .fontSize(10)
                    .fontColor(this.theme().textMuted)
                    .backgroundColor(this.theme().subCardBg)
                    .borderRadius(6)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)

              if (subQ.options.length > 0) {
                Column({ space: 8 }) {
                  ForEach(subQ.options, (opt: ChatPromptOption) => {
                    Row({ space: 10 }) {
                      Column({ space: 2 }) {
                        Text(opt.label)
                          .fontSize(13)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(this.theme().textPrimary)
                        if (opt.description.length > 0) {
                          Text(opt.description)
                            .fontSize(11)
                            .fontColor(this.theme().textMuted)
                        }
                      }
                      .layoutWeight(1)
                      .alignItems(HorizontalAlign.Start)

                      if (this.isQuestionOptionSelected(q.itemId, subQ.id, opt.id)) {
                        Text('✓')
                          .fontSize(14)
                          .fontWeight(FontWeight.Bold)
                          .fontColor(this.theme().accent)
                      }
                    }
                    .width('100%')
                    .padding(10)
                    .backgroundColor(
                      this.isQuestionOptionSelected(q.itemId, subQ.id, opt.id)
                        ? this.theme().accentSoftBg
                        : this.theme().questionOptionBg
                    )
                    .borderRadius(10)
                    .border({
                      width: this.isQuestionOptionSelected(q.itemId, subQ.id, opt.id) ? 1.5 : 1,
                      color: this.isQuestionOptionSelected(q.itemId, subQ.id, opt.id)
                        ? this.theme().accent
                        : this.theme().questionOptionBorder
                    })
                    .alignItems(VerticalAlign.Center)
                    .onClick(() => {
                      this.handleQuestionOptionTap(q, subQ, opt.id);
                    })
                  }, (opt: ChatPromptOption) => `${subQ.id}_${opt.id}_${this.isQuestionOptionSelected(q.itemId, subQ.id, opt.id) ? '1' : '0'}_${this.colorScheme}`)
                }
                .width('100%')
              }

              if (subQ.freeTextQuestionId.length > 0) {
                Row({ space: 8 }) {
                  TextInput({
                    placeholder: subQ.options.length > 0 ? '其他自定义回答（可选）...' : '请输入你的回答...',
                    text: this.getQuestionOtherValue(q.itemId, subQ.id)
                  })
                    .fontSize(13)
                    .fontColor(this.theme().textPrimary)
                    .placeholderColor(this.theme().textMuted)
                    .backgroundColor(this.theme().questionOptionBg)
                    .borderRadius(10)
                    .border({ width: 1, color: this.theme().questionOptionBorder })
                    .height(38)
                    .padding({ left: 10, right: 10 })
                    .layoutWeight(1)
                    .onChange((val: string) => {
                      this.handleQuestionOtherChange(q, subQ, val);
                    })

                  if (this.isSingleTapQuestionCard(q)) {
                    Button(this.respondingItemId === q.itemId ? '...' : '发送')
                      .fontSize(12)
                      .fontColor('#FFFFFF')
                      .backgroundColor(
                        this.canSubmitQuestionDraft(q) && this.respondingItemId.length === 0
                          ? this.theme().accent
                          : (this.theme().isDark ? '#253041' : '#B8C4D4')
                      )
                      .borderRadius(10)
                      .height(38)
                      .padding({ left: 14, right: 14 })
                      .enabled(this.canSubmitQuestionDraft(q) && this.respondingItemId.length === 0)
                      .onClick(() => {
                        this.handleSubmitQuestionDraft(q);
                      })
                  }
                }
                .width('100%')
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (subQ: ChatQuestionItem, qIdx: number) => `${q.itemId}_${subQ.id}_${qIdx}_${this.questionDraftRevision}_${this.colorScheme}`)
        }
        .width('100%')

        if (!this.isSingleTapQuestionCard(q)) {
          Button(
            this.respondingItemId === q.itemId
              ? '正在提交...'
              : (q.questions.length > 1
                ? `提交回答 (${this.countAnsweredSubQuestions(q)}/${q.questions.length})`
                : '提交回答')
          )
            .width('100%')
            .height(38)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(
              this.canSubmitQuestionDraft(q) && this.respondingItemId.length === 0
                ? this.theme().accent
                : (this.theme().isDark ? '#253041' : '#B8C4D4')
            )
            .borderRadius(10)
            .enabled(this.canSubmitQuestionDraft(q) && this.respondingItemId.length === 0)
            .onClick(() => {
              this.handleSubmitQuestionDraft(q);
            })
        }
      } else {
        Column({ space: 4 }) {
          Text(q.question)
            .fontSize(13)
            .fontColor(this.theme().textSecondary)
            .lineHeight(20)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
          Text(q.resolutionState === 'resolved' ? '✓ 已回答' : '已取消')
            .fontSize(12)
            .fontColor(this.theme().greenSoftText)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('94%')
    .padding(14)
    .backgroundColor(this.theme().questionCardBg)
    .borderRadius(14)
    .border({ width: 1, color: this.theme().questionCardBorder })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildChatItemRow(item: NativeChatItem) {
    if (item.kind === 'activity-group' && item.activityGroup) {
      this.buildActivityGroupRow(item, item.activityGroup)
    } else if (item.kind === 'user') {
      // WorkBuddy-style right-aligned user turn: crisp rounded image preview(s) above compact text bubble
      Column({ space: 6 }) {
        if (this.getImageAttachments(item.attachments).length > 0) {
          this.buildImagePreviews(this.getImageAttachments(item.attachments), true)
        }

        if (this.getFileAttachments(item.attachments).length > 0 || item.text.length > 0) {
          Row() {
            Column({ space: 6 }) {
              if (this.getFileAttachments(item.attachments).length > 0) {
                this.buildFileChips(this.getFileAttachments(item.attachments), true)
              }
              if (item.text.length > 0) {
                Text(item.text)
                  .fontSize(15)
                  .fontColor(this.theme().userBubbleText)
                  .lineHeight(22)
                  .wordBreak(WordBreak.BREAK_WORD)
                  .copyOption(CopyOptions.LocalDevice)
              }
              Row({ space: 6 }) {
                if (item.deliveryState === 'pending') {
                  Text('发送中...')
                    .fontSize(10)
                    .fontColor(this.theme().userBubbleSubText)
                } else if (item.deliveryState === 'queued') {
                  Text('排队中')
                    .fontSize(10)
                    .fontColor('#FFD580')
                }
                Text(this.formatMsgTime(item.timestamp))
                  .fontSize(10)
                  .fontColor(this.theme().userBubbleSubText)
              }
              .alignSelf(ItemAlign.End)
            }
            .constraintSize({ maxWidth: '84%' })
            .padding({ left: 14, right: 14, top: 10, bottom: 8 })
            .backgroundColor(this.theme().userBubbleBg)
            .borderRadius({ topLeft: 16, topRight: 4, bottomLeft: 16, bottomRight: 16 })
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
        } else {
          // Image-only user message timestamp
          Row({ space: 6 }) {
            if (item.deliveryState === 'pending') {
              Text('发送中...')
                .fontSize(10)
                .fontColor(this.theme().textMuted)
            } else if (item.deliveryState === 'queued') {
              Text('排队中')
                .fontSize(10)
                .fontColor('#D29922')
            }
            Text(this.formatMsgTime(item.timestamp))
              .fontSize(10)
              .fontColor(this.theme().textMuted)
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.End)
    } else if (item.kind === 'assistant') {
      // Left-aligned assistant bubble with explicit width('94%') and native Markdown rendering
      Row() {
        Column({ space: 8 }) {
          if (this.getImageAttachments(item.attachments).length > 0) {
            this.buildImagePreviews(this.getImageAttachments(item.attachments), false)
          }
          if (this.getFileAttachments(item.attachments).length > 0) {
            this.buildFileChips(this.getFileAttachments(item.attachments), false)
          }
          if (item.text.length > 0) {
            MarkdownView({
              content: item.text,
              baseFontSize: 15,
              onLinkClick: (url: string, label: string) => {
                this.openFilePreview(url, label);
              }
            })
          }
          Row({ space: 10 }) {
            Text(this.formatMsgTime(item.timestamp))
              .fontSize(10)
              .fontColor(this.theme().textMuted)
            Blank()
            Text('复制')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
              .onClick(() => {
                this.copyText(item.text);
              })
          }
          .width('100%')
          .margin({ top: 2 })
        }
        .width('94%')
        .padding({ left: 14, right: 14, top: 12, bottom: 10 })
        .backgroundColor(this.theme().assistantBubbleBg)
        .borderRadius({ topLeft: 4, topRight: 16, bottomLeft: 16, bottomRight: 16 })
        .border({ width: 1, color: this.theme().assistantBubbleBorder })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .justifyContent(FlexAlign.Start)
    } else if (item.kind === 'reasoning') {
      // Collapsible reasoning block
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(this.isCardExpanded(item.id) ? '▾ 思考过程' : '▸ 思考过程（点击展开）')
            .fontSize(12)
            .fontColor(this.theme().textMuted)
            .layoutWeight(1)
        }
        .width('100%')
        .onClick(() => {
          this.toggleCardExpanded(item.id);
        })

        if (this.isCardExpanded(item.id)) {
          Text(item.text)
            .fontSize(13)
            .fontColor(this.theme().textMuted)
            .lineHeight(20)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('94%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor(this.theme().reasoningBg)
      .borderRadius(12)
      .border({ width: 1, color: this.theme().border })
      .alignItems(HorizontalAlign.Start)
    } else if (item.kind === 'tool' && item.toolCall) {
      // Compact expandable tool call card
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Circle({ width: 7, height: 7 })
            .fill(
              item.toolCall.state === 'running'
                ? '#D29922'
                : (item.toolCall.state === 'failed' ? '#F85149' : '#3FB950')
            )
          Text(`工具 · ${item.toolCall.name}`)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(
            item.toolCall.state === 'running'
              ? '执行中'
              : (item.toolCall.state === 'failed' ? '失败' : '完成')
          )
            .fontSize(11)
            .fontColor(
              item.toolCall.state === 'running'
                ? '#D29922'
                : (item.toolCall.state === 'failed' ? this.theme().dangerSoftText : this.theme().greenSoftText)
            )
          Text(this.isCardExpanded(item.id) ? '▴' : '▾')
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .onClick(() => {
          this.toggleCardExpanded(item.id);
        })

        if (!this.isCardExpanded(item.id) && item.toolCall.inputSummary.length > 0) {
          Text(item.toolCall.inputSummary)
            .fontSize(11)
            .fontColor(this.theme().textMuted)
            .fontFamily('monospace')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }

        if (this.isCardExpanded(item.id)) {
          if (item.toolCall.inputSummary.length > 0) {
            Text(item.toolCall.inputSummary)
              .fontSize(11)
              .fontColor(this.theme().codeText)
              .fontFamily('monospace')
              .padding(8)
              .backgroundColor(this.theme().codeBlockBg)
              .borderRadius(8)
              .width('100%')
              .wordBreak(WordBreak.BREAK_WORD)
          }
          if (item.toolCall.outputSummary.length > 0) {
            Text(item.toolCall.outputSummary)
              .fontSize(11)
              .fontColor(this.theme().textMuted)
              .fontFamily('monospace')
              .padding(8)
              .backgroundColor(this.theme().codeBlockBg)
              .borderRadius(8)
              .width('100%')
              .wordBreak(WordBreak.BREAK_WORD)
          }
        }
      }
      .width('94%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor(this.theme().cardBg)
      .borderRadius(12)
      .border({ width: 1, color: this.theme().border })
      .alignItems(HorizontalAlign.Start)
    } else if (item.kind === 'diff' && item.diff) {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text('📝')
            .fontSize(13)
          Text(`文件变更 · ${item.diff.path}`)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().accentSoftText)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.isCardExpanded(item.id) ? '收起' : '查看')
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .onClick(() => {
          this.toggleCardExpanded(item.id);
        })

        if (this.isCardExpanded(item.id) && item.diff.patchHead.length > 0) {
          Text(item.diff.patchHead)
            .fontSize(11)
            .fontColor(this.theme().codeText)
            .fontFamily('monospace')
            .padding(8)
            .backgroundColor(this.theme().codeBlockBg)
            .borderRadius(8)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
        }
      }
      .width('94%')
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .backgroundColor(this.theme().questionCardBg)
      .borderRadius(12)
      .border({ width: 1, color: this.theme().questionCardBorder })
      .alignItems(HorizontalAlign.Start)
    } else if (item.kind === 'approval' && item.approval) {
      // Interactive Approval Card
      Column({ space: 10 }) {
        Row({ space: 6 }) {
          Circle({ width: 8, height: 8 })
            .fill(item.approval.resolutionState === 'pending' ? '#D29922' : '#3FB950')
          Text(item.approval.title)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .layoutWeight(1)
        }
        .width('100%')

        if (item.approval.detail.length > 0) {
          Text(item.approval.detail)
            .fontSize(12)
            .fontColor(this.theme().codeText)
            .fontFamily('monospace')
            .padding(8)
            .backgroundColor(this.theme().codeBlockBg)
            .borderRadius(8)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
        }

        if (item.approval.resolutionState === 'pending') {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(item.approval.options, (opt: ChatPromptOption) => {
              Button(opt.label)
                .fontSize(13)
                .fontColor(opt.intent.startsWith('reject') ? this.theme().dangerSoftText : '#FFFFFF')
                .backgroundColor(opt.intent.startsWith('reject') ? this.theme().dangerSoftBg : '#238636')
                .borderRadius(10)
                .height(34)
                .padding({ left: 14, right: 14 })
                .margin({ right: 8, bottom: 8 })
                .enabled(this.respondingItemId.length === 0)
                .onClick(() => {
                  if (item.approval) {
                    this.handleApprovalOption(item.approval.itemId, item.approval.revision, opt.id);
                  }
                })
            }, (opt: ChatPromptOption) => opt.id)
          }
          .width('100%')
        } else {
          Text(item.approval.resolutionState === 'resolved' ? '✓ 已确认处理' : '已取消')
            .fontSize(12)
            .fontColor(this.theme().greenSoftText)
        }
      }
      .width('94%')
      .padding(14)
      .backgroundColor(this.theme().warningCardBg)
      .borderRadius(14)
      .border({ width: 1, color: this.theme().warningCardBorder })
      .alignItems(HorizontalAlign.Start)
    } else if (item.kind === 'question' && item.question) {
      // Interactive Question Card (single-question, multi-question, multi-select, free-text)
      this.buildQuestionCard(item.question)
    } else if (item.text.includes('\n') || item.text.length > 100) {
      // Long or multi-line system/tool fallback output: compact collapsible left-aligned card
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Circle({ width: 7, height: 7 })
            .fill('#3FB950')
          Text('输出详情')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().textPrimary)
            .layoutWeight(1)
          Text(this.isCardExpanded(item.id) ? '收起 ▴' : '展开 ▾')
            .fontSize(11)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .onClick(() => {
          this.toggleCardExpanded(item.id);
        })

        if (this.isCardExpanded(item.id)) {
          Text(item.text)
            .fontSize(11)
            .fontColor(this.theme().textMuted)
            .fontFamily('monospace')
            .padding(8)
            .backgroundColor(this.theme().codeBlockBg)
            .borderRadius(8)
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('94%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor(this.theme().cardBg)
      .borderRadius(12)
      .border({ width: 1, color: this.theme().border })
      .alignItems(HorizontalAlign.Start)
    } else {
      // Short single-line system status pill
      Row() {
        Text(item.text)
          .fontSize(12)
          .fontColor(this.theme().textMuted)
          .textAlign(TextAlign.Center)
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
          .backgroundColor(this.theme().cardBg)
          .borderRadius(10)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
  }

  @Builder
  private buildQuickChip(label: string, action: 'ctrl-c' | 'esc' | 'shift-tab' | 'enter' | 'refresh') {
    Text(label)
      .fontSize(12)
      .fontColor(action === 'ctrl-c' ? this.theme().dangerSoftText : this.theme().textSecondary)
      .backgroundColor(action === 'ctrl-c' ? this.theme().dangerSoftBg : this.theme().cardBg)
      .borderRadius(14)
      .border({ width: 1, color: this.theme().border })
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .onClick(() => {
        this.sendTerminalQuickAction(action);
      })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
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
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          Row({ space: 6 }) {
            Circle({ width: 6, height: 6 })
              .fill(
                this.connectionState !== 'connected'
                  ? '#F85149'
                  : (this.isWorking ? '#3FB950' : '#58A6FF')
              )
            Text(
              this.connectionState !== 'connected'
                ? '连接断开 · 重连中'
                : (this.isWorking ? 'Agent 思考中...' : (this.subtitle || '已连接'))
            )
              .fontSize(11)
              .fontColor(this.theme().textMuted)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.sessionKind === 'terminal') {
          Button(this.terminalRawMode ? '对话' : '终端')
            .fontSize(12)
            .fontColor(this.theme().purpleSoftText)
            .backgroundColor(this.theme().purpleSoftBg)
            .borderRadius(9)
            .height(30)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              this.terminalRawMode = !this.terminalRawMode;
              this.scrollToBottom();
            })
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 8, bottom: 10 })
      .backgroundColor(this.theme().headerBg)
      .border({ width: { bottom: 1 }, color: this.theme().divider })

      // Body: Loading / Error / Conversation Stream / Raw Terminal View
      if (this.phase === 'loading') {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(34)
            .height(34)
            .color(this.theme().accent)
          Text('正在同步会话内容...')
            .fontSize(14)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.phase === 'error') {
        Column({ space: 12 }) {
          Text('无法加载会话')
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
          Button('重试')
            .height(40)
            .fontSize(14)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .borderRadius(10)
            .padding({ left: 24, right: 24 })
            .onClick(() => {
              this.initSession();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.sessionKind === 'terminal' && this.terminalRawMode) {
        // Native Monospace Terminal Stream View
        Scroll(this.rawScroller) {
          Text(this.terminalRawText.length > 0 ? this.terminalRawText : '等待终端输出...')
            .fontSize(12)
            .fontColor(this.theme().consoleText)
            .fontFamily('monospace')
            .lineHeight(18)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .padding(14)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.theme().consoleBg)
      } else {
        // Native Conversational Message Stream
        List({ space: 12, scroller: this.listScroller }) {
          if (this.sessionKind === 'agent-chat' && this.hasOlder) {
            ListItem() {
              Row() {
                Button(this.loadingOlder ? '正在加载...' : '加载更早消息')
                  .fontSize(12)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(14)
                  .height(30)
                  .padding({ left: 14, right: 14 })
                  .enabled(!this.loadingOlder)
                  .onClick(() => {
                    this.loadOlderMessages();
                  })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
            }
          }

          if (this.messages.length === 0) {
            ListItem() {
              Column({ space: 8 }) {
                Text(this.sessionKind === 'agent-chat' ? '开始一段新对话' : '终端已就绪')
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().textSecondary)
                Text('在下方输入消息，或点击「+」选择手机里的图片与文件直接发送给桌面端 Agent。')
                  .fontSize(13)
                  .fontColor(this.theme().textMuted)
                  .textAlign(TextAlign.Center)
                  .lineHeight(20)
                  .padding({ left: 28, right: 28 })
              }
              .width('100%')
              .padding({ top: 80, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          }

          ForEach(this.messages, (item: NativeChatItem) => {
            ListItem() {
              this.buildChatItemRow(item)
            }
          }, (item: NativeChatItem) => this.chatItemRenderKey(item))

          if (this.isWorking && !this.isLastItemActiveActivityGroup()) {
            ListItem() {
              Row({ space: 8 }) {
                LoadingProgress()
                  .width(16)
                  .height(16)
                  .color(this.theme().accent)
                Text('Agent 正在生成回复...')
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
              }
              .padding({ left: 12, right: 14, top: 8, bottom: 8 })
              .backgroundColor(this.theme().cardBg)
              .borderRadius(14)
              .border({ width: 1, color: this.theme().border })
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12, top: 12, bottom: 12 })
        .onClick(() => {
          if (this.showAttachMenu) {
            this.showAttachMenu = false;
          }
        })
      }

      // Terminal quick-action pills
      if (this.phase === 'ready' && this.sessionKind === 'terminal') {
        Scroll() {
          Row({ space: 8 }) {
            this.buildQuickChip('中止 Ctrl+C', 'ctrl-c')
            this.buildQuickChip('Esc', 'esc')
            this.buildQuickChip('切模式 Shift+Tab', 'shift-tab')
            this.buildQuickChip('回车', 'enter')
            this.buildQuickChip('刷新屏幕', 'refresh')
          }
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .backgroundColor(this.theme().headerBg)
        .border({ width: { top: 1 }, color: this.theme().divider })
      }

      // Pending Attachments Tray
      if (this.pendingAttachments.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.pendingAttachments, (att: PendingLocalAttachment) => {
              Row({ space: 8 }) {
                if (att.isImage) {
                  Image(att.uri.startsWith('/') ? `file://${att.uri}` : att.uri)
                    .width(36)
                    .height(36)
                    .borderRadius(6)
                    .objectFit(ImageFit.Cover)
                } else {
                  Text('📄')
                    .fontSize(20)
                }

                Column({ space: 2 }) {
                  Text(att.name)
                    .fontSize(12)
                    .fontColor(this.theme().textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 130 })

                  if (att.uploading) {
                    Text(`上传中 ${att.progress}%`)
                      .fontSize(10)
                      .fontColor(this.theme().accentSoftText)
                  } else {
                    Text(formatFileSize(att.byteLength))
                      .fontSize(10)
                      .fontColor(this.theme().textMuted)
                  }
                }
                .alignItems(HorizontalAlign.Start)

                if (!this.isSending) {
                  Text('✕')
                    .fontSize(13)
                    .fontColor(this.theme().textMuted)
                    .padding({ left: 4, right: 2 })
                    .onClick(() => {
                      this.removePendingAttachment(att.id);
                    })
                }
              }
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .backgroundColor(this.theme().subCardBg)
              .borderRadius(10)
              .border({ width: 1, color: this.theme().border })
            }, (att: PendingLocalAttachment) => `${att.id}_${att.progress}_${att.uploading}_${this.colorScheme}`)
          }
          .padding({ left: 12, right: 12, top: 8, bottom: 4 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .backgroundColor(this.theme().headerBg)
      }

      // Upload / Send Progress Status Strip
      if (this.sendStatusHint.length > 0) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(this.theme().accent)
          Text(this.sendStatusHint)
            .fontSize(12)
            .fontColor(this.theme().accentSoftText)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 4, bottom: 4 })
        .backgroundColor(this.theme().headerBg)
      }

      // Bottom Native Composer Bar
      Row({ space: 8 }) {
        Button('+')
          .fontSize(22)
          .fontColor(this.theme().textPrimary)
          .backgroundColor(this.theme().buttonSecondaryBg)
          .borderRadius(20)
          .width(40)
          .height(40)
          .padding(0)
          .enabled(!this.isSending && this.phase === 'ready')
          .onClick(() => {
            this.showAttachMenu = true;
          })

        TextArea({
          placeholder: this.sessionKind === 'terminal' ? '输入指令或消息发送给终端...' : '发消息给 Agent...',
          text: this.inputText
        })
          .placeholderColor(this.theme().textMuted)
          .fontColor(this.theme().textPrimary)
          .fontSize(15)
          .backgroundColor(this.theme().inputBg)
          .borderRadius(18)
          .border({ width: 1, color: this.theme().border })
          .padding({ left: 14, right: 14, top: 9, bottom: 9 })
          .constraintSize({ minHeight: 40, maxHeight: 112 })
          .layoutWeight(1)
          .onChange((val: string) => {
            this.inputText = val;
          })

        if (
          this.sessionKind === 'agent-chat' &&
          this.isWorking &&
          this.inputText.trim().length === 0 &&
          this.pendingAttachments.length === 0
        ) {
          Button('停止')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor('#DA3633')
            .borderRadius(18)
            .height(40)
            .padding({ left: 16, right: 16 })
            .onClick(() => {
              this.handleCancelTurn();
            })
        } else {
          Button(this.isSending ? '...' : '发送')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(
              (this.inputText.trim().length > 0 || this.pendingAttachments.length > 0) && !this.isSending
                ? this.theme().accent
                : (this.theme().isDark ? '#253041' : '#B8C4D4')
            )
            .borderRadius(18)
            .height(40)
            .padding({ left: 16, right: 16 })
            .enabled(
              this.phase === 'ready' &&
              !this.isSending &&
              (this.inputText.trim().length > 0 || this.pendingAttachments.length > 0)
            )
            .onClick(() => {
              this.handleSend();
            })
        }
      }
      .width('100%')
      .padding({
        left: 10,
        right: 10,
        top: 8,
        bottom: this.keyboardVisible ? 10 : Math.max(12, this.navBarHeightVp)
      })
      .backgroundColor(this.theme().headerBg)
      .border({ width: { top: 1 }, color: this.theme().divider })
      .alignItems(VerticalAlign.Bottom)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.theme().pageBg)

      // WorkBuddy-style Floating Bottom Attachment Sheet (拍照 / 照片视频 / 添加文件)
      if (this.showAttachMenu) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.theme().scrimBg)
            .onClick(() => {
              this.showAttachMenu = false;
            })

          Column() {
            Row({ space: 12 }) {
              // 1. 拍照
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.camera'))
                  .fontSize(28)
                  .fontColor([this.theme().textPrimary])
                Text('拍照')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().textPrimary)
              }
              .layoutWeight(1)
              .height(104)
              .backgroundColor(this.theme().sheetTileBg)
              .borderRadius(18)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                this.handleTakePhoto();
              })

              // 2. 照片 / 视频
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.picture'))
                  .fontSize(28)
                  .fontColor([this.theme().textPrimary])
                Text('照片 / 视频')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().textPrimary)
              }
              .layoutWeight(1)
              .height(104)
              .backgroundColor(this.theme().sheetTileBg)
              .borderRadius(18)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                this.handlePickMedia();
              })

              // 3. 添加文件
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.paperclip'))
                  .fontSize(28)
                  .fontColor([this.theme().textPrimary])
                Text('添加文件')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().textPrimary)
              }
              .layoutWeight(1)
              .height(104)
              .backgroundColor(this.theme().sheetTileBg)
              .borderRadius(18)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                this.handlePickDocuments();
              })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 20, bottom: Math.max(28, this.navBarHeightVp + 12) })
          .backgroundColor(this.theme().sheetBg)
          .borderRadius({ topLeft: 24, topRight: 24 })
        }
        .width('100%')
        .height('100%')
      }

      // Full-screen Image Preview Lightbox
      if (this.fullScreenImageUri.length > 0) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Image(this.fullScreenImageUri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .backgroundColor('#F0000000')
            .onClick(() => {
              this.fullScreenImageUri = '';
            })

          Button('✕')
            .fontSize(18)
            .fontColor('#FFFFFF')
            .backgroundColor('#66000000')
            .borderRadius(18)
            .width(36)
            .height(36)
            .padding(0)
            .margin({ top: this.statusBarHeightVp + 12, right: 16 })
            .onClick(() => {
              this.fullScreenImageUri = '';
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
