import { curves, KeyboardAvoidMode, LengthMetrics, promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { motion } from '@kit.MultimodalAwarenessKit';
import { HostStore, PairedHostRecord } from '../storage/HostStore';
import { V2_DEFAULT_GROUP_ID, V2_DEFAULT_GROUP_NAME, V2DrawerStore, V2HiddenSession } from '../storage/V2DrawerStore';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from '../transport/rpc/OrcaRpcClient';
import { isProxyConfigUsable, ProxyError } from '../transport/proxy/ProxyConfig';
import { ProxyRoutingPolicy } from '../transport/proxy/ProxyRoutingPolicy';
import {
  AgentEffortOption,
  AgentModelOption,
  AgentSessionCursor,
  AgentSessionOptionsSnapshot,
  AgentSessionSnapshotResult,
  AsyncAgentQuestion,
  AsyncAgentQuestionCall,
  BotItemRouteParams,
  ChatActivityGroupPayload,
  ChatActivityStep,
  ChatAttachmentChip,
  ChatPromptOption,
  ChatQuestionAnswerInput,
  ChatQuestionItem,
  ChatQuestionPayload,
  FilePreviewRouteParams,
  HostAgentOption,
  NativeChatItem,
  NativeChatRouteParams,
  NativeSessionSummary,
  NativeWorkspaceGroup,
  NativeWorktreeInfo,
  PairedHostChatRoute,
  PendingLocalAttachment
} from '../services/OrcaModels';
import { ChatActivityGrouper } from '../services/ChatActivityGrouper';
import { FilePreviewService, ParsedFileLink } from '../services/FilePreviewService';
import { DocumentTransferService } from '../services/DocumentTransferService';
import { VideoDownloadToken, VideoTransferService } from '../services/VideoTransferService';
import { LocalNotificationService } from '../services/LocalNotificationService';
import {
  AgentSendReceipt, AgentStatusUpdate, AgentTargetSelection, createClientOperationId, OrcaNativeService, SendAgentResult
} from '../services/OrcaNativeService';
import { V2DrawerGroup, V2HiddenDrawerItem, V2WorkspaceHelper } from '../services/V2WorkspaceHelper';
import { VoiceInputService } from '../services/VoiceInputService';
import { FileTransferService, UploadedFileResult, formatFileSize } from '../services/FileTransferService';
import { ImagePreviewCache } from '../services/ImagePreviewCache';
import { InlineVisualCache } from '../services/InlineVisualCache';
import { TerminalTextSegment, TerminalTranscriptParser } from '../services/TerminalTranscriptParser';
import { MarkdownParser } from '../components/MarkdownParser';
import { LiveAssistantMarkdown, LiveAssistantTextState } from '../components/LiveAssistantMarkdown';
import { DocumentFileActions } from '../components/DocumentFileActions';
import { DocumentFileCard } from '../components/DocumentFileCard';
import { VideoFileActions } from '../components/VideoFileActions';
import { V2AddProjectSheet } from '../components/V2AddProjectSheet';
import { V2HiddenItemsSheet } from '../components/V2HiddenItemsSheet';
import { V2BotReviewCards } from '../components/V2BotReviewCards';
import { OrcaBot, OrcaBotsCatalog, OrcaBotsService } from '../services/OrcaBotsService';
import { OrcaBotItemService } from '../services/OrcaBotItemService';
import { HOrcaAction, HOrcaHero } from '../components/HOrcaControls';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

interface CachedWorkspaceSnapshot {
  groups: NativeWorkspaceGroup[];
  worktrees: NativeWorktreeInfo[];
  totalSessions: number;
}

interface OutboundSendJob {
  optimisticId: string;
  text: string;
  attachments: PendingLocalAttachment[];
  initialChips: ChatAttachmentChip[];
  sessionKind: 'agent-chat' | 'terminal';
  generation: number;
}

interface DraftSessionPreset {
  agentId: string;
  options: AgentSessionOptionsSnapshot;
  modelExplicitlySelected: boolean;
  effortExplicitlySelected: boolean;
}

interface AsyncQuestionDraft {
  id: string;
  choice: string;
  text: string;
}

@Entry
@Component
struct NativeChatPage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @StorageProp('keyboardVisible') keyboardVisible: boolean = false;
  @StorageLink('pendingNotificationChatJson') @Watch('onPendingNotifyChat') pendingNotificationChatJson: string = '';
  @StorageLink('v2PendingHostId') @Watch('onPendingHostIdChange') v2PendingHostId: string = '';
  @StorageLink('pendingPairUri') @Watch('onPendingPairUri') pendingPairUri: string = '';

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
  @State activeSessionKey: string = '';

  @State phase: 'loading' | 'ready' | 'error' = 'loading';
  @State chatListAtEnd: boolean = true;
  @State bottomDockHeightVp: number = 124;
  @State errorMessage: string = '';
  @State connectionState: string = 'connected';
  @State isWorking: boolean = false;
  @State hasOlder: boolean = false;
  @State loadingOlder: boolean = false;
  @State messages: NativeChatItem[] = [];
  @State expandedCardIds: string[] = [];

  // V2 Home & Drawer state
  @State v2HomeState: 'chat' | 'empty-hosts' | 'host-loading' | 'host-offline' | 'no-sessions' = 'host-loading';
  @State v2Hosts: PairedHostRecord[] = [];
  @State v2HostName: string = '未选择主机';
  @State v2ActivePath: string = 'lan';
  @State v2ViaProxy: boolean = false;
  @State v2EndpointScope: 'private' | 'public' = 'private';
  @State v2HostStageText: string = '正在建立加密连接...';
  @State v2HostErrorMessage: string = '';
  @State v2LastConnectErrorCode: string = '';
  private lastConsumedProxyHomeNonce: number = 0;
  @State v2IsRefreshingHost: boolean = false;
  @State v2RecentSessions: NativeSessionSummary[] = [];
  @State v2DrawerGroups: V2DrawerGroup[] = [];
  @State v2HiddenGroups: V2HiddenDrawerItem[] = [];
  @State v2HiddenSessions: V2HiddenDrawerItem[] = [];
  @State v2SelectableGroups: V2DrawerGroup[] = [];
  @State v2RecentExpanded: boolean = true;
  @State v2GroupsExpanded: boolean = true;
  @State v2ShowMoreRecent: boolean = false;
  @State v2PinnedRevision: number = 0;

  // V2 Blank Draft state
  @State isDraftSession: boolean = false;
  @State draftGroupId: string = V2_DEFAULT_GROUP_ID;
  @State draftAgent: string = 'antigravity';
  @State pendingSwitchAgent: string = '';
  @State availableHostAgents: HostAgentOption[] = [];
  @State defaultHostAgentId: string = 'antigravity';
  @State loadingHostAgents: boolean = false;
  private sessionCommittedAgent: string = '';
  private draftModelExplicitlySelected: boolean = false;
  private draftEffortExplicitlySelected: boolean = false;
  private modelOptionsRequest: number = 0;

  // V2 Drawer, Sheets & Modals state
  @State showDrawer: boolean = false;
  @State drawerMounted: boolean = false;
  @State drawerProgress: number = 0;
  @State drawerOnRight: boolean = false;
  @State headerOnRight: boolean = false;
  @State headerSwapDip: boolean = false;
  @State rootWidthVp: number = 390;
  @State showTaskSettingsSheet: boolean = false;
  @State taskSheetView: 'main' | 'host' | 'group' | 'agent' | 'create-group' = 'main';
  @State showNewSessionSheet: boolean = false;
  @State newSessionSheetView: 'main' | 'group' | 'agent' | 'model' | 'effort' = 'main';
  @State newSessionGroupId: string = V2_DEFAULT_GROUP_ID;
  @State newSessionAgents: HostAgentOption[] = [];
  @State newSessionAgentId: string = '';
  @State newSessionModels: AgentModelOption[] = [];
  @State newSessionModelId: string = '';
  @State newSessionModelLabel: string = '';
  @State newSessionEfforts: AgentEffortOption[] = [];
  @State newSessionEffort: string = '';
  @State newSessionEffortKey: string = 'effort';
  @State newSessionLoadState: 'loading' | 'ready' | 'error' = 'loading';
  @State newSessionError: string = '';
  private newSessionModelExplicitlySelected: boolean = false;
  private newSessionEffortExplicitlySelected: boolean = false;
  private newSessionSessionEfforts: AgentEffortOption[] = [];
  private newSessionSnapshotModelId: string = '';
  private newSessionOptionsRequest: number = 0;
  @State showCreateGroupModal: boolean = false;
  @State newGroupNameInput: string = '';
  @State newGroupError: string = '';
  @State showHostPickerSheet: boolean = false;
  @State hostManageMode: boolean = false;
  @State hostPendingDelete: PairedHostRecord | null = null;
  @State showAddProjectSheet: boolean = false;
  @State showHiddenItemsSheet: boolean = false;
  @State botsExpanded: boolean = false;
  @State botsHostId: string = '';
  @State botsCatalog: OrcaBotsCatalog | null = null;
  @State botsPhase: 'loading' | 'ready' | 'error' = 'loading';
  @State botHomeRoute: NativeChatRouteParams | null = null;
  @State botSideTitle: string = '';
  @State botSideSessionId: string = '';
  @State botSideHostId: string = '';
  @State botSideBotId: string = '';
  private botSideRequest: number = 0;
  private botsRequest: number = 0;
  @State hiddenItemKind: 'group' | 'session' = 'group';
  @State hiddenItemsPhase: 'loading' | 'ready' | 'error' = 'loading';
  @State hiddenItemsNotice: string = '';
  @State hiddenRestoreErrorId: string = '';
  @State savingVisibility: boolean = false;
  private hiddenItemsLoadVersion: number = 0;

  // V2 Long-press Context Menu & Mutations
  @State showContextMenu: boolean = false;
  @State contextMenuKind: 'session' | 'group' = 'session';
  @State contextSession: NativeSessionSummary | null = null;
  @State contextGroup: V2DrawerGroup | null = null;
  private contextHostId: string = '';
  @State showRenameModal: boolean = false;
  @State renameTargetKind: 'session' | 'group' = 'session';
  @State renameInputText: string = '';
  @State renameError: string = '';
  @State showDeleteSessionModal: boolean = false;
  @State showHideGroupModal: boolean = false;
  @State isMutatingDrawerItem: boolean = false;

  // Terminal console stream state (terminal sessions always open directly in terminal view)
  @State terminalRawText: string = '';
  @State terminalSegments: TerminalTextSegment[] = [];
  @State terminalSegmentsVersion: number = 0;
  private terminalRawBuffer: string = '';
  private terminalLastOutputAt: number = 0;
  @State private pageIsForeground: boolean = true;
  private terminalPollTimer: number = -1;
  private terminalFastPollUntil: number = 0;
  private terminalReadInFlight: boolean = false;
  private terminalSyncGen: number = 0;
  private lastBackPressAt: number = 0;

  // Title capsule right-side status indicator (breathing lamp -> green checkmark -> fade out)
  @State capsuleIndicatorState: 'hidden' | 'working' | 'done' | 'leaving' = 'hidden';
  @State breathExpanded: boolean = false;
  @State doneCheckScale: number = 0.55;
  @State doneCheckOpacity: number = 0;
  private capsuleDoneTimer: number = -1;
  private capsuleLeaveTimer: number = -1;
  private capsuleCancelPending: boolean = false;

  // Composer & attachments
  @State inputText: string = '';
  @State pendingAttachments: PendingLocalAttachment[] = [];
  @State showAttachMenu: boolean = false;
  @State isSending: boolean = false;
  @State sendStatusHint: string = '';
  @State respondingItemId: string = '';
  @State questionDraftRevision: number = 0;
  @State imageCacheRevision: number = 0;
  @State visualCacheRevision: number = 0;
  @State fullScreenImageUri: string = '';
  @State fullScreenImageTitle: string = '';
  @State fullScreenImageSizeText: string = '';
  @State fullScreenImageRawUrl: string = '';
  @State fullScreenImageLoading: boolean = false;
  @State fullScreenImageError: string = '';
  @State showLightboxActionSheet: boolean = false;
  @State savingLightboxImage: boolean = false;
  @State showDocumentActions: boolean = false;
  @State documentActionTarget: ParsedFileLink | null = null;
  @State savingChatVideoGallery: boolean = false;
  @State savingChatVideoLocal: boolean = false;
  private savingChatDocument: boolean = false;
  private lightboxLongPressOpenedAt: number = 0;
  @State lightboxScale: number = 1;
  @State lightboxOffsetX: number = 0;
  @State lightboxOffsetY: number = 0;
  private lightboxPinchStartScale: number = 1;
  private lightboxPanStartX: number = 0;
  private lightboxPanStartY: number = 0;

  // WorkBuddy model picker & Huawei CoreSpeechKit voice input state
  @State voiceMode: boolean = false;
  @State voiceRecording: boolean = false;
  @State voiceCancelling: boolean = false;
  @State voiceTranscript: string = '';
  @State showModelSheet: boolean = false;
  @State availableModels: AgentModelOption[] = [];
  @State currentModelId: string = '';
  @State currentModelLabel: string = '默认模型';
  @State availableEfforts: AgentEffortOption[] = [];
  @State currentEffort: string = '';
  @State effortOptionKey: string = 'effort';
  @State effortDragPreviewIdx: number = -1;
  @State loadingModels: boolean = false;
  @State switchingModel: boolean = false;
  private sessionDefaultEfforts: AgentEffortOption[] = [];
  private sessionSnapshotModelId: string = '';

  private voiceTouchStartY: number = 0;

  private listScroller: Scroller = new Scroller();
  private pendingChatBottomScrolls: number = 0;
  private autoFollowBottom: boolean = true;
  private isUserDraggingList: boolean = false;
  private pendingBottomScrollTimer: number = -1;
  private liveAssistantStates: Map<string, LiveAssistantTextState> = new Map();
  private rawScroller: Scroller = new Scroller();
  private v2NavStack: NavPathStack = new NavPathStack();
  private drawerNavStack: NavPathStack = new NavPathStack();
  private rpcClient: OrcaRpcClient | null = null;
  private activeSubId: string = '';
  private connListener: ConnectionListener | null = null;
  private currentFence: number = 1;
  private oldestCursor: AgentSessionCursor | null = null;
  private deviceClientId: string = 'harmonyos-native';
  private rawAgentItems: Map<string, NativeChatItem> = new Map();
  @State private asyncQuestions: AsyncAgentQuestion[] = [];
  @State private asyncAnswerDrafts: AsyncQuestionDraft[] = [];
  @State private queuedAsyncAnswers: string[] = [];
  @State private asyncAnswerPhase: 'ready' | 'sending' | 'waiting' | 'error' | 'unconfirmed' = 'ready';
  private asyncAnswerOperationId: string = '';
  private asyncAnswerText: string = '';
  private asyncAnswerEpoch: string = '';
  private asyncAnswerTimer: number = -1;
  private questionSelectedOptions: Map<string, string[]> = new Map();
  private questionOtherText: Map<string, string> = new Map();
  private outboundSendQueue: OutboundSendJob[] = [];
  private outboundQueueRunning: boolean = false;
  private outboundJobSeq: number = 0;
  private chatSendGeneration: number = 0;
  private inFlightOptimisticIds: Set<string> = new Set();
  private v2HostConnectionInFlight: boolean = false;

  // V2 Workspace & Drawer internal caches
  private v2RawWorkspaceGroups: NativeWorkspaceGroup[] = [];
  private v2Worktrees: NativeWorktreeInfo[] = [];
  private v2DefaultWorktree: NativeWorktreeInfo | null = null;
  private v2SessionGroupByKey: Map<string, V2DrawerGroup> = new Map();
  private v2StatusSubId: string = '';
  private v2TabsSubId: string = '';
  private v2TabsRefreshTimer: number = -1;
  private v2WorkspaceRefreshRpc: OrcaRpcClient | null = null;
  private v2PendingRefreshAfterReconnect: boolean = false;
  private v2LastConnectedGeneration: number = -1;
  private v2LiveStatusBySessionId: Map<string, AgentStatusUpdate> = new Map();
  private v2ConvNameBySessionId: Map<string, string> = new Map();
  private v2LocallyUnreadSessionIds: Set<string> = new Set();
  private v2HostLoadToken: number = 0;
  private v2SuppressRowClickUntil: number = 0;
  private drawerDragStartProgress: number = 0;
  private drawerAnimGen: number = 0;
  private holdListenerActive: boolean = false;
  private rightHandHeld: boolean = false;
  private readonly onHoldingHandChanged = (status: motion.HoldingHandStatus): void => {
    if (!this.holdListenerActive) {
      return;
    }
    this.rightHandHeld = status === motion.HoldingHandStatus.RIGHT_HAND_HELD;
    this.applyDrawerSide();
  };
  private pendingDraftSessionId: string = '';
  private pendingDraftSessionHostId: string = '';
  private pendingDraftSessionWorktree: string = '';
  private pendingDraftSessionTabId: string = '';

  // Terminal streaming state
  private terminalActiveReplyId: string = '';
  private terminalActiveRawChunks: string = '';
  private terminalFlushTimer: number = -1;
  private terminalSeq: number = 1;

  aboutToAppear(): void {
    this.setupKeyboardResize();
    this.v2Hosts = HostStore.getInstance().getHosts();
    if (this.consumePendingPairChatRoute()) {
      return;
    }

    // Prioritize pending notification tap BEFORE bootV2Home so cold-start from notification
    // lands directly on the notification's target session instead of v2RecentSessions[0].
    if (!this.consumeV2NotificationNavigation()) {
      const params = router.getParams() as NativeChatRouteParams | undefined;
      if (params && params.hostId && params.hostId.length > 0 && (params.sessionId.length > 0 || params.terminalHandle.length > 0)) {
        // Opened directly with explicit chat params (e.g. legacy entry or direct jump)
        this.openFromExplicitRouteParams(params);
      } else {
        // V2 Home restores the active host and its last opened session.
        this.bootV2Home();
      }
    }
    this.consumePendingPairUriIfNeeded();
  }

  aboutToDisappear(): void {
    this.v2HostLoadToken += 1;
    this.v2HostConnectionInFlight = false;
    this.showNewSessionSheet = false;
    this.botsRequest += 1;
    this.stopHoldingHandListener();
    LocalNotificationService.getInstance().setActiveChatSession('');
    VoiceInputService.getInstance().shutdown();
    this.clearTerminalFlushTimer();
    this.resetCapsuleIndicator();
    this.teardownHostWorkspaceSubscriptions();
    this.teardownSubscriptions();
  }

  onPageShow(): void {
    this.pageIsForeground = true;
    this.startHoldingHandListener();
    LocalNotificationService.getInstance().setActiveChatSession(this.isDraftSession ? '' : this.sessionId);
    this.v2Hosts = HostStore.getInstance().getHosts();
    if (this.consumePendingPairChatRoute()) {
      return;
    }
    this.consumePendingPairUriIfNeeded();
    if (this.consumePendingPairedHostIfNeeded()) {
      return;
    }
    if (this.consumeV2NotificationNavigation()) {
      return;
    }
    if (this.v2Hosts.length === 0) {
      this.v2HomeState = 'empty-hosts';
      return;
    }
    if (this.hostId.length === 0) {
      this.bootV2Home();
      return;
    }
    const proxyHomeNonce = AppStorage.get<number>('proxySavedForHomeNonce') ?? 0;
    if (proxyHomeNonce > 0 && proxyHomeNonce !== this.lastConsumedProxyHomeNonce) {
      this.lastConsumedProxyHomeNonce = proxyHomeNonce;
      if (this.hostId.length > 0 && this.v2HomeState === 'host-offline') {
        this.selectAndConnectHost(this.hostId, false);
        return;
      }
    }
    if (this.v2HostConnectionInFlight) {
      return;
    }
    const activeRpc = HostSessionManager.getInstance().getActiveRpc(this.hostId);
    if (this.v2HomeState === 'chat' && (activeRpc !== this.rpcClient || this.rpcClient === null)) {
      this.initSession(true);
      return;
    }
    if (activeRpc !== null && activeRpc !== this.rpcClient) {
      this.selectAndConnectHost(this.hostId, false);
      return;
    }
    if (this.rpcClient) {
      const snap = this.rpcClient.getSnapshot();
      this.connectionState = snap.state;
      this.v2ActivePath = snap.activePath;
      this.v2ViaProxy = snap.viaProxy;
      this.v2EndpointScope = snap.endpointScope;
      this.v2LastConnectErrorCode = HostSessionManager.getInstance().getLastConnectErrorCode(this.hostId) ?? '';
      this.rpcClient.probeOrReconnect();
      if (snap.state === 'connected') {
        if (snap.generation !== this.v2LastConnectedGeneration) {
          this.v2LastConnectedGeneration = snap.generation;
          this.loadBotsCatalog(this.rpcClient);
          this.startV2WorkspaceSubscriptions();
          if (this.v2HomeState === 'chat' && !this.isDraftSession) {
            this.resubscribeActiveStream();
          }
        }
        this.refreshV2Workspaces(true);
        if (this.sessionKind === 'terminal' && !this.isDraftSession && this.terminalHandle.length > 0) {
          this.startTerminalScreenSync(4000, true);
        }
      } else {
        this.v2PendingRefreshAfterReconnect = true;
      }
    }
  }

  onPageHide(): void {
    this.pageIsForeground = false;
    this.stopHoldingHandListener();
    this.lastBackPressAt = 0;
    this.stopTerminalScreenSync();
    LocalNotificationService.getInstance().setActiveChatSession('');
    if (this.voiceRecording) {
      this.voiceRecording = false;
      this.voiceCancelling = false;
      this.voiceTranscript = '';
      VoiceInputService.getInstance().cancelListening();
    }
  }

  onPendingNotifyChat(): void {
    if (this.pendingNotificationChatJson.length > 0) {
      this.consumeV2NotificationNavigation();
    }
  }

  onPendingHostIdChange(): void {
    this.consumePendingPairedHostIfNeeded();
  }

  onPendingPairUri(): void {
    this.consumePendingPairUriIfNeeded();
  }

  private consumePendingPairUriIfNeeded(): void {
    if (this.pendingPairUri.length > 0) {
      const uri = this.pendingPairUri;
      this.pendingPairUri = '';
      router.pushUrl({
        url: 'pages/PairPage',
        params: { initialCode: uri }
      }).catch(() => {});
    }
  }

  private consumePendingPairedHostIfNeeded(): boolean {
    if (this.v2PendingHostId.length === 0) {
      return false;
    }
    const targetId = this.v2PendingHostId;
    this.v2PendingHostId = '';
    this.v2Hosts = HostStore.getInstance().getHosts();
    this.showHostPickerSheet = false;
    this.closeDrawerAnimated(true);
    this.selectAndConnectHost(targetId, false);
    return true;
  }

  private consumePendingPairChatRoute(): boolean {
    const route = AppStorage.get<PairedHostChatRoute>('v2PendingPairChatRoute');
    if (!route) {
      return false;
    }
    AppStorage.delete('v2PendingPairChatRoute');
    const targetId = route.hostId;
    if (!this.v2Hosts.some((host: PairedHostRecord) => host.id === targetId)) {
      return false;
    }

    this.showHostPickerSheet = false;
    this.closeDrawerAnimated(true);
    if (!route.startDraft) {
      this.selectAndConnectHost(targetId, false);
      return true;
    }
    const activeRpc = HostSessionManager.getInstance().getActiveRpc(targetId);
    if (this.hostId === targetId && activeRpc === this.rpcClient && activeRpc?.getSnapshot().state === 'connected') {
      this.startDraftSession();
    } else {
      this.selectAndConnectHost(targetId, true, '', '', true);
    }
    return true;
  }

  private parseNotificationRouteParams(raw: string): NativeChatRouteParams | null {
    try {
      const parsedObj = JSON.parse(raw) as Record<string, Object>;
      if (!parsedObj || typeof parsedObj !== 'object') {
        return null;
      }
      if (parsedObj['params'] && typeof parsedObj['params'] === 'object') {
        return parsedObj['params'] as NativeChatRouteParams;
      }
      return parsedObj as Object as NativeChatRouteParams;
    } catch {
      return null;
    }
  }

  private findSessionInLoadedGroups(sessionId: string, terminalHandle: string, titleHint: string = '', worktreeIdHint: string = ''): NativeSessionSummary | null {
    if (sessionId.length > 0) {
      for (let i = 0; i < this.v2RecentSessions.length; i++) {
        if (this.v2RecentSessions[i].sessionId === sessionId) {
          return this.v2RecentSessions[i];
        }
      }
      for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
        const list = this.v2RawWorkspaceGroups[i].sessions;
        for (let j = 0; j < list.length; j++) {
          if (list[j].sessionId === sessionId) {
            return list[j];
          }
        }
      }
    }
    if (terminalHandle.length > 0) {
      for (let i = 0; i < this.v2RecentSessions.length; i++) {
        if (this.v2RecentSessions[i].terminalHandle === terminalHandle) {
          return this.v2RecentSessions[i];
        }
      }
      for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
        const list = this.v2RawWorkspaceGroups[i].sessions;
        for (let j = 0; j < list.length; j++) {
          if (list[j].terminalHandle === terminalHandle) {
            return list[j];
          }
        }
      }
    }
    const cleanTitle = titleHint.trim().toLowerCase();
    if (cleanTitle.length > 0) {
      for (let i = 0; i < this.v2RecentSessions.length; i++) {
        const s = this.v2RecentSessions[i];
        const sTitle = s.title.trim().toLowerCase();
        if (sTitle.length === 0) {
          continue;
        }
        const titleOk = cleanTitle === sTitle || cleanTitle.includes(sTitle);
        const wtOk = worktreeIdHint.length === 0 || s.worktreeId === worktreeIdHint;
        if (titleOk && wtOk) {
          return s;
        }
      }
    }
    return null;
  }

  private consumeV2NotificationNavigation(): boolean {
    const raw = this.pendingNotificationChatJson;
    if (!raw || raw.length === 0) {
      return false;
    }
    this.pendingNotificationChatJson = '';
    const params = this.parseNotificationRouteParams(raw);
    if (!params || !params.hostId || params.hostId.length === 0) {
      return false;
    }
    const hasExplicitSession = (params.sessionId && params.sessionId.length > 0) ||
      (params.terminalHandle && params.terminalHandle.length > 0);
    if (
      hasExplicitSession &&
      params.hostId === this.hostId &&
      !this.isDraftSession &&
      ((params.sessionId.length > 0 && params.sessionId === this.sessionId) ||
        (params.terminalHandle.length > 0 && params.terminalHandle === this.terminalHandle))
    ) {
      return true;
    }
    this.closeDrawerAnimated(true);
    this.showTaskSettingsSheet = false;
    this.showNewSessionSheet = false;
    this.showHostPickerSheet = false;
    if (hasExplicitSession) {
      this.openFromExplicitRouteParams(params);
    } else {
      // Fallback when remote notification omitted explicit sessionId: try resolving by title/worktreeId after connect
      this.selectAndConnectHost(params.hostId, false, params.title || '', params.worktreeId || '');
    }
    return true;
  }

  onBackPress(): boolean {
    if (this.isImageLightboxOpen()) {
      if (this.showLightboxActionSheet) {
        if (!this.savingLightboxImage) {
          this.showLightboxActionSheet = false;
        }
        return true;
      }
      this.closeImageViewer();
      return true;
    }
    if (this.hostPendingDelete !== null) {
      this.hostPendingDelete = null;
      return true;
    }
    if (this.showDeleteSessionModal) {
      if (!this.isMutatingDrawerItem) {
        this.showDeleteSessionModal = false;
      }
      return true;
    }
    if (this.showHideGroupModal) {
      if (!this.savingVisibility) {
        this.showHideGroupModal = false;
      }
      return true;
    }
    if (this.showRenameModal) {
      if (!this.isMutatingDrawerItem) {
        this.showRenameModal = false;
      }
      return true;
    }
    if (this.showCreateGroupModal) {
      this.showCreateGroupModal = false;
      this.newGroupError = '';
      return true;
    }
    if (this.showContextMenu) {
      this.showContextMenu = false;
      return true;
    }
    if (this.showAddProjectSheet) {
      this.showAddProjectSheet = false;
      return true;
    }
    if (this.showHiddenItemsSheet) {
      this.showHiddenItemsSheet = false;
      return true;
    }
    if (this.showTaskSettingsSheet) {
      if (this.taskSheetView !== 'main') {
        this.taskSheetView = 'main';
      } else {
        this.showTaskSettingsSheet = false;
      }
      return true;
    }
    if (this.showNewSessionSheet) {
      if (this.newSessionSheetView === 'main') {
        this.showNewSessionSheet = false;
      } else {
        this.newSessionSheetView = 'main';
      }
      return true;
    }
    if (this.showHostPickerSheet) {
      this.showHostPickerSheet = false;
      this.hostManageMode = false;
      return true;
    }
    if (this.showModelSheet) {
      if (!this.switchingModel) {
        this.showModelSheet = false;
      }
      return true;
    }
    if (this.showAttachMenu) {
      this.showAttachMenu = false;
      return true;
    }
    if (this.showDrawer || this.drawerMounted) {
      this.closeDrawerAnimated();
      return true;
    }
    const now = Date.now();
    if (now - this.lastBackPressAt > 2000) {
      this.lastBackPressAt = now;
      this.showToast('再滑动一次退出 KoraDeck');
      return true;
    }
    this.lastBackPressAt = 0;
    return false;
  }

  private getDrawerWidthVp(): number {
    const baseW = this.rootWidthVp > 100 ? this.rootWidthVp : 390;
    return Math.min(355, Math.round(baseW * 0.84));
  }

  private startHoldingHandListener(): void {
    if (!HostStore.getInstance().getSmartGripEnabled()) {
      // Smart grip turned off in settings: stop sensing and slide the header back to the default side.
      this.stopHoldingHandListener();
      this.rightHandHeld = false;
      this.applyDrawerSide();
      return;
    }
    if (this.holdListenerActive || !canIUse('SystemCapability.MultimodalAwareness.Motion') ||
      AppStorage.get<boolean>('smartGripUnavailable') === true) {
      return;
    }
    this.holdListenerActive = true;
    try {
      motion.on('holdingHandChanged', this.onHoldingHandChanged);
    } catch (error) {
      this.holdListenerActive = false;
      this.rightHandHeld = false;
      this.applyDrawerSide();
      const code = (error as BusinessError).code;
      if (code === 801) {
        AppStorage.setOrCreate('smartGripUnavailable', true);
      }
      console.info(`[OrcaGrip] holdingHandChanged unavailable: ${code}`);
    }
  }

  private stopHoldingHandListener(): void {
    if (!this.holdListenerActive) {
      return;
    }
    this.holdListenerActive = false;
    try {
      motion.off('holdingHandChanged', this.onHoldingHandChanged);
    } catch (error) {
      console.warn(`[OrcaGrip] could not unsubscribe: ${(error as BusinessError).code}`);
    }
  }

  private applyDrawerSide(): void {
    // Keep the drawer on its original side until the close animation has finished.
    if (this.drawerMounted || this.drawerOnRight === this.rightHandHeld) {
      return;
    }
    this.drawerOnRight = this.rightHandHeld;
    this.animateHeaderSide();
  }

  // Matches the reviewed prototype: header buttons slide across in 600ms and dip while passing the title capsule.
  private animateHeaderSide(): void {
    const ui = this.getUIContext();
    const target = this.drawerOnRight;
    try {
      ui.animateTo({ duration: 600, curve: curves.cubicBezierCurve(0.4, 0, 0.2, 1) }, () => {
        this.headerOnRight = target;
      });
      ui.keyframeAnimateTo({ iterations: 1 }, [
        { duration: 240, curve: Curve.EaseOut, event: () => { this.headerSwapDip = true; } },
        { duration: 360, curve: Curve.EaseInOut, event: () => { this.headerSwapDip = false; } }
      ]);
    } catch {
      this.headerOnRight = target;
      this.headerSwapDip = false;
    }
  }

  private drawerInwardDirection(): number {
    return this.drawerOnRight ? -1 : 1;
  }

  private drawerChatCorners(): BorderRadiuses {
    const radius = 24 * this.drawerProgress;
    const left = this.drawerOnRight ? 0 : radius;
    const right = this.drawerOnRight ? radius : 0;
    return { topLeft: left, bottomLeft: left, topRight: right, bottomRight: right };
  }

  private beginDrawerDrag(): void {
    this.drawerAnimGen += 1;
    this.drawerMounted = true;
    this.drawerDragStartProgress = this.drawerProgress;
  }

  private updateDrawerDrag(offsetX: number): void {
    const dragProgress = (offsetX * this.drawerInwardDirection()) / this.getDrawerWidthVp();
    this.drawerProgress = Math.max(0, Math.min(1, this.drawerDragStartProgress + dragProgress));
  }

  private endDrawerDrag(velocityX: number, opening: boolean): void {
    const inwardVelocity = velocityX * this.drawerInwardDirection();
    const shouldOpen = opening
      ? this.drawerProgress > 0.28 || inwardVelocity > 420
      : this.drawerProgress >= 0.72 && inwardVelocity >= -420;
    if (shouldOpen) {
      this.openDrawerAnimated();
    } else {
      this.closeDrawerAnimated();
    }
  }

  private cancelDrawerDrag(): void {
    if (this.showDrawer) {
      this.openDrawerAnimated();
    } else {
      this.closeDrawerAnimated();
    }
  }

  private openDrawerAnimated(): void {
    this.drawerAnimGen += 1;
    this.drawerMounted = true;
    this.showDrawer = true;
    try {
      this.getUIContext().animateTo({
        duration: 240,
        curve: Curve.FastOutSlowIn
      }, () => {
        this.drawerProgress = 1;
      });
    } catch {
      this.drawerProgress = 1;
    }
  }

  private closeDrawerAnimated(immediate: boolean = false): void {
    this.drawerAnimGen += 1;
    const gen = this.drawerAnimGen;
    this.showDrawer = false;
    if (immediate || this.drawerProgress <= 0.001) {
      this.drawerProgress = 0;
      this.drawerMounted = false;
      this.applyDrawerSide();
      return;
    }
    try {
      this.getUIContext().animateTo({
        duration: 220,
        curve: Curve.FastOutSlowIn,
        onFinish: () => {
          if (this.drawerAnimGen === gen && !this.showDrawer && this.drawerProgress <= 0.001) {
            this.drawerMounted = false;
            this.applyDrawerSide();
          }
        }
      }, () => {
        this.drawerProgress = 0;
      });
    } catch {
      this.drawerProgress = 0;
      this.drawerMounted = false;
      this.applyDrawerSide();
    }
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

  private clearCapsuleTimers(): void {
    if (this.capsuleDoneTimer >= 0) {
      clearTimeout(this.capsuleDoneTimer);
      this.capsuleDoneTimer = -1;
    }
    if (this.capsuleLeaveTimer >= 0) {
      clearTimeout(this.capsuleLeaveTimer);
      this.capsuleLeaveTimer = -1;
    }
  }

  private resetCapsuleIndicator(): void {
    this.clearCapsuleTimers();
    this.capsuleIndicatorState = 'hidden';
    this.breathExpanded = false;
    this.doneCheckScale = 0.55;
    this.doneCheckOpacity = 0;
    this.capsuleCancelPending = false;
  }

  private setSessionWorking(nextWorking: boolean, isInitialSnapshot: boolean = false, cancelled: boolean = false): void {
    const wasWorking = this.isWorking || this.capsuleIndicatorState === 'working';
    this.isWorking = nextWorking;

    if (this.v2HomeState !== 'chat' || this.isDraftSession) {
      this.resetCapsuleIndicator();
      return;
    }

    if (nextWorking) {
      this.clearCapsuleTimers();
      this.capsuleCancelPending = false;
      if (this.capsuleIndicatorState !== 'working') {
        this.breathExpanded = false;
        this.capsuleIndicatorState = 'working';
      }
      return;
    }

    // Stopped or idle
    if (isInitialSnapshot || !wasWorking) {
      if (this.capsuleIndicatorState === 'working') {
        this.resetCapsuleIndicator();
      }
      return;
    }

    if (cancelled || this.capsuleCancelPending || this.phase !== 'ready') {
      this.resetCapsuleIndicator();
      return;
    }

    // Natural completion: breathing lamp -> green checkmark (1.8s) -> fade out & disappear
    this.clearCapsuleTimers();
    this.breathExpanded = false;
    this.doneCheckScale = 0.55;
    this.doneCheckOpacity = 0;
    this.capsuleIndicatorState = 'done';
    animateTo({ duration: 300, curve: Curve.FastOutSlowIn }, () => {
      this.doneCheckScale = 1.0;
      this.doneCheckOpacity = 1.0;
    });

    this.capsuleDoneTimer = setTimeout(() => {
      this.capsuleDoneTimer = -1;
      if (this.capsuleIndicatorState !== 'done') {
        return;
      }
      this.capsuleIndicatorState = 'leaving';
      animateTo({ duration: 340, curve: Curve.EaseOut }, () => {
        this.doneCheckScale = 0.65;
        this.doneCheckOpacity = 0;
      });
      this.capsuleLeaveTimer = setTimeout(() => {
        this.capsuleLeaveTimer = -1;
        if (this.capsuleIndicatorState === 'leaving') {
          this.capsuleIndicatorState = 'hidden';
        }
      }, 360);
    }, 1800);
  }

  private teardownSubscriptions(): void {
    this.stopTerminalScreenSync();
    this.resetCapsuleIndicator();
    this.unsubscribeActiveSession();
  }

  private unsubscribeActiveSession(): void {
    if (this.rpcClient && this.activeSubId.length > 0) {
      this.rpcClient.unsubscribe(this.activeSubId);
    }
    this.activeSubId = '';
  }

  private teardownHostWorkspaceSubscriptions(): void {
    this.v2IsRefreshingHost = false;
    this.v2PendingRefreshAfterReconnect = false;
    if (this.v2TabsRefreshTimer >= 0) {
      clearTimeout(this.v2TabsRefreshTimer);
      this.v2TabsRefreshTimer = -1;
    }
    if (this.rpcClient) {
      if (this.v2StatusSubId.length > 0) {
        this.rpcClient.unsubscribe(this.v2StatusSubId);
        this.v2StatusSubId = '';
      }
      if (this.v2TabsSubId.length > 0) {
        this.rpcClient.unsubscribe(this.v2TabsSubId);
        this.v2TabsSubId = '';
      }
      if (this.connListener) {
        this.rpcClient.removeListener(this.connListener);
        this.connListener = null;
      }
    }
  }

  // ─── V2 Home, Host Switching & Drawer Sync ─────────────────────────────────

  private bootV2Home(): void {
    this.v2Hosts = HostStore.getInstance().getHosts();
    if (this.v2Hosts.length === 0) {
      this.hostId = '';
      this.resetBotsHost('');
      this.v2HostName = '未配对主机';
      this.v2HomeState = 'empty-hosts';
      this.phase = 'ready';
      return;
    }
    const savedId = V2DrawerStore.getInstance().getLastSelectedHostId();
    let targetHost: PairedHostRecord | null = null;
    if (savedId.length > 0) {
      for (let i = 0; i < this.v2Hosts.length; i++) {
        if (this.v2Hosts[i].id === savedId) {
          targetHost = this.v2Hosts[i];
          break;
        }
      }
    }
    if (!targetHost) {
      targetHost = this.v2Hosts[0];
    }
    this.selectAndConnectHost(targetHost.id, false);
  }

  private openFromExplicitRouteParams(params: NativeChatRouteParams, allowTitleFallback: boolean = true): void {
    const sameHostConnected =
      this.hostId === params.hostId &&
      this.rpcClient !== null &&
      this.rpcClient.getSnapshot().state === 'connected';

    this.resetBotsHost(params.hostId);
    if (!sameHostConnected) {
      this.connectionState = 'connecting';
    }
    this.hostId = params.hostId;
    if (params.botHomeSession) {
      this.botHomeRoute = params;
    } else {
      const remembered = V2DrawerStore.getInstance().getLastOpenedSession(params.hostId);
      if (remembered?.botHomeSession && remembered.sessionId === params.sessionId) {
        this.botHomeRoute = remembered;
      }
    }
    const hostRec = HostStore.getInstance().getHostById(params.hostId);
    this.v2HostName = hostRec ? hostRec.name : 'KoraDeck';
    if (hostRec && hostRec.deviceId) {
      this.deviceClientId = hostRec.deviceId;
    }
    V2DrawerStore.getInstance().setLastSelectedHostId(params.hostId);
    this.isDraftSession = false;
    this.v2HomeState = 'chat';

    if (!sameHostConnected) {
      this.hydrateV2CachedSnapshot(params.hostId);
    }

    // Enrich route params with cached/live session metadata when available
    const matched = this.findSessionInLoadedGroups(
      params.sessionId || '',
      params.terminalHandle || '',
      allowTitleFallback && !params.botHomeSession ? params.title || '' : '',
      params.worktreeId || ''
    );

    if (sameHostConnected && matched) {
      // Fast-path in-place switch on already-connected host (zero subscription churn, zero race with onPageShow)
      this.openSessionInPlace(matched);
      this.refreshV2Workspaces(true);
      return;
    }

    const enriched: NativeChatRouteParams = matched
      ? {
          hostId: params.hostId,
          kind: matched.kind,
          title: matched.title || params.title,
          worktreeId: matched.worktreeId || params.worktreeId,
          worktreeSelector: matched.worktreeSelector || params.worktreeSelector,
          worktreeName: matched.worktreeName || params.worktreeName,
          worktreePath: matched.worktreePath || params.worktreePath,
          repoName: matched.repoName || params.repoName,
          sessionId: matched.sessionId || params.sessionId,
          terminalHandle: matched.terminalHandle || params.terminalHandle,
          tabId: matched.tabId || params.tabId,
          agent: matched.agent || params.agent,
          botHomeSession: matched.sessionId === params.sessionId && this.isBotHomeSession(matched.sessionId),
          botId: matched.sessionId === params.sessionId ? params.botId : undefined,
          botName: matched.sessionId === params.sessionId ? params.botName : undefined
        }
      : params;

    this.chatSendGeneration += 1;
    this.resetAsyncQuestions();
    this.outboundSendQueue = [];
    this.inFlightOptimisticIds.clear();
    this.sendStatusHint = '';
    this.isSending = false;
    this.messages = [];
    this.rawAgentItems.clear();
    this.liveAssistantStates.clear();
    this.autoFollowBottom = true;
    this.isUserDraggingList = false;
    this.cancelPendingBottomScroll();
    this.expandedCardIds = [];
    this.hasOlder = false;
    this.oldestCursor = null;
    this.terminalRawBuffer = '';
    this.setTerminalDisplayText('');
    this.availableModels = [];
    this.currentModelId = '';
    this.currentModelLabel = '默认模型';
    this.availableEfforts = [];
    this.currentEffort = '';
    this.effortOptionKey = 'effort';
    this.sessionDefaultEfforts = [];
    this.sessionSnapshotModelId = '';
    this.applySessionParams(enriched);
    V2DrawerStore.getInstance().setLastOpenedSession(enriched);

    if (sameHostConnected && this.rpcClient) {
      this.teardownSubscriptions();
      this.clearTerminalFlushTimer();
      this.phase = 'loading';
      this.errorMessage = '';
      if (this.activeSessionKey.length > 0) {
        this.markV2SessionReadLocally(this.activeSessionKey);
      }
      const pk = this.sessionId.length > 0 ? `agent-session:${this.sessionId}` : this.terminalHandle;
      if (pk.length > 0) {
        OrcaNativeService.setSessionsRead(this.rpcClient, [pk], true, Date.now()).catch(() => {});
      }
      LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
      this.startActiveSessionStream(this.rpcClient);
      this.refreshV2Workspaces(true);
      return;
    }

    this.connectHostAndOpenExplicit(enriched);
  }

  private applySessionParams(params: NativeChatRouteParams): void {
    if (params.botHomeSession) {
      this.botHomeRoute = params;
    }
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
    this.sessionCommittedAgent = this.agentName;
    this.pendingSwitchAgent = '';
    this.activeSessionKey = params.sessionId.length > 0
      ? `agent-chat:${params.sessionId}`
      : (params.terminalHandle.length > 0 ? `terminal:${params.terminalHandle}` : '');
    this.subtitle = this.repoName.length > 0 && this.worktreeName.length > 0
      ? `${this.repoName} · ${this.worktreeName}`
      : (this.worktreeName || this.repoName || this.agentName);
  }

  private sessionRouteParams(session: NativeSessionSummary): NativeChatRouteParams {
    const bot = session.kind === 'agent-chat' ? this.confirmedHomeBot(session.sessionId) : undefined;
    const isHome = session.kind === 'agent-chat' && this.isBotHomeSession(session.sessionId);
    return {
      hostId: this.hostId,
      kind: session.kind,
      title: session.title,
      worktreeId: session.worktreeId,
      worktreeSelector: session.worktreeSelector,
      worktreeName: session.worktreeName,
      worktreePath: session.worktreePath,
      repoName: session.repoName,
      sessionId: session.sessionId,
      terminalHandle: session.terminalHandle,
      tabId: session.tabId,
      agent: session.agent,
      botHomeSession: isHome,
      botId: bot?.id || (isHome ? this.botHomeRoute?.botId : undefined),
      botName: bot?.name || (isHome ? this.botHomeRoute?.botName : undefined)
    };
  }

  private async connectHostAndOpenExplicit(params: NativeChatRouteParams): Promise<void> {
    const loadToken = ++this.v2HostLoadToken;
    this.v2HostConnectionInFlight = true;
    this.teardownHostWorkspaceSubscriptions();
    this.teardownSubscriptions();
    this.clearTerminalFlushTimer();
    this.phase = 'loading';
    this.errorMessage = '';
    try {
      const bundle = await HostSessionManager.getInstance().ensureConnected(this.hostId);
      if (loadToken !== this.v2HostLoadToken) {
        return;
      }
      this.attachHostConnection(bundle.host, bundle.rpc);
      if (this.activeSessionKey.length > 0) {
        this.markV2SessionReadLocally(this.activeSessionKey);
      }
      const pk = this.sessionId.length > 0 ? `agent-session:${this.sessionId}` : this.terminalHandle;
      if (pk.length > 0) {
        OrcaNativeService.setSessionsRead(bundle.rpc, [pk], true, Date.now()).catch(() => {});
      }
      LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
      this.startActiveSessionStream(bundle.rpc);
      this.startV2WorkspaceSubscriptions();
      this.refreshV2Workspaces(true).then(() => {
        if (loadToken !== this.v2HostLoadToken) {
          return;
        }
        // Backfill header metadata (title/group/worktree) for the target session without switching sessions
        const synced = this.findSessionInLoadedGroups(this.sessionId, this.terminalHandle);
        if (synced) {
          if (synced.title.length > 0) {
            this.title = synced.title;
          }
          if (this.worktreeId.length === 0 && synced.worktreeId.length > 0) {
            this.worktreeId = synced.worktreeId;
          }
          if (this.worktreeSelector.length === 0 && synced.worktreeSelector.length > 0) {
            this.worktreeSelector = synced.worktreeSelector;
          }
          if (this.worktreeName.length === 0 && synced.worktreeName.length > 0) {
            this.worktreeName = synced.worktreeName;
          }
          if (this.worktreePath.length === 0 && synced.worktreePath.length > 0) {
            this.worktreePath = synced.worktreePath;
          }
          if (this.repoName.length === 0 && synced.repoName.length > 0) {
            this.repoName = synced.repoName;
          }
          if (synced.key.length > 0) {
            this.activeSessionKey = synced.key;
            this.markV2SessionReadLocally(synced.key);
          }
        }
      }).catch(() => {});
    } catch (e) {
      if (loadToken !== this.v2HostLoadToken) {
        return;
      }
      this.connectionState = 'disconnected';
      this.phase = 'error';
      this.errorMessage = (e as Error).message;
    } finally {
      if (loadToken === this.v2HostLoadToken) {
        this.v2HostConnectionInFlight = false;
      }
    }
  }

  private hydrateV2CachedSnapshot(hostId: string): boolean {
    const meta = V2DrawerStore.getInstance().getHostMeta(hostId);
    this.v2RecentExpanded = meta.recentExpanded;
    this.v2GroupsExpanded = meta.groupsExpanded;
    try {
      const raw = HostStore.getInstance().getWorkspaceSnapshotJson(hostId);
      if (raw && raw.length > 2) {
        const parsed = JSON.parse(raw) as CachedWorkspaceSnapshot;
        if (parsed && Array.isArray(parsed.groups)) {
          this.v2RawWorkspaceGroups = parsed.groups;
          this.v2Worktrees = Array.isArray(parsed.worktrees) ? parsed.worktrees : [];
          this.recomputeV2Projection();
          return parsed.groups.length > 0;
        }
      }
    } catch {
      // ignore invalid cache
    }
    this.v2RawWorkspaceGroups = [];
    this.v2Worktrees = [];
    this.recomputeV2Projection();
    return false;
  }

  private recomputeV2Projection(): void {
    const meta = V2DrawerStore.getInstance().getHostMeta(this.hostId);
    const proj = V2WorkspaceHelper.buildProjection(this.v2RawWorkspaceGroups, this.v2Worktrees, meta);
    this.v2RecentSessions = proj.recentSessions;
    this.v2DrawerGroups = proj.drawerGroups;
    this.v2HiddenGroups = proj.hiddenGroups;
    this.v2HiddenSessions = proj.hiddenSessions;
    this.v2SelectableGroups = proj.selectableGroups;
    this.v2SessionGroupByKey = proj.sessionGroupByKey;
    this.v2DefaultWorktree = proj.defaultWorktree;
    this.v2PinnedRevision += 1;
  }

  private attachHostConnection(host: PairedHostRecord, rpc: OrcaRpcClient): void {
    this.v2HostName = host.name;
    if (host.deviceId) {
      this.deviceClientId = host.deviceId;
    }
    this.rpcClient = rpc;
    const snap = rpc.getSnapshot();
    this.connectionState = snap.state;
    this.v2ActivePath = snap.activePath;
    this.v2ViaProxy = snap.viaProxy;
    this.v2EndpointScope = snap.endpointScope;
    this.v2LastConnectErrorCode = '';
    this.v2LastConnectedGeneration = snap.generation;
    if (snap.state === 'connected') {
      this.loadBotsCatalog(rpc);
    }

    const listener: ConnectionListener = {
      onStateChange: (s: RpcConnectionSnapshot) => {
        if (this.rpcClient !== rpc) {
          return;
        }
        const prev = this.connectionState;
        this.connectionState = s.state;
        this.v2ActivePath = s.activePath;
        this.v2ViaProxy = s.viaProxy;
        this.v2EndpointScope = s.endpointScope;
        if (s.lastErrorCode) {
          this.v2LastConnectErrorCode = s.lastErrorCode;
        } else if (s.state === 'connected') {
          this.v2LastConnectErrorCode = '';
        }
        if (s.state === 'connected') {
          const reconnected = prev !== 'connected' || s.generation !== this.v2LastConnectedGeneration;
          if (reconnected) {
            this.v2LastConnectedGeneration = s.generation;
            this.loadBotsCatalog(rpc);
            this.startV2WorkspaceSubscriptions();
            if (!this.isDraftSession && this.v2HomeState === 'chat') {
              this.resubscribeActiveStream();
            }
          }
          if (reconnected || this.v2PendingRefreshAfterReconnect) {
            this.v2PendingRefreshAfterReconnect = false;
            this.refreshV2Workspaces(true);
          }
        }
      }
    };
    this.connListener = listener;
    rpc.addListener(listener);
  }

  private async selectAndConnectHost(
    targetHostId: string,
    preserveDraft: boolean,
    preferredTitleHint: string = '',
    preferredWorktreeIdHint: string = '',
    startFreshDraft: boolean = false
  ): Promise<void> {
    const hostRec = HostStore.getInstance().getHostById(targetHostId);
    if (!hostRec) {
      this.bootV2Home();
      return;
    }
    const drawerStore = V2DrawerStore.getInstance();
    const remembered = preserveDraft || preferredTitleHint.length > 0 ? null : drawerStore.getLastOpenedSession(targetHostId);
    const keepDrawerOpen = this.showDrawer;
    this.showNewSessionSheet = false;
    this.showHiddenItemsSheet = false;
    this.showHideGroupModal = false;
    this.modelOptionsRequest += 1;
    this.loadingModels = false;
    this.connectionState = 'connecting';
    const loadToken = ++this.v2HostLoadToken;
    this.v2HostConnectionInFlight = true;
    this.teardownHostWorkspaceSubscriptions();
    if (!preserveDraft) {
      this.teardownSubscriptions();
      this.clearTerminalFlushTimer();
      this.isDraftSession = false;
      this.pendingDraftSessionId = '';
      this.pendingDraftSessionHostId = '';
      this.pendingDraftSessionWorktree = '';
      this.pendingDraftSessionTabId = '';
      this.sessionId = '';
      this.terminalHandle = '';
      this.activeSessionKey = '';
      this.messages = [];
      this.rawAgentItems.clear();
      this.liveAssistantStates.clear();
      this.autoFollowBottom = true;
      this.isUserDraggingList = false;
      this.cancelPendingBottomScroll();
      this.isWorking = false;
    } else {
      this.teardownSubscriptions();
      this.pendingDraftSessionId = '';
      this.pendingDraftSessionHostId = '';
      this.pendingDraftSessionWorktree = '';
      this.pendingDraftSessionTabId = '';
      this.draftGroupId = V2_DEFAULT_GROUP_ID;
      this.v2HomeState = 'chat';
      this.phase = 'ready';
    }
    this.rpcClient = null;

    this.resetBotsHost(targetHostId);
    this.hostId = targetHostId;
    if (remembered?.botHomeSession) {
      this.botHomeRoute = remembered;
    }
    this.v2HostName = hostRec.name;
    this.v2HostErrorMessage = '';
    this.v2HostStageText = '正在建立 E2EE v2 加密连接...';
    this.v2LiveStatusBySessionId.clear();
    this.v2ConvNameBySessionId.clear();
    this.v2LocallyUnreadSessionIds.clear();
    this.availableHostAgents = [];
    this.defaultHostAgentId = 'antigravity';
    drawerStore.setLastSelectedHostId(targetHostId);

    const hasCached = this.hydrateV2CachedSnapshot(targetHostId);
    if (startFreshDraft) {
      this.startDraftSession();
    } else if (!preserveDraft) {
      if (remembered) {
        const cachedSession = this.findSessionInLoadedGroups(
          remembered.kind === 'terminal' ? '' : remembered.sessionId, remembered.terminalHandle
        );
        this.applySessionParams(cachedSession ? this.sessionRouteParams(cachedSession) : remembered);
        if (cachedSession) {
          this.activeSessionKey = cachedSession.key;
        }
        this.v2HomeState = 'chat';
        this.phase = 'loading';
      } else if (hasCached && this.v2RecentSessions.length > 0 && preferredTitleHint.length === 0) {
        const latestCached = V2WorkspaceHelper.pickMostRecentSession(this.v2RecentSessions);
        if (latestCached) {
          this.title = latestCached.title;
          this.v2HomeState = 'chat';
          this.phase = 'loading';
        }
      } else {
        this.v2HomeState = 'host-loading';
      }
    }
    const initialSessionKey = this.activeSessionKey;
    const initialModelRequest = this.modelOptionsRequest;

    try {
      const bundle = await HostSessionManager.getInstance().ensureConnected(
        targetHostId,
        (stage: string) => {
          if (loadToken === this.v2HostLoadToken) {
            this.v2HostStageText = stage;
          }
        }
      );
      if (loadToken !== this.v2HostLoadToken) {
        return;
      }
      this.attachHostConnection(bundle.host, bundle.rpc);
      this.v2HostStageText = '正在同步会话与分组...';
      await this.refreshV2Workspaces(false);
      if (loadToken !== this.v2HostLoadToken) {
        return;
      }
      this.startV2WorkspaceSubscriptions();

      if (this.isDraftSession) {
        // Stay on blank draft on the newly switched host (keeping inputText & pendingAttachments!)
        if (preserveDraft) {
          this.draftGroupId = V2_DEFAULT_GROUP_ID;
        }
        if (startFreshDraft && this.modelOptionsRequest === initialModelRequest) {
          this.draftAgent = this.defaultHostAgentId;
          this.agentName = this.draftAgent;
        }
        this.v2HomeState = 'chat';
        this.phase = 'ready';
        this.loadDraftModels();
        return;
      }

      // Use a drawer selection made during the connection, even if it is missing from the refresh.
      const selectedDuringConnect = this.activeSessionKey !== initialSessionKey && this.activeSessionKey.length > 0;
      const lastOpened = selectedDuringConnect || remembered ? drawerStore.getLastOpenedSession(targetHostId) : null;
      const preferred = lastOpened
        ? this.findSessionInLoadedGroups(lastOpened.kind === 'terminal' ? '' : lastOpened.sessionId, lastOpened.terminalHandle)
        : this.findSessionInLoadedGroups('', '', preferredTitleHint, preferredWorktreeIdHint);
      if (!preferred && lastOpened) {
        // A partial or failed workspace refresh does not establish that the saved session was removed.
        this.applySessionParams(lastOpened);
        LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
        if (this.activeSubId.length === 0) {
          this.startActiveSessionStream(bundle.rpc);
        }
        return;
      }
      const targetSession = preferred ?? V2WorkspaceHelper.pickMostRecentSession(this.v2RecentSessions);
      if (targetSession) {
        if (this.activeSubId.length === 0 || this.activeSessionKey !== targetSession.key) {
          this.openSessionInPlace(targetSession, keepDrawerOpen && !selectedDuringConnect);
        }
      } else {
        this.v2HomeState = 'no-sessions';
        this.phase = 'ready';
        this.title = '暂无会话';
      }
    } catch (e) {
      if (loadToken !== this.v2HostLoadToken) {
        return;
      }
      const msg = (e as Error).message || '连接桌面主机失败';
      const errCode = e instanceof ProxyError
        ? e.code
        : (HostSessionManager.getInstance().getLastConnectErrorCode(targetHostId) ?? '');
      this.connectionState = 'disconnected';
      this.v2HostErrorMessage = msg;
      this.v2LastConnectErrorCode = errCode;
      if (preserveDraft) {
        this.showToast(`切换主机连接失败：${msg}`);
      } else {
        this.v2HomeState = this.activeSessionKey.length > 0 ? 'chat' : 'host-offline';
        this.phase = 'error';
        this.errorMessage = msg;
      }
    } finally {
      if (loadToken === this.v2HostLoadToken) {
        this.v2HostConnectionInFlight = false;
      }
    }
  }

  private persistV2WorkspaceSnapshot(groups: NativeWorkspaceGroup[], worktrees: NativeWorktreeInfo[], total: number): void {
    const snap: CachedWorkspaceSnapshot = {
      groups,
      worktrees,
      totalSessions: total
    };
    HostStore.getInstance().setWorkspaceSnapshotJson(this.hostId, JSON.stringify(snap)).catch(() => {});
  }

  private mergeLiveStatusIntoV2Groups(groups: NativeWorkspaceGroup[]): NativeWorkspaceGroup[] {
    const merged: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        const u = s.sessionId.length > 0 ? this.v2LiveStatusBySessionId.get(s.sessionId) : undefined;
        const liveName = s.sessionId.length > 0 ? (this.v2ConvNameBySessionId.get(s.sessionId) ?? '') : '';
        const localUnread = s.sessionId.length > 0 && this.v2LocallyUnreadSessionIds.has(s.sessionId);
        if (u || liveName.length > 0 || localUnread) {
          const resolvedTitle = liveName.length > 0
            ? liveName
            : (u && u.title.length > 0 ? u.title : s.title);
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: resolvedTitle,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: u && u.agent.length > 0 ? u.agent : s.agent,
            status: u ? u.status : s.status,
            preview: u && u.preview.length > 0 ? u.preview : s.preview,
            updatedAt: u && u.updatedAt > 0 ? u.updatedAt : s.updatedAt,
            unread: s.unread || localUnread
          });
        } else {
          nextSessions.push(s);
        }
      }
      merged.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    return merged;
  }

  private async refreshV2Workspaces(silent: boolean): Promise<void> {
    const rpc = this.rpcClient;
    if (!rpc) {
      return;
    }
    const snapshot = rpc.getSnapshot();
    if (snapshot.state !== 'connected') {
      this.v2PendingRefreshAfterReconnect = true;
      this.v2IsRefreshingHost = false;
      return;
    }
    if (this.v2WorkspaceRefreshRpc === rpc) {
      this.v2PendingRefreshAfterReconnect = true;
      return;
    }
    this.v2WorkspaceRefreshRpc = rpc;
    const reqHostId = this.hostId;
    if (!silent) {
      this.v2IsRefreshingHost = true;
    }
    try {
      const data = await OrcaNativeService.loadWorkspacesAndSessions(rpc);
      if (this.hostId !== reqHostId || this.rpcClient !== rpc) {
        return;
      }
      const curSnap = rpc.getSnapshot();
      if (curSnap.state !== 'connected' || curSnap.generation !== snapshot.generation) {
        this.v2PendingRefreshAfterReconnect = true;
        return;
      }
      const merged = this.mergeLiveStatusIntoV2Groups(data.groups);
      HostSessionManager.getInstance().rememberSessionMetas(data.sessions);
      this.v2RawWorkspaceGroups = merged;
      this.v2Worktrees = data.worktrees;
      this.applyLoadedHostAgents(data.hostAgents, data.defaultAgentId);
      this.v2PendingRefreshAfterReconnect = false;
      this.recomputeV2Projection();
      this.persistV2WorkspaceSnapshot(merged, data.worktrees, data.sessions.length);
    } catch {
      if (this.rpcClient === rpc && rpc.getSnapshot().state !== 'connected') {
        this.v2PendingRefreshAfterReconnect = true;
      }
    } finally {
      if (this.v2WorkspaceRefreshRpc === rpc) {
        this.v2WorkspaceRefreshRpc = null;
        if (this.rpcClient === rpc) {
          this.v2IsRefreshingHost = false;
          if (this.v2PendingRefreshAfterReconnect && rpc.getSnapshot().state === 'connected') {
            this.v2PendingRefreshAfterReconnect = false;
            this.refreshV2Workspaces(true);
          }
        }
      }
    }
  }

  private scheduleV2TabsRefresh(): void {
    if (this.v2TabsRefreshTimer >= 0) {
      clearTimeout(this.v2TabsRefreshTimer);
    }
    this.v2TabsRefreshTimer = setTimeout(() => {
      this.v2TabsRefreshTimer = -1;
      if (this.rpcClient && this.rpcClient.getSnapshot().state === 'connected') {
        this.refreshV2Workspaces(true);
      }
    }, 450);
  }

  private startV2WorkspaceSubscriptions(): void {
    const rpc = this.rpcClient;
    if (!rpc) {
      return;
    }
    if (this.v2StatusSubId.length > 0) {
      rpc.unsubscribe(this.v2StatusSubId);
      this.v2StatusSubId = '';
    }
    if (this.v2TabsSubId.length > 0) {
      rpc.unsubscribe(this.v2TabsSubId);
      this.v2TabsSubId = '';
    }
    this.v2StatusSubId = OrcaNativeService.subscribeAgentSessionStatus(rpc, {
      onSnapshot: (updates: AgentStatusUpdate[]) => {
        this.applyV2StatusUpdates(updates);
      },
      onStatus: (update: AgentStatusUpdate) => {
        this.applyV2StatusUpdates([update]);
      },
      onRemoved: (sessionIds: string[]) => {
        if (this.rpcClient !== rpc) {
          return;
        }
        this.removeV2SessionsByIds(sessionIds);
        V2DrawerStore.getInstance().forgetLastOpenedSession(this.hostId, sessionIds);
        if (!this.isDraftSession && this.sessionId.length > 0 && sessionIds.includes(this.sessionId)) {
          this.openAfterSessionRemoved();
        }
      },
      onConversationNames: (namesBySessionId: Map<string, string>) => {
        this.applyV2ConversationNames(namesBySessionId);
      }
    });
    this.v2TabsSubId = OrcaNativeService.subscribeAllSessionTabs(rpc, () => {
      this.scheduleV2TabsRefresh();
    });
  }

  private applyV2ConversationNames(namesBySessionId: Map<string, string>): void {
    if (namesBySessionId.size === 0) {
      return;
    }
    namesBySessionId.forEach((name: string, sid: string) => {
      if (sid.length > 0 && name.length > 0) {
        this.v2ConvNameBySessionId.set(sid, name);
        if (!this.isDraftSession && this.sessionId === sid) {
          this.title = name;
        }
      }
    });
    this.v2RawWorkspaceGroups = this.mergeLiveStatusIntoV2Groups(this.v2RawWorkspaceGroups);
    this.recomputeV2Projection();
  }

  private applyV2StatusUpdates(updates: AgentStatusUpdate[]): void {
    if (updates.length === 0) {
      return;
    }
    for (let i = 0; i < updates.length; i++) {
      const nextUpdate = updates[i];
      const prevUpdate = this.v2LiveStatusBySessionId.get(nextUpdate.sessionId);
      const isCurrentlyViewing = !this.isDraftSession && this.sessionId === nextUpdate.sessionId;
      if (
        !isCurrentlyViewing &&
        prevUpdate &&
        prevUpdate.status === 'working' &&
        (nextUpdate.status === 'idle' || nextUpdate.status === 'attention' || nextUpdate.status === 'error')
      ) {
        this.v2LocallyUnreadSessionIds.add(nextUpdate.sessionId);
      }
      this.v2LiveStatusBySessionId.set(nextUpdate.sessionId, nextUpdate);
      if (isCurrentlyViewing && this.sessionKind === 'agent-chat') {
        if (nextUpdate.agent.trim().length > 0 && nextUpdate.agent !== 'Agent') {
          this.sessionCommittedAgent = nextUpdate.agent;
          if (this.pendingSwitchAgent.length === 0) {
            this.agentName = nextUpdate.agent;
          }
        }
        if (nextUpdate.status === 'working') {
          this.setSessionWorking(true, false, false);
        } else if (
          (this.isWorking || this.capsuleIndicatorState === 'working') &&
          (nextUpdate.status === 'idle' || nextUpdate.status === 'attention' || nextUpdate.status === 'error')
        ) {
          const wasCancelled = nextUpdate.turnOutcome === 'cancelled' || nextUpdate.status === 'error';
          this.setSessionWorking(false, false, wasCancelled);
        }
      }
    }
    this.v2RawWorkspaceGroups = this.mergeLiveStatusIntoV2Groups(this.v2RawWorkspaceGroups);
    this.recomputeV2Projection();
  }

  private removeV2SessionsByIds(sessionIds: string[]): void {
    if (sessionIds.length === 0) {
      return;
    }
    const idSet: Set<string> = new Set(sessionIds);
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: g.sessions.filter((s: NativeSessionSummary) => !idSet.has(s.sessionId)),
        expanded: g.expanded
      });
    }
    this.v2RawWorkspaceGroups = nextGroups;
    this.recomputeV2Projection();
  }

  private markV2SessionReadLocally(sessionKey: string): void {
    let changed = false;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.key === sessionKey) {
          if (s.sessionId.length > 0) {
            this.v2LocallyUnreadSessionIds.delete(s.sessionId);
          }
          if (s.unread) {
            changed = true;
            nextSessions.push({
              key: s.key,
              kind: s.kind,
              title: s.title,
              subtitle: s.subtitle,
              worktreeId: s.worktreeId,
              worktreeSelector: s.worktreeSelector,
              worktreeName: s.worktreeName,
              worktreePath: s.worktreePath,
              repoName: s.repoName,
              sessionId: s.sessionId,
              terminalHandle: s.terminalHandle,
              tabId: s.tabId,
              paneKey: s.paneKey,
              agent: s.agent,
              status: s.status,
              preview: s.preview,
              updatedAt: s.updatedAt,
              unread: false
            });
          } else {
            nextSessions.push(s);
          }
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (changed) {
      this.v2RawWorkspaceGroups = nextGroups;
      this.recomputeV2Projection();
    }
  }

  private openSessionInPlace(session: NativeSessionSummary, keepDrawerOpen: boolean = false): void {
    if (!keepDrawerOpen) {
      this.closeDrawerAnimated();
    }
    this.showTaskSettingsSheet = false;
    this.showContextMenu = false;
    this.modelOptionsRequest += 1;
    this.loadingModels = false;
    this.teardownSubscriptions();
    this.clearTerminalFlushTimer();
    this.chatSendGeneration += 1;
    this.resetAsyncQuestions();
    this.outboundSendQueue = [];
    this.inFlightOptimisticIds.clear();
    this.sendStatusHint = '';
    this.isSending = false;

    this.isDraftSession = false;
    this.pendingDraftSessionId = '';
    this.pendingDraftSessionHostId = '';
    this.pendingDraftSessionWorktree = '';
    this.pendingDraftSessionTabId = '';
    this.v2HomeState = 'chat';

    this.sessionKind = session.kind;
    this.title = session.title;
    this.worktreeId = session.worktreeId;
    this.worktreeSelector = session.worktreeSelector;
    this.worktreeName = session.worktreeName;
    this.worktreePath = session.worktreePath;
    this.repoName = session.repoName;
    this.sessionId = session.sessionId;
    this.terminalHandle = session.terminalHandle;
    this.agentName = session.agent;
    this.sessionCommittedAgent = session.agent;
    this.pendingSwitchAgent = '';
    this.activeSessionKey = session.key;
    V2DrawerStore.getInstance().setLastOpenedSession(this.sessionRouteParams(session));
    this.subtitle = this.repoName.length > 0 && this.worktreeName.length > 0
      ? `${this.repoName} · ${this.worktreeName}`
      : (this.worktreeName || this.repoName || this.agentName);

    this.messages = [];
    this.rawAgentItems.clear();
    this.liveAssistantStates.clear();
    this.autoFollowBottom = true;
    this.isUserDraggingList = false;
    this.cancelPendingBottomScroll();
    this.expandedCardIds = [];
    this.hasOlder = false;
    this.oldestCursor = null;
    this.setSessionWorking(session.status === 'working', true, false);
    this.terminalRawBuffer = '';
    this.setTerminalDisplayText('');
    this.availableModels = [];
    this.currentModelId = '';
    this.currentModelLabel = '默认模型';
    this.availableEfforts = [];
    this.currentEffort = '';
    this.effortOptionKey = 'effort';
    this.sessionDefaultEfforts = [];
    this.sessionSnapshotModelId = '';
    this.phase = 'loading';
    this.errorMessage = '';

    // Auto mark read on enter
    if (session.unread) {
      this.markV2SessionReadLocally(session.key);
    }
    if (this.rpcClient && this.rpcClient.getSnapshot().state === 'connected') {
      const pk = session.paneKey || (session.sessionId.length > 0 ? `agent-session:${session.sessionId}` : (session.tabId || session.terminalHandle));
      if (pk.length > 0) {
        OrcaNativeService.setSessionsRead(this.rpcClient, [pk], true, Date.now()).catch(() => {});
      }
      this.startActiveSessionStream(this.rpcClient);
    } else {
      this.initSession();
    }
    LocalNotificationService.getInstance().setActiveChatSession(this.sessionId);
  }

  private startDraftSession(targetGroupId: string = V2_DEFAULT_GROUP_ID, preset?: DraftSessionPreset): void {
    this.closeDrawerAnimated();
    this.showTaskSettingsSheet = false;
    this.showNewSessionSheet = false;
    this.showContextMenu = false;
    this.modelOptionsRequest += 1;
    this.loadingModels = false;
    this.teardownSubscriptions();
    this.clearTerminalFlushTimer();
    this.chatSendGeneration += 1;
    this.resetAsyncQuestions();
    this.outboundSendQueue = [];
    this.inFlightOptimisticIds.clear();
    this.sendStatusHint = '';
    this.isSending = false;

    this.isDraftSession = true;
    this.v2HomeState = 'chat';
    this.phase = 'ready';
    this.errorMessage = '';
    this.draftGroupId = targetGroupId.length > 0 ? targetGroupId : V2_DEFAULT_GROUP_ID;
    this.draftAgent = preset?.agentId || this.defaultHostAgentId || 'antigravity';
    this.draftModelExplicitlySelected = preset?.modelExplicitlySelected ?? false;
    this.draftEffortExplicitlySelected = preset?.effortExplicitlySelected ?? false;
    this.pendingDraftSessionId = '';
    this.pendingDraftSessionHostId = '';
    this.pendingDraftSessionWorktree = '';
    this.pendingDraftSessionTabId = '';

    this.sessionKind = 'agent-chat';
    this.title = '新会话';
    this.sessionId = '';
    this.terminalHandle = '';
    this.activeSessionKey = '';
    this.agentName = this.draftAgent;
    this.sessionCommittedAgent = '';
    this.pendingSwitchAgent = '';
    this.messages = [];
    this.rawAgentItems.clear();
    this.liveAssistantStates.clear();
    this.autoFollowBottom = true;
    this.isUserDraggingList = false;
    this.cancelPendingBottomScroll();
    this.expandedCardIds = [];
    this.hasOlder = false;
    this.oldestCursor = null;
    this.isWorking = false;
    this.inputText = '';
    this.pendingAttachments = [];
    this.availableModels = preset?.options.models ?? [];
    this.currentModelId = preset?.options.currentModelId ?? '';
    this.currentModelLabel = preset?.options.currentModelLabel || '默认模型';
    this.effortOptionKey = preset?.options.effortOptionKey || 'effort';
    this.sessionDefaultEfforts = preset?.options.efforts ?? [];
    this.sessionSnapshotModelId = preset?.options.currentModelId ?? '';
    this.availableEfforts = OrcaNativeService.resolveEffortsForModel(
      this.currentModelId,
      this.availableModels,
      this.sessionDefaultEfforts,
      this.sessionSnapshotModelId
    );
    this.currentEffort = OrcaNativeService.resolveEffectiveEffort(
      this.availableModels.find((m: AgentModelOption) => m.id === this.currentModelId),
      this.availableEfforts,
      preset?.options.currentEffort ?? ''
    );
    this.syncDraftWorktreeFields();
    if (!preset) {
      this.loadDraftModels();
    }
    LocalNotificationService.getInstance().setActiveChatSession('');
  }

  private linkedDraftGroup(groupId: string): V2DrawerGroup | null {
    const group = this.findSelectableGroupById(groupId);
    return group && !group.isDefault && !group.isCustom && group.worktreeSelector.length > 0 ? group : null;
  }

  private syncDraftWorktreeFields(): void {
    const grp = this.linkedDraftGroup(this.draftGroupId);
    if (grp) {
      this.worktreeId = grp.worktreeId;
      this.worktreeSelector = grp.worktreeSelector;
      this.worktreeName = grp.worktreeName;
      this.worktreePath = grp.worktreePath;
      this.repoName = grp.repoName;
    } else if (this.v2DefaultWorktree) {
      this.worktreeId = this.v2DefaultWorktree.id;
      this.worktreeSelector = this.v2DefaultWorktree.selector;
      this.worktreeName = this.v2DefaultWorktree.name;
      this.worktreePath = this.v2DefaultWorktree.path;
      this.repoName = this.v2DefaultWorktree.repoName;
    } else {
      this.worktreeId = '';
      this.worktreeSelector = '';
      this.worktreeName = '';
      this.worktreePath = '';
      this.repoName = '';
    }
  }

  private findSelectableGroupById(groupId: string): V2DrawerGroup | null {
    for (let i = 0; i < this.v2SelectableGroups.length; i++) {
      if (this.v2SelectableGroups[i].id === groupId) {
        return this.v2SelectableGroups[i];
      }
    }
    return null;
  }

  private resolveCurrentHeaderGroupId(): string {
    if (this.isDraftSession) {
      return this.draftGroupId.length > 0 ? this.draftGroupId : V2_DEFAULT_GROUP_ID;
    }
    if (this.activeSessionKey.length > 0) {
      const grp = this.v2SessionGroupByKey.get(this.activeSessionKey);
      if (grp) {
        return grp.id;
      }
    }
    if (this.sessionId.length > 0) {
      const grp = this.v2SessionGroupByKey.get(this.sessionId);
      if (grp) {
        return grp.id;
      }
    }
    if (this.worktreeId.length > 0) {
      const grp = this.findSelectableGroupById(this.worktreeId);
      if (grp) {
        return grp.id;
      }
    }
    return V2_DEFAULT_GROUP_ID;
  }

  private resolveCurrentHeaderGroupName(): string {
    const gid = this.resolveCurrentHeaderGroupId();
    const grp = this.findSelectableGroupById(gid);
    if (grp) {
      return grp.name;
    }
    if (gid === V2_DEFAULT_GROUP_ID) {
      return V2_DEFAULT_GROUP_NAME;
    }
    if (this.repoName.length > 0) {
      return this.repoName;
    }
    if (this.worktreeName.length > 0) {
      return this.worktreeName;
    }
    return V2_DEFAULT_GROUP_NAME;
  }

  private handleHeaderNewChatClick(): void {
    if (this.isCurrentBotHome()) {
      return;
    }
    const curGroupId = this.resolveCurrentHeaderGroupId();
    this.startDraftSession(curGroupId);
  }

  private openNewSessionSheet(): void {
    if (this.rpcClient?.getSnapshot().state !== 'connected') {
      return;
    }
    this.newSessionSheetView = 'main';
    this.newSessionGroupId = V2_DEFAULT_GROUP_ID;
    this.newSessionAgents = [];
    this.newSessionAgentId = '';
    this.newSessionModels = [];
    this.newSessionModelId = '';
    this.newSessionModelLabel = '';
    this.newSessionEfforts = [];
    this.newSessionEffort = '';
    this.newSessionEffortKey = 'effort';
    this.newSessionSessionEfforts = [];
    this.newSessionSnapshotModelId = '';
    this.newSessionModelExplicitlySelected = false;
    this.newSessionEffortExplicitlySelected = false;
    this.showNewSessionSheet = true;
    this.loadNewSessionOptions();
  }

  private isCurrentNewSessionRequest(request: number, hostId: string, rpc: OrcaRpcClient): boolean {
    return this.showNewSessionSheet && request === this.newSessionOptionsRequest &&
      hostId === this.hostId && rpc === this.rpcClient;
  }

  private async loadNewSessionOptions(): Promise<void> {
    const request = ++this.newSessionOptionsRequest;
    const hostId = this.hostId;
    const rpc = this.rpcClient;
    this.newSessionLoadState = 'loading';
    this.newSessionError = '';
    if (!rpc || rpc.getSnapshot().state !== 'connected') {
      this.newSessionLoadState = 'error';
      this.newSessionError = '当前主机尚未连接。';
      return;
    }

    try {
      if (this.newSessionAgents.length === 0) {
        const catalog = await OrcaNativeService.loadHostAgents(rpc, this.v2RecentSessions, false, true);
        if (!this.isCurrentNewSessionRequest(request, hostId, rpc)) {
          return;
        }
        if (catalog.agents.length === 0) {
          throw new Error('当前主机没有可用的 Agent。');
        }
        const defaultAgent = catalog.agents.find((agent: HostAgentOption) => agent.id === catalog.defaultAgentId);
        this.newSessionAgents = catalog.agents;
        this.newSessionAgentId = defaultAgent?.id ?? catalog.agents[0].id;
      }

      const worktree = this.linkedDraftGroup(this.newSessionGroupId)?.worktreeSelector ??
        this.v2DefaultWorktree?.selector ?? '';
      const options = await OrcaNativeService.loadSessionOptions(rpc, '', worktree, this.newSessionAgentId, true);
      if (!this.isCurrentNewSessionRequest(request, hostId, rpc)) {
        return;
      }
      const chosen = this.newSessionModelExplicitlySelected
        ? options.models.find((model: AgentModelOption) => model.id === this.newSessionModelId)
        : undefined;
      this.newSessionModels = options.models;
      this.newSessionModelId = chosen?.id ?? options.currentModelId;
      this.newSessionModelLabel = chosen?.label ?? options.currentModelLabel;
      this.newSessionModelExplicitlySelected = chosen !== undefined;
      this.newSessionEffortKey = options.effortOptionKey || 'effort';
      this.newSessionSessionEfforts = options.efforts;
      this.newSessionSnapshotModelId = options.currentModelId;
      const activeModel = this.newSessionModels.find((m: AgentModelOption) => m.id === this.newSessionModelId);
      this.newSessionEfforts = OrcaNativeService.resolveEffortsForModel(
        this.newSessionModelId,
        this.newSessionModels,
        this.newSessionSessionEfforts,
        this.newSessionSnapshotModelId
      );
      const preferredEffort = this.newSessionEffortExplicitlySelected ? this.newSessionEffort : options.currentEffort;
      this.newSessionEffort = OrcaNativeService.resolveEffectiveEffort(
        activeModel,
        this.newSessionEfforts,
        preferredEffort
      );
      if (this.newSessionEffortExplicitlySelected && this.newSessionEffort !== preferredEffort) {
        this.newSessionEffortExplicitlySelected = false;
      }
      this.newSessionLoadState = 'ready';
    } catch (e) {
      if (this.isCurrentNewSessionRequest(request, hostId, rpc)) {
        this.newSessionLoadState = 'error';
        this.newSessionError = (e as Error).message || '暂时无法读取桌面端设置。';
      }
    }
  }

  private selectNewSessionGroup(groupId: string): void {
    this.newSessionSheetView = 'main';
    if (this.newSessionGroupId !== groupId) {
      this.newSessionGroupId = groupId;
      this.loadNewSessionOptions();
    }
  }

  private selectNewSessionAgent(agentId: string): void {
    this.newSessionSheetView = 'main';
    if (this.newSessionAgentId !== agentId) {
      this.newSessionAgentId = agentId;
      this.newSessionModelExplicitlySelected = false;
      this.newSessionEffortExplicitlySelected = false;
      this.newSessionEffort = '';
      this.newSessionEfforts = [];
      this.loadNewSessionOptions();
    }
  }

  private selectNewSessionModel(model: AgentModelOption): void {
    this.newSessionModelId = model.id;
    this.newSessionModelLabel = model.label;
    this.newSessionModelExplicitlySelected = true;
    this.newSessionEfforts = OrcaNativeService.resolveEffortsForModel(
      model.id,
      this.newSessionModels,
      this.newSessionSessionEfforts,
      this.newSessionSnapshotModelId
    );
    const nextEffort = OrcaNativeService.resolveEffectiveEffort(model, this.newSessionEfforts, this.newSessionEffort);
    if (nextEffort !== this.newSessionEffort) {
      this.newSessionEffortExplicitlySelected = false;
    }
    this.newSessionEffort = nextEffort;
    this.newSessionSheetView = 'main';
  }

  private selectNewSessionEffort(effort: AgentEffortOption): void {
    this.newSessionEffort = effort.value;
    this.newSessionEffortExplicitlySelected = true;
    this.newSessionSheetView = 'main';
  }

  private confirmNewSession(): void {
    if (this.newSessionLoadState !== 'ready') {
      return;
    }
    if (this.rpcClient?.getSnapshot().state !== 'connected') {
      this.newSessionLoadState = 'error';
      this.newSessionError = '当前主机尚未连接。';
      return;
    }
    if (this.newSessionGroupId !== V2_DEFAULT_GROUP_ID && !this.findSelectableGroupById(this.newSessionGroupId)) {
      this.selectNewSessionGroup(V2_DEFAULT_GROUP_ID);
      return;
    }
    this.startDraftSession(this.newSessionGroupId, {
      agentId: this.newSessionAgentId,
      options: {
        currentModelId: this.newSessionModelId,
        currentModelLabel: this.newSessionModelLabel,
        models: this.newSessionModels,
        effortOptionKey: this.newSessionEffortKey,
        currentEffort: this.newSessionEffort,
        efforts: this.newSessionEfforts
      },
      modelExplicitlySelected: this.newSessionModelExplicitlySelected,
      effortExplicitlySelected: this.newSessionEffortExplicitlySelected
    });
  }

  private applyLoadedHostAgents(agents: HostAgentOption[], defaultId: string): void {
    if (agents.length > 0) {
      this.availableHostAgents = agents;
    }
    if (defaultId.length > 0) {
      this.defaultHostAgentId = defaultId;
    } else if (this.availableHostAgents.length > 0) {
      this.defaultHostAgentId = this.availableHostAgents[0].id;
    }
    if (this.isDraftSession && this.availableHostAgents.length > 0) {
      const currentSupported = this.availableHostAgents.some(
        (a: HostAgentOption) => a.id.toLowerCase() === this.draftAgent.toLowerCase()
      );
      if (!currentSupported) {
        this.draftAgent = this.defaultHostAgentId;
        this.agentName = this.draftAgent;
        this.draftModelExplicitlySelected = false;
        this.draftEffortExplicitlySelected = false;
        this.pendingDraftSessionId = '';
        this.availableModels = [];
        this.currentModelId = '';
        this.currentModelLabel = '默认模型';
        this.availableEfforts = [];
        this.currentEffort = '';
        this.effortOptionKey = 'effort';
        this.sessionDefaultEfforts = [];
        this.sessionSnapshotModelId = '';
        this.loadDraftModels();
      }
    }
  }

  private async ensureHostAgentsLoaded(force: boolean = false): Promise<void> {
    if (!this.rpcClient || this.rpcClient.getSnapshot().state !== 'connected') {
      return;
    }
    if (!force && this.availableHostAgents.length > 0) {
      return;
    }
    const reqHostId = this.hostId;
    this.loadingHostAgents = true;
    try {
      const catalog = await OrcaNativeService.loadHostAgents(this.rpcClient, this.v2RecentSessions, force);
      if (this.hostId === reqHostId) {
        this.applyLoadedHostAgents(catalog.agents, catalog.defaultAgentId);
      }
    } catch {
      // keep existing list
    } finally {
      if (this.hostId === reqHostId) {
        this.loadingHostAgents = false;
      }
    }
  }

  private canSwitchSessionAgent(): boolean {
    return this.isDraftSession || (this.sessionKind === 'agent-chat' && this.sessionId.length > 0);
  }

  private activeDisplayedAgent(): string {
    if (this.isDraftSession) {
      return this.draftAgent;
    }
    if (this.pendingSwitchAgent.length > 0) {
      return this.pendingSwitchAgent;
    }
    return this.agentName;
  }

  private updateLocalSessionAgentInGroups(targetSessionId: string, newAgent: string): void {
    if (targetSessionId.length === 0 || newAgent.trim().length === 0) {
      return;
    }
    const nextGroups: NativeWorkspaceGroup[] = [];
    let changed = false;
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.sessionId === targetSessionId && s.agent !== newAgent) {
          changed = true;
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: s.title,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: newAgent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread: s.unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    if (changed) {
      this.v2RawWorkspaceGroups = nextGroups;
      this.recomputeV2Projection();
    }
  }

  private openTaskSettingsSheet(): void {
    this.taskSheetView = 'main';
    this.showTaskSettingsSheet = true;
    if (this.canSwitchSessionAgent()) {
      this.ensureHostAgentsLoaded(false);
    }
  }

  private switchDraftHost(targetHostId: string): void {
    if (targetHostId === this.hostId) {
      this.taskSheetView = 'main';
      return;
    }
    // Preserve draft text & attachments, reset to new host's default group!
    this.draftGroupId = V2_DEFAULT_GROUP_ID;
    this.draftModelExplicitlySelected = false;
    this.draftEffortExplicitlySelected = false;
    this.taskSheetView = 'main';
    this.selectAndConnectHost(targetHostId, true);
  }

  private selectDraftGroup(groupId: string): void {
    if (this.draftGroupId !== groupId) {
      this.draftGroupId = groupId;
      this.pendingDraftSessionId = '';
      this.syncDraftWorktreeFields();
      this.loadDraftModels();
    }
    this.taskSheetView = 'main';
  }

  private selectSessionAgent(agent: string): void {
    if (this.isDraftSession) {
      if (this.draftAgent !== agent) {
        this.draftAgent = agent;
        this.agentName = agent;
        this.draftModelExplicitlySelected = false;
        this.draftEffortExplicitlySelected = false;
        this.pendingDraftSessionId = '';
        this.availableModels = [];
        this.currentModelId = '';
        this.currentModelLabel = '默认模型';
        this.availableEfforts = [];
        this.currentEffort = '';
        this.effortOptionKey = 'effort';
        this.sessionDefaultEfforts = [];
        this.sessionSnapshotModelId = '';
        this.loadDraftModels();
      }
      this.taskSheetView = 'main';
      return;
    }
    if (!this.canSwitchSessionAgent()) {
      this.taskSheetView = 'main';
      return;
    }
    const prevKey = V2WorkspaceHelper.sessionAgentKey(this.activeDisplayedAgent());
    const nextKey = V2WorkspaceHelper.sessionAgentKey(agent);
    if (prevKey !== nextKey) {
      const committedKey = V2WorkspaceHelper.sessionAgentKey(this.sessionCommittedAgent);
      this.pendingSwitchAgent = nextKey === committedKey ? '' : agent;
      this.agentName = agent;
      this.availableModels = [];
      this.currentModelId = '';
      this.currentModelLabel = '默认模型';
      this.availableEfforts = [];
      this.currentEffort = '';
      this.effortOptionKey = 'effort';
      this.sessionDefaultEfforts = [];
      this.sessionSnapshotModelId = '';
      this.loadSessionModels();
      const displayName = V2WorkspaceHelper.formatAgentDisplayName(agent);
      this.showToast(
        this.pendingSwitchAgent.length > 0
          ? `已切换为 ${displayName}，下条消息起生效`
          : `已恢复为 ${displayName}`
      );
    }
    this.taskSheetView = 'main';
  }

  private handleConfirmCreateGroup(): void {
    const trimmed = this.newGroupNameInput.trim();
    if (trimmed.length === 0) {
      this.newGroupError = '请输入分组名称';
      return;
    }
    if (V2WorkspaceHelper.isDuplicateGroupName(trimmed, this.v2SelectableGroups)) {
      this.newGroupError = '已存在同名分组，请更换名称';
      return;
    }
    const created = V2DrawerStore.getInstance().addCustomGroup(this.hostId, trimmed);
    this.recomputeV2Projection();
    this.draftGroupId = created.id;
    this.pendingDraftSessionId = '';
    this.syncDraftWorktreeFields();
    this.showCreateGroupModal = false;
    this.newGroupNameInput = '';
    this.newGroupError = '';
    this.taskSheetView = 'main';
    this.showToast(`已创建并选中「${created.name}」`);
  }

  // ─── Drawer Interactions (Pin / Rename / Delete / Remove Group / Host Manage) ──

  private isDrawerSessionPinned(sessionKey: string): boolean {
    const meta = V2DrawerStore.getInstance().getHostMeta(this.hostId);
    return V2DrawerStore.getInstance().isSessionPinned(meta, sessionKey);
  }

  private toggleRecentSection(): void {
    this.v2RecentExpanded = !this.v2RecentExpanded;
    const meta = V2DrawerStore.getInstance().getHostMeta(this.hostId);
    meta.recentExpanded = this.v2RecentExpanded;
    V2DrawerStore.getInstance().saveHostMeta(this.hostId, meta);
  }

  private toggleGroupsSection(): void {
    this.v2GroupsExpanded = !this.v2GroupsExpanded;
    const meta = V2DrawerStore.getInstance().getHostMeta(this.hostId);
    meta.groupsExpanded = this.v2GroupsExpanded;
    V2DrawerStore.getInstance().saveHostMeta(this.hostId, meta);
  }

  private toggleDrawerGroupExpanded(groupId: string): void {
    V2DrawerStore.getInstance().toggleGroupExpanded(this.hostId, groupId);
    this.recomputeV2Projection();
  }

  private openSessionContextMenu(session: NativeSessionSummary): void {
    this.v2SuppressRowClickUntil = Date.now() + 450;
    this.contextMenuKind = 'session';
    this.contextHostId = this.hostId;
    this.contextSession = session;
    this.contextGroup = null;
    this.showContextMenu = true;
  }

  private openGroupContextMenu(group: V2DrawerGroup): void {
    this.v2SuppressRowClickUntil = Date.now() + 450;
    this.contextMenuKind = 'group';
    this.contextHostId = this.hostId;
    this.contextGroup = group;
    this.contextSession = null;
    this.showContextMenu = true;
  }

  private removeV2SessionByKey(sessionKey: string): void {
    if (sessionKey.length === 0) {
      return;
    }
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: g.sessions.filter((s: NativeSessionSummary) => s.key !== sessionKey),
        expanded: g.expanded
      });
    }
    this.v2RawWorkspaceGroups = nextGroups;
    this.recomputeV2Projection();
  }

  private updateV2SessionTitleLocally(sessionKey: string, newTitle: string): void {
    if (sessionKey.length === 0 || newTitle.length === 0) {
      return;
    }
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.key === sessionKey) {
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: newTitle,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: s.agent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread: s.unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    this.v2RawWorkspaceGroups = nextGroups;
    this.recomputeV2Projection();
  }

  private setV2SessionUnreadLocally(sessionKey: string, unread: boolean): void {
    if (sessionKey.length === 0) {
      return;
    }
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      const nextSessions: NativeSessionSummary[] = [];
      for (let j = 0; j < g.sessions.length; j++) {
        const s = g.sessions[j];
        if (s.key === sessionKey) {
          if (s.sessionId.length > 0) {
            if (unread) {
              this.v2LocallyUnreadSessionIds.add(s.sessionId);
            } else {
              this.v2LocallyUnreadSessionIds.delete(s.sessionId);
            }
          }
          nextSessions.push({
            key: s.key,
            kind: s.kind,
            title: s.title,
            subtitle: s.subtitle,
            worktreeId: s.worktreeId,
            worktreeSelector: s.worktreeSelector,
            worktreeName: s.worktreeName,
            worktreePath: s.worktreePath,
            repoName: s.repoName,
            sessionId: s.sessionId,
            terminalHandle: s.terminalHandle,
            tabId: s.tabId,
            paneKey: s.paneKey,
            agent: s.agent,
            status: s.status,
            preview: s.preview,
            updatedAt: s.updatedAt,
            unread
          });
        } else {
          nextSessions.push(s);
        }
      }
      nextGroups.push({
        worktreeId: g.worktreeId,
        worktreeSelector: g.worktreeSelector,
        repoName: g.repoName,
        worktreeName: g.worktreeName,
        branch: g.branch,
        worktreePath: g.worktreePath,
        sessions: nextSessions,
        expanded: g.expanded
      });
    }
    this.v2RawWorkspaceGroups = nextGroups;
    this.recomputeV2Projection();
  }

  private handleContextToggleUnread(): void {
    if (this.contextMenuKind !== 'session' || !this.contextSession) {
      return;
    }
    const target = this.contextSession;
    const nextUnread = !target.unread;
    this.showContextMenu = false;
    this.setV2SessionUnreadLocally(target.key, nextUnread);
    if (this.rpcClient) {
      const pk = target.paneKey ||
        (target.sessionId.length > 0 ? `agent-session:${target.sessionId}` : (target.tabId || target.terminalHandle));
      if (pk.length > 0) {
        OrcaNativeService.setSessionsRead(this.rpcClient, [pk], !nextUnread, Date.now()).catch(() => {});
      }
    }
    this.showToast(nextUnread ? '已标记为未读' : '已标记为已读');
  }

  private handleContextTogglePin(): void {
    if (this.contextMenuKind === 'session' && this.contextSession) {
      const pinned = V2DrawerStore.getInstance().toggleSessionPin(this.hostId, this.contextSession.key);
      this.recomputeV2Projection();
      this.showContextMenu = false;
      this.showToast(pinned ? '已置顶会话' : '已取消置顶');
    } else if (this.contextMenuKind === 'group' && this.contextGroup) {
      const pinned = V2DrawerStore.getInstance().toggleGroupPin(this.hostId, this.contextGroup.id);
      this.recomputeV2Projection();
      this.showContextMenu = false;
      this.showToast(pinned ? '已置顶分组' : '已取消置顶');
    }
  }

  private openContextRenameModal(): void {
    this.renameError = '';
    if (this.contextMenuKind === 'session' && this.contextSession) {
      this.renameTargetKind = 'session';
      this.renameInputText = this.contextSession.title;
      this.showContextMenu = false;
      this.showRenameModal = true;
    } else if (this.contextMenuKind === 'group' && this.contextGroup && !this.contextGroup.isDefault) {
      this.renameTargetKind = 'group';
      this.renameInputText = this.contextGroup.name;
      this.showContextMenu = false;
      this.showRenameModal = true;
    }
  }

  private async handleConfirmRenameModal(): Promise<void> {
    if (this.isMutatingDrawerItem) {
      return;
    }
    const trimmed = this.renameInputText.trim();
    if (trimmed.length === 0) {
      this.renameError = this.renameTargetKind === 'session' ? '请输入新的会话名称' : '请输入分组名称';
      return;
    }
    if (this.renameTargetKind === 'group' && this.contextGroup) {
      if (V2WorkspaceHelper.isDuplicateGroupName(trimmed, this.v2SelectableGroups, this.contextGroup.id)) {
        this.renameError = '已存在同名分组';
        return;
      }
      V2DrawerStore.getInstance().renameGroup(this.hostId, this.contextGroup.id, trimmed);
      this.recomputeV2Projection();
      this.showRenameModal = false;
      this.renameError = '';
      this.showToast('已重命名分组');
      return;
    }
    if (this.renameTargetKind === 'session' && this.contextSession) {
      if (!this.rpcClient) {
        this.renameError = '当前主机未连接';
        return;
      }
      const target = this.contextSession;
      this.isMutatingDrawerItem = true;
      this.renameError = '';
      try {
        await OrcaNativeService.renameSession(this.rpcClient, target, trimmed);
        if (target.sessionId.length > 0) {
          this.v2ConvNameBySessionId.set(target.sessionId, trimmed);
        }
        if (!this.isDraftSession && (
          this.activeSessionKey === target.key ||
          (target.sessionId.length > 0 && this.sessionId === target.sessionId) ||
          (target.terminalHandle.length > 0 && this.terminalHandle === target.terminalHandle)
        )) {
          this.title = trimmed;
        }
        this.updateV2SessionTitleLocally(target.key, trimmed);
        this.v2RawWorkspaceGroups = this.mergeLiveStatusIntoV2Groups(this.v2RawWorkspaceGroups);
        this.recomputeV2Projection();
        this.showRenameModal = false;
        this.showToast(target.kind === 'terminal' ? '已重命名终端' : '已重命名会话');
        this.refreshV2Workspaces(true);
      } catch (e) {
        this.renameError = `重命名失败：${(e as Error).message}`;
      } finally {
        this.isMutatingDrawerItem = false;
      }
    }
  }

  private async handleConfirmDeleteSession(): Promise<void> {
    if (!this.rpcClient || !this.contextSession || this.isMutatingDrawerItem) {
      return;
    }
    const rpc = this.rpcClient;
    const hostId = this.hostId;
    const target = this.contextSession;
    const isTerminal = target.kind === 'terminal' || target.sessionId.length === 0;
    this.isMutatingDrawerItem = true;
    try {
      if (isTerminal) {
        await OrcaNativeService.closeSessionTab(rpc, target);
      } else {
        await OrcaNativeService.deleteAgentSession(rpc, target);
      }
      const removedSessionIds = target.sessionId.length > 0 ? [target.sessionId] : [];
      V2DrawerStore.getInstance().forgetLastOpenedSession(hostId, removedSessionIds, target.terminalHandle);
      if (this.hostId !== hostId) {
        return;
      }
      if (!isTerminal && removedSessionIds.length > 0) {
        this.v2LiveStatusBySessionId.delete(target.sessionId);
        this.v2ConvNameBySessionId.delete(target.sessionId);
        this.removeV2SessionsByIds(removedSessionIds);
      }
      this.removeV2SessionByKey(target.key);
      const deletedActive = !this.isDraftSession && (
        this.activeSessionKey === target.key ||
        (target.sessionId.length > 0 && this.sessionId === target.sessionId) ||
        (target.terminalHandle.length > 0 && this.terminalHandle === target.terminalHandle)
      );
      this.showDeleteSessionModal = false;
      this.contextSession = null;
      this.showToast(isTerminal ? '已关闭终端' : '已删除会话');
      if (deletedActive) {
        this.openAfterSessionRemoved();
      }
      this.refreshV2Workspaces(true);
    } catch (e) {
      this.showToast(`${isTerminal ? '关闭终端失败' : '删除失败'}：${(e as Error).message}`);
    } finally {
      this.isMutatingDrawerItem = false;
    }
  }

  private openAfterSessionRemoved(): void {
    const next = V2WorkspaceHelper.pickMostRecentSession(this.v2RecentSessions);
    if (next) {
      this.openSessionInPlace(next);
      return;
    }
    this.teardownSubscriptions();
    this.clearTerminalFlushTimer();
    this.sessionId = '';
    this.terminalHandle = '';
    this.activeSessionKey = '';
    this.v2HomeState = 'no-sessions';
    this.phase = 'ready';
    this.title = '暂无会话';
    LocalNotificationService.getInstance().setActiveChatSession('');
  }

  private async handleContextHideGroup(): Promise<void> {
    if (this.savingVisibility || !this.contextGroup || this.contextGroup.isDefault || this.contextHostId !== this.hostId) {
      return;
    }
    const hostId = this.hostId;
    const gid = this.contextGroup.id;
    this.savingVisibility = true;
    try {
      await V2DrawerStore.getInstance().setGroupHidden(hostId, gid, true);
      if (hostId !== this.hostId) {
        return;
      }
      this.recomputeV2Projection();
      if (this.isDraftSession && this.draftGroupId === gid) {
        this.draftGroupId = V2_DEFAULT_GROUP_ID;
        this.syncDraftWorktreeFields();
      }
      this.showHideGroupModal = false;
      this.contextGroup = null;
      this.showToast('已隐藏分组，可在「已隐藏」中恢复');
    } catch {
      if (hostId === this.hostId) {
        this.showToast('隐藏分组失败，请重试');
      }
    } finally {
      this.savingVisibility = false;
    }
  }

  private async handleContextHideSession(): Promise<void> {
    const session = this.contextSession;
    const hostId = this.hostId;
    if (this.savingVisibility || !session || this.contextHostId !== hostId) {
      return;
    }
    this.showContextMenu = false;
    this.savingVisibility = true;
    try {
      const store = V2DrawerStore.getInstance();
      const meta = store.readHostMeta(hostId);
      const overrideId = store.getSessionGroupOverride(meta, session.key, session.sessionId);
      const group = this.v2SessionGroupByKey.get(session.key);
      const groupId = group && (!group.isDefault || overrideId === V2_DEFAULT_GROUP_ID) ? group.id
        : (overrideId || session.worktreeId || session.worktreeSelector);
      const rawGroup = this.v2RawWorkspaceGroups.find((item: NativeWorkspaceGroup) =>
        V2WorkspaceHelper.getWorktreeGroupId(item) === groupId);
      const record: V2HiddenSession = {
        id: V2WorkspaceHelper.getHiddenSessionId(session),
        title: session.title,
        groupId,
        groupName: meta.renamedGroups[groupId] || (rawGroup ? V2WorkspaceHelper.formatWorktreeGroupBaseName(rawGroup)
          : (group?.name || V2_DEFAULT_GROUP_NAME))
      };
      await store.setSessionHidden(hostId, record.id, record);
      if (hostId === this.hostId) {
        this.recomputeV2Projection();
        this.showToast('已隐藏会话，可在「已隐藏」中恢复');
      }
    } catch {
      if (hostId === this.hostId) {
        this.showToast('隐藏会话失败，请重试');
      }
    } finally {
      this.savingVisibility = false;
    }
  }

  private openHiddenItemsSheet(): void {
    this.hiddenItemKind = 'group';
    this.hiddenItemsNotice = '';
    this.hiddenRestoreErrorId = '';
    this.showHiddenItemsSheet = true;
    this.loadHiddenItems();
  }

  private async loadHiddenItems(): Promise<void> {
    const hostId = this.hostId;
    const request = ++this.hiddenItemsLoadVersion;
    this.hiddenItemsPhase = 'loading';
    try {
      await V2DrawerStore.getInstance().loadHostMeta(hostId);
      if (request === this.hiddenItemsLoadVersion && hostId === this.hostId) {
        this.recomputeV2Projection();
        this.hiddenItemsPhase = 'ready';
      }
    } catch {
      if (request === this.hiddenItemsLoadVersion && hostId === this.hostId) {
        this.hiddenItemsPhase = 'error';
      }
    }
  }

  private async restoreHiddenItem(id: string): Promise<void> {
    const kind = this.hiddenItemKind;
    const items = kind === 'group' ? this.v2HiddenGroups : this.v2HiddenSessions;
    const item = items.find((entry: V2HiddenDrawerItem) => entry.id === id);
    if (!item || this.savingVisibility || this.hiddenItemsPhase !== 'ready') {
      return;
    }
    const hostId = this.hostId;
    const store = V2DrawerStore.getInstance();
    this.hiddenItemsNotice = '';
    this.hiddenRestoreErrorId = '';
    this.savingVisibility = true;
    try {
      if (kind === 'group') {
        await store.setGroupHidden(hostId, id, false);
      } else {
        await store.setSessionHidden(hostId, id);
      }
      if (hostId !== this.hostId) {
        return;
      }
      if (kind === 'group') {
        this.v2GroupsExpanded = store.getHostMeta(hostId).groupsExpanded;
      }
      this.recomputeV2Projection();
      if (this.hiddenItemKind === kind) {
        this.hiddenItemsNotice = kind === 'group' ? '已取消隐藏分组'
          : (item.groupHidden ? '会话已回到「最近」，所属分组仍隐藏' : '已取消隐藏会话');
      }
    } catch {
      if (hostId === this.hostId && kind === this.hiddenItemKind) {
        this.hiddenRestoreErrorId = id;
      }
    } finally {
      this.savingVisibility = false;
    }
  }

  private async handleConfirmRemoveHost(): Promise<void> {
    const target = this.hostPendingDelete;
    if (!target) {
      return;
    }
    this.hostPendingDelete = null;
    HostSessionManager.getInstance().disconnectHostIfActive(target.id);
    await HostStore.getInstance().removeHost(target.id);
    V2DrawerStore.getInstance().clearHostMeta(target.id);
    this.v2Hosts = HostStore.getInstance().getHosts();
    this.showToast(`已移除主机「${target.name}」`);
    if (this.v2Hosts.length === 0) {
      this.showHostPickerSheet = false;
      this.hostManageMode = false;
      this.closeDrawerAnimated(true);
      this.hostId = '';
      this.resetBotsHost('');
      this.v2HostName = '未配对主机';
      this.v2RecentSessions = [];
      this.v2DrawerGroups = [];
      this.v2HiddenGroups = [];
      this.v2HiddenSessions = [];
      this.v2SelectableGroups = [];
      this.v2HomeState = 'empty-hosts';
      return;
    }
    if (target.id === this.hostId) {
      this.selectAndConnectHost(this.v2Hosts[0].id, false);
    }
  }

  private hostConnectionCaption(): string {
    if (this.v2Hosts.length === 0 || this.hostId.length === 0) {
      return '未配对';
    }
    const state = this.resolveHostBadgeState(false);
    if (state === 'connecting') {
      return '连接中…';
    }
    if (state === 'offline') {
      return '离线';
    }
    if (this.v2ActivePath === 'relay') {
      return this.v2ViaProxy ? 'Cloud Relay（代理） · 在线' : 'Cloud Relay · 在线';
    }
    if (this.v2EndpointScope === 'public') {
      return this.v2ViaProxy ? '远程主机（代理） · 在线' : '远程主机 · 在线';
    }
    return '局域网 · 在线';
  }

  private isProxySpecificOfflineError(): boolean {
    if (!isProxyConfigUsable(ProxyRoutingPolicy.getInstance().getConfig())) {
      return false;
    }
    return this.v2LastConnectErrorCode === 'proxy_auth_failed' ||
      this.v2LastConnectErrorCode === 'proxy_unreachable' ||
      this.v2LastConnectErrorCode === 'proxy_protocol_error' ||
      this.v2LastConnectErrorCode === 'target_unreachable_via_proxy';
  }

  private proxyOfflineErrorTitle(): string {
    if (this.v2LastConnectErrorCode === 'proxy_auth_failed') {
      return '代理身份验证失败';
    }
    if (this.v2LastConnectErrorCode === 'proxy_protocol_error') {
      return '代理协议握手异常';
    }
    if (this.v2LastConnectErrorCode === 'target_unreachable_via_proxy') {
      return '中继服务器经代理不可达';
    }
    return '无法连接到代理服务器';
  }

  private proxyOfflineErrorDesc(): string {
    if (this.v2LastConnectErrorCode === 'proxy_auth_failed') {
      return '代理用户名或密码有误，请检查凭据后重试。';
    }
    if (this.v2LastConnectErrorCode === 'proxy_protocol_error') {
      return '请核对协议类型（HTTP / HTTPS / SOCKS5）及代理服务器证书配置。';
    }
    if (this.v2LastConnectErrorCode === 'target_unreachable_via_proxy') {
      return '代理服务器已连通，但无法访问中继服务，请切换节点或稍后重试。';
    }
    return '请检查代理地址、端口或当前网络是否可用。';
  }

  private getDisplayedRecentSessions(): NativeSessionSummary[] {
    if (this.v2ShowMoreRecent || this.v2RecentSessions.length <= 5) {
      return this.v2RecentSessions;
    }
    return this.v2RecentSessions.slice(0, 5);
  }

  private startActiveSessionStream(rpc: OrcaRpcClient): void {
    if (this.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
      this.refreshBotSideTitle(rpc);
      this.startAgentChatStream(rpc);
      this.loadSessionModels();
    } else if (this.terminalHandle.length > 0) {
      this.sessionKind = 'terminal';
      this.startTerminalStream(rpc).catch((e: Error) => {
        this.phase = 'error';
        this.errorMessage = e.message;
      });
    } else {
      this.phase = 'error';
      this.errorMessage = '该会话缺少有效的 sessionId 或 terminalHandle';
    }
  }

  private async initSession(preserveView: boolean = false): Promise<void> {
    if (this.v2HostConnectionInFlight) {
      return;
    }
    if (this.isDraftSession && !preserveView) {
      this.phase = 'ready';
      return;
    }
    const hostId = this.hostId;
    const loadToken = ++this.v2HostLoadToken;
    this.v2HostConnectionInFlight = true;
    this.stopTerminalScreenSync();
    this.unsubscribeActiveSession();
    if (!preserveView) {
      this.resetCapsuleIndicator();
      this.phase = 'loading';
      this.errorMessage = '';
    }

    try {
      const manager = HostSessionManager.getInstance();
      let rpc = manager.getActiveRpc(hostId);
      let workspaceNeedsRefresh = false;
      if (!rpc || rpc.getSnapshot().state !== 'connected') {
        this.teardownHostWorkspaceSubscriptions();
        this.rpcClient = null;
        this.connectionState = 'reconnecting';
        const bundle = await manager.ensureConnected(hostId);
        if (loadToken !== this.v2HostLoadToken) {
          return;
        }
        rpc = bundle.rpc;
        this.attachHostConnection(bundle.host, bundle.rpc);
        workspaceNeedsRefresh = true;
      } else if (this.rpcClient !== rpc) {
        this.teardownHostWorkspaceSubscriptions();
        const hostRec = manager.getActiveHost(hostId);
        if (hostRec) {
          this.attachHostConnection(hostRec, rpc);
          workspaceNeedsRefresh = true;
        }
      }
      if (workspaceNeedsRefresh) {
        this.startV2WorkspaceSubscriptions();
        this.refreshV2Workspaces(true);
      }
      if (!this.isDraftSession) {
        if (preserveView) {
          this.resubscribeActiveStream();
        } else {
          this.startActiveSessionStream(rpc);
        }
      }
    } catch (e) {
      if (loadToken === this.v2HostLoadToken) {
        this.connectionState = 'disconnected';
        if (this.phase === 'loading' || !preserveView) {
          this.phase = 'error';
          this.errorMessage = (e as Error).message;
        }
      }
    } finally {
      if (loadToken === this.v2HostLoadToken) {
        this.v2HostConnectionInFlight = false;
      }
    }
  }

  private resubscribeActiveStream(): void {
    if (!this.rpcClient) {
      return;
    }
    this.unsubscribeActiveSession();
    if (this.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
      this.startAgentChatStream(this.rpcClient, this.phase === 'ready');
    } else if (this.terminalHandle.length > 0) {
      this.startTerminalStream(this.rpcClient, false).catch(() => {});
    }
  }

  private startAgentChatStream(rpc: OrcaRpcClient, preserveScroll: boolean = false): void {
    this.activeSubId = OrcaNativeService.subscribeAgentSession(rpc, this.sessionId, {
      onSnapshot: (snap: AgentSessionSnapshotResult) => {
        if (this.asyncAnswerEpoch.length > 0 && this.asyncAnswerEpoch !== snap.epoch) {
          this.resetAsyncQuestions();
        }
        this.asyncAnswerEpoch = snap.epoch;
        this.currentFence = snap.fence;
        this.oldestCursor = snap.oldestCursor;
        this.hasOlder = snap.hasOlder;
        this.rawAgentItems.clear();
        for (let i = 0; i < snap.items.length; i++) {
          this.rawAgentItems.set(snap.items[i].id, snap.items[i]);
        }
        this.rebuildDisplayedAgentMessages();
        this.phase = 'ready';
        this.setSessionWorking(snap.isWorking, true, false);
        if (!preserveScroll) {
          this.scrollToBottom(true);
        }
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
          this.setSessionWorking(isWorking, false, false);
        }
        if (batchItems.length > 0 || removedIds.length > 0) {
          this.mergeAgentBatch(batchItems, removedIds);
          if (this.autoFollowBottom && !this.isUserDraggingList) {
            this.scrollToBottom(false);
          }
        }
      },
      onConversationName: (name: string) => {
        if (name.length > 0) {
          this.title = name;
        }
      },
      onSendReceipts: (receipts: AgentSendReceipt[]) => {
        if (this.asyncAnswerOperationId.length === 0) {
          return;
        }
        const receipt = receipts.find((item: AgentSendReceipt) => item.operationId === this.asyncAnswerOperationId);
        if (receipt !== undefined) {
          this.applyAsyncAnswerReceipt(receipt);
        }
      },
      onQueuedAnswers: (texts: string[]) => {
        this.queuedAsyncAnswers = texts;
      },
      onEnd: (_reason: string) => {
        this.setSessionWorking(false, false, true);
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

  private setTerminalDisplayText(text: string): boolean {
    if (text === this.terminalRawText && (text.length === 0 ? this.terminalSegments.length === 0 : this.terminalSegments.length > 0)) {
      return false;
    }
    this.terminalRawText = text;
    this.terminalSegments = text.length > 0 ? TerminalTranscriptParser.tokenizeWithLinks(text) : [];
    this.terminalSegmentsVersion += 1;
    return true;
  }

  private applyTerminalScreenText(rawScreen: string): boolean {
    if (rawScreen.length === 0) {
      return false;
    }
    const trimmedBuf = rawScreen.length > 64000 ? rawScreen.slice(rawScreen.length - 64000) : rawScreen;
    if (trimmedBuf === this.terminalRawBuffer) {
      return false;
    }
    this.terminalRawBuffer = trimmedBuf;
    const stripped = TerminalTranscriptParser.stripAnsi(trimmedBuf);
    const displayText = stripped.length > 0 ? stripped : rawScreen.trim();
    const changed = this.setTerminalDisplayText(displayText);
    this.terminalLastOutputAt = Date.now();
    return changed;
  }

  private stopTerminalScreenSync(): void {
    this.terminalSyncGen += 1;
    if (this.terminalPollTimer >= 0) {
      clearTimeout(this.terminalPollTimer);
      this.terminalPollTimer = -1;
    }
    this.terminalReadInFlight = false;
  }

  private startTerminalScreenSync(fastWindowMs: number = 0, immediate: boolean = false): void {
    if (fastWindowMs > 0) {
      this.terminalFastPollUntil = Math.max(this.terminalFastPollUntil, Date.now() + fastWindowMs);
    }
    if (
      !this.pageIsForeground ||
      this.sessionKind !== 'terminal' ||
      this.isDraftSession ||
      this.terminalHandle.length === 0
    ) {
      return;
    }
    if (this.terminalPollTimer >= 0) {
      if (!immediate) {
        return;
      }
      clearTimeout(this.terminalPollTimer);
      this.terminalPollTimer = -1;
    }
    const gen = this.terminalSyncGen;
    const delay = immediate ? 180 : (Date.now() < this.terminalFastPollUntil ? 1200 : 3500);
    this.terminalPollTimer = setTimeout(() => {
      this.terminalPollTimer = -1;
      this.runTerminalScreenSyncTick(gen);
    }, delay);
  }

  private async runTerminalScreenSyncTick(gen: number): Promise<void> {
    if (
      gen !== this.terminalSyncGen ||
      !this.pageIsForeground ||
      this.sessionKind !== 'terminal' ||
      this.isDraftSession ||
      this.terminalHandle.length === 0
    ) {
      return;
    }
    const rpc = this.rpcClient;
    if (!rpc || rpc.getSnapshot().state !== 'connected') {
      return;
    }
    if (!this.terminalReadInFlight) {
      this.terminalReadInFlight = true;
      const targetHandle = this.terminalHandle;
      try {
        const screen = await OrcaNativeService.readTerminalScreen(rpc, targetHandle);
        if (gen === this.terminalSyncGen && this.terminalHandle === targetHandle && screen.length > 0) {
          const changed = this.applyTerminalScreenText(screen);
          if (changed) {
            this.terminalFastPollUntil = Math.max(this.terminalFastPollUntil, Date.now() + 8000);
            this.scrollToBottom();
          }
        }
      } catch {
        // ignore transient read errors while polling
      } finally {
        this.terminalReadInFlight = false;
      }
    }
    if (gen === this.terminalSyncGen) {
      this.startTerminalScreenSync(0, false);
    }
  }

  private async startTerminalStream(rpc: OrcaRpcClient, resetTranscript: boolean = true): Promise<void> {
    this.stopTerminalScreenSync();
    const syncGen = this.terminalSyncGen;
    if (resetTranscript) {
      this.terminalRawBuffer = '';
      this.setTerminalDisplayText('');
    }
    this.activeSubId = OrcaNativeService.subscribeTerminal(
      rpc,
      this.terminalHandle,
      this.deviceClientId,
      {
        onSnapshot: (serialized: string) => {
          if (this.applyTerminalScreenText(serialized)) {
            this.scrollToBottom();
          }
          this.phase = 'ready';
        },
        onOutput: (chunk: string) => {
          this.terminalRawBuffer = this.appendTrimmedRaw(this.terminalRawBuffer, chunk);
          const stripped = TerminalTranscriptParser.stripAnsi(this.terminalRawBuffer);
          if (stripped.length > 0) {
            this.setTerminalDisplayText(stripped);
          }
          this.terminalLastOutputAt = Date.now();
          this.phase = 'ready';
          this.scrollToBottom();
          // Reconcile rendered VT100 screen shortly after live output so TUI redraws stay crisp
          this.startTerminalScreenSync(10000, true);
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

    // Also pull immediate rendered screen snapshot so terminal view populates fast
    const targetHandle = this.terminalHandle;
    try {
      const screen = await OrcaNativeService.readTerminalScreen(rpc, targetHandle);
      if (syncGen === this.terminalSyncGen && this.terminalHandle === targetHandle && screen.length > 0) {
        this.applyTerminalScreenText(screen);
      }
    } catch {
      // ignore if subscribe already delivered snapshot
    }
    if (syncGen === this.terminalSyncGen) {
      this.phase = 'ready';
      this.scrollToBottom();
      this.startTerminalScreenSync(6000, false);
    }
  }

  private appendTrimmedRaw(base: string, extra: string): string {
    if (extra.length === 0) {
      return base;
    }
    const combined = `${base}${extra}`;
    const maxLen = 64000;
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
    const sorted = this.sortChatItems(list);
    this.syncAsyncQuestions(sorted);
    const asyncCallIds = new Set<string>();
    sorted.forEach((item: NativeChatItem) => {
      item.asyncQuestionCalls?.forEach((call: AsyncAgentQuestionCall) => {
        if (call.callId.length > 0) {
          asyncCallIds.add(call.callId);
        }
      });
    });
    const visible = sorted.filter((item: NativeChatItem) =>
      !item.hideFromTranscript &&
      !(item.toolCall?.isResultOnly === true && item.toolCall.state !== 'failed' &&
        asyncCallIds.has(item.toolCall.callId ?? ''))
    );
    const folded = this.foldToolResultItems(visible);
    const hydrated = this.hydrateCachedImageUris(folded);
    const grouped = ChatActivityGrouper.groupActivityItems(hydrated);
    this.syncLiveAssistantStates(grouped);
    if (!this.isAssistantTextOnlyDelta(this.messages, grouped)) {
      this.messages = grouped;
    }
    this.prefetchRemoteImages(grouped);
  }

  private getLiveAssistantState(item: NativeChatItem): LiveAssistantTextState {
    let existing = this.liveAssistantStates.get(item.id);
    if (!existing) {
      existing = new LiveAssistantTextState(item.text);
      this.liveAssistantStates.set(item.id, existing);
    } else if (existing.text !== item.text) {
      existing.text = item.text;
    }
    return existing;
  }

  private syncLiveAssistantStates(items: NativeChatItem[]): void {
    const activeIds = new Set<string>();
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.kind === 'assistant') {
        activeIds.add(item.id);
        this.getLiveAssistantState(item);
      }
    }
    const staleIds: string[] = [];
    this.liveAssistantStates.forEach((_state: LiveAssistantTextState, id: string) => {
      if (!activeIds.has(id)) {
        staleIds.push(id);
      }
    });
    for (let i = 0; i < staleIds.length; i++) {
      this.liveAssistantStates.delete(staleIds[i]);
    }
  }

  private isAssistantTextOnlyDelta(prev: NativeChatItem[], next: NativeChatItem[]): boolean {
    if (prev.length === 0 || prev.length !== next.length) {
      return false;
    }
    for (let i = 0; i < prev.length; i++) {
      const a = prev[i];
      const b = next[i];
      if (a.id !== b.id || a.kind !== b.kind) {
        return false;
      }
      if (a.kind === 'assistant') {
        if (
          a.deliveryState !== b.deliveryState ||
          this.attachmentsRenderKey(a.attachments) !== this.attachmentsRenderKey(b.attachments)
        ) {
          return false;
        }
      } else if (this.chatItemRenderKey(a) !== this.chatItemRenderKey(b)) {
        return false;
      }
    }
    return true;
  }

  private resetAsyncQuestions(): void {
    this.clearAsyncAnswerTimer();
    this.asyncQuestions = [];
    this.asyncAnswerDrafts = [];
    this.queuedAsyncAnswers = [];
    this.asyncAnswerPhase = 'ready';
    this.asyncAnswerOperationId = '';
    this.asyncAnswerText = '';
    this.asyncAnswerEpoch = '';
  }

  private syncAsyncQuestions(sorted: NativeChatItem[]): void {
    let interruptedAt = 0;
    sorted.forEach((item: NativeChatItem) => {
      interruptedAt = Math.max(interruptedAt, item.asyncQuestionInterruptedAt ?? 0);
    });
    let questions: AsyncAgentQuestion[] = [];
    const seen = new Set<string>();
    sorted.forEach((item: NativeChatItem) => {
      if (item.closesAsyncQuestions) {
        questions = [];
        seen.clear();
      }
      if (item.timestamp < interruptedAt) {
        return;
      }
      item.asyncQuestionCalls?.forEach((call: AsyncAgentQuestionCall) => {
        if (call.callId.length > 0) {
          if (seen.has(call.callId)) {
            return;
          }
          seen.add(call.callId);
        }
        questions.push(...call.questions);
      });
    });
    if (questions.length === 0 && this.asyncQuestions.length === 0) {
      return;
    }
    if (JSON.stringify(questions) === JSON.stringify(this.asyncQuestions)) {
      return;
    }
    if (questions.length === 0 || !this.asyncQuestions.some((previous: AsyncAgentQuestion) =>
      questions.some((next: AsyncAgentQuestion) => previous.id === next.id))) {
      this.clearAsyncAnswerTimer();
      this.asyncAnswerPhase = 'ready';
      this.asyncAnswerOperationId = '';
      this.asyncAnswerText = '';
    }
    this.asyncAnswerDrafts = questions.map((question: AsyncAgentQuestion): AsyncQuestionDraft => {
      const draft = this.asyncAnswerDrafts.find((item: AsyncQuestionDraft) => item.id === question.id);
      return {
        id: question.id,
        choice: draft && question.options.includes(draft.choice) ? draft.choice : '',
        text: draft?.text ?? ''
      };
    });
    this.asyncQuestions = questions;
  }

  private clearAsyncAnswerTimer(): void {
    if (this.asyncAnswerTimer >= 0) {
      clearTimeout(this.asyncAnswerTimer);
      this.asyncAnswerTimer = -1;
    }
  }

  private applyAsyncAnswerReceipt(receipt: AgentSendReceipt): void {
    if (receipt.operationId !== this.asyncAnswerOperationId) {
      return;
    }
    if (receipt.state === 'rejected') {
      this.clearAsyncAnswerTimer();
      this.asyncAnswerOperationId = '';
      this.asyncAnswerPhase = 'error';
    } else if (receipt.state === 'unknown') {
      this.clearAsyncAnswerTimer();
      this.asyncAnswerPhase = 'unconfirmed';
    } else if (receipt.state === 'accepted' || receipt.state === 'pending') {
      this.asyncAnswerPhase = 'waiting';
      if (receipt.state === 'accepted') {
        this.clearAsyncAnswerTimer();
      }
    }
  }

  private changeAsyncAnswer(id: string, choice: string | undefined, text: string | undefined): void {
    this.asyncAnswerDrafts = this.asyncAnswerDrafts.map((draft: AsyncQuestionDraft): AsyncQuestionDraft =>
      draft.id === id ? { id, choice: choice ?? draft.choice, text: text ?? draft.text } : draft
    );
  }

  private asyncAnswerChoice(id: string): string {
    return this.asyncAnswerDrafts.find((draft: AsyncQuestionDraft) => draft.id === id)?.choice ?? '';
  }

  private asyncAnswerValue(id: string): string {
    return this.asyncAnswerDrafts.find((draft: AsyncQuestionDraft) => draft.id === id)?.text ?? '';
  }

  private unansweredAsyncQuestions(): number {
    return this.asyncAnswerDrafts.filter((draft: AsyncQuestionDraft) =>
      draft.choice.length === 0 && draft.text.trim().length === 0).length;
  }

  private quoteAsyncQuestion(title: string): string {
    return `> ${title.replace(/[\r\n]+/g, ' ')}\n\n`;
  }

  private hasQueuedAsyncAnswer(): boolean {
    return this.asyncQuestions.some((question: AsyncAgentQuestion) => {
      const quote = this.quoteAsyncQuestion(question.title);
      return this.queuedAsyncAnswers.some((text: string) => text.startsWith(quote) || text.includes(`\n\n${quote}`));
    });
  }

  private canSubmitAsyncAnswer(): boolean {
    return !this.hasQueuedAsyncAnswer() && this.asyncAnswerPhase !== 'sending' && this.asyncAnswerPhase !== 'waiting' &&
      (this.asyncAnswerPhase === 'unconfirmed' || this.unansweredAsyncQuestions() < this.asyncQuestions.length);
  }

  private async asyncSubmitAnswer(): Promise<void> {
    if (!this.canSubmitAsyncAnswer() || this.sessionId.length === 0) {
      return;
    }
    const retryUnconfirmed = this.asyncAnswerPhase === 'unconfirmed';
    const unanswered = this.asyncAnswerDrafts.find((draft: AsyncQuestionDraft) =>
      draft.choice.length === 0 && draft.text.trim().length === 0);
    if (!retryUnconfirmed && unanswered !== undefined) {
      this.getUIContext().getFocusController().requestFocus(`async-answer:${unanswered.id}`);
      return;
    }
    const rpc = this.rpcClient;
    if (rpc === null || this.connectionState !== 'connected') {
      if (!retryUnconfirmed) {
        this.asyncAnswerPhase = 'error';
      }
      return;
    }
    const sessionId = this.sessionId;
    const generation = this.chatSendGeneration;
    if (!retryUnconfirmed) {
      this.asyncAnswerText = this.asyncQuestions.map((question: AsyncAgentQuestion, index: number) => {
        const draft = this.asyncAnswerDrafts[index];
        const answer = [draft.choice, draft.text.trim()].filter((part: string) => part.length > 0).join(', ');
        return `${this.quoteAsyncQuestion(question.title)}${answer}`;
      }).join('\n\n');
      this.asyncAnswerOperationId = createClientOperationId();
    }
    const operationId = this.asyncAnswerOperationId;
    const reply = this.asyncAnswerText;
    let fence = this.currentFence;
    this.asyncAnswerPhase = 'sending';
    this.clearAsyncAnswerTimer();
    try {
      let result: SendAgentResult =
        await OrcaNativeService.sendAgentMessage(rpc, sessionId, fence, reply, [], undefined, operationId);
      if (this.chatSendGeneration !== generation || this.asyncAnswerOperationId !== operationId) {
        return;
      }
      if (!result.ok && result.fence !== null && result.fence !== fence) {
        fence = result.fence;
        this.currentFence = fence;
        result = await OrcaNativeService.sendAgentMessage(rpc, sessionId, fence, reply, [], undefined, operationId);
        if (this.chatSendGeneration !== generation || this.asyncAnswerOperationId !== operationId) {
          return;
        }
      }
      if (!result.ok) {
        this.applyAsyncAnswerReceipt({ operationId, state: 'rejected' });
        return;
      }
      if (result.fence !== null) {
        this.currentFence = result.fence;
      }
      this.asyncAnswerPhase = 'waiting';
      if (result.receipt && result.receipt.state.length > 0) {
        this.applyAsyncAnswerReceipt(result.receipt);
      }
      if (this.asyncAnswerPhase === 'waiting' && result.receipt?.state !== 'accepted') {
        this.asyncAnswerTimer = setTimeout(() => {
          if (this.asyncAnswerOperationId === operationId) {
            this.applyAsyncAnswerReceipt({ operationId, state: 'unknown' });
          }
        }, result.queued ? 120000 : 30000);
      }
    } catch {
      if (this.chatSendGeneration === generation && this.asyncAnswerOperationId === operationId) {
        this.applyAsyncAnswerReceipt({ operationId, state: 'unknown' });
      }
    }
  }

  private asyncAnswerStatusText(): string {
    if (this.asyncAnswerPhase === 'sending') {
      return '正在发送回答…';
    }
    if (this.asyncAnswerPhase === 'waiting' || this.hasQueuedAsyncAnswer()) {
      return '等待回答送达…';
    }
    if (this.asyncAnswerPhase === 'unconfirmed') {
      return '暂未确认送达，可以重试。';
    }
    if (this.asyncAnswerPhase === 'error') {
      return '回答发送失败，请重试。';
    }
    const remaining = this.unansweredAsyncQuestions();
    return this.asyncQuestions.length > 1 && remaining > 0 ? `还有 ${remaining} 题待回答` : '';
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
        if (key.startsWith('local_optimistic_') && !this.inFlightOptimisticIds.has(key)) {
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
      const nextAtts: ChatAttachmentChip[] = [];
      const seenImageKeys = new Set<string>();
      let anyUpdated = false;

      for (let j = 0; j < m.attachments.length; j++) {
        const c = m.attachments[j];
        if (c.isImage && c.path.length > 0) {
          seenImageKeys.add(ImagePreviewCache.normalizeImageTarget(c.path, this.worktreePath));
        }
        if (c.isImage && c.localUri.length === 0 && c.path.length > 0) {
          const cached = ImagePreviewCache.getCachedUri(ctx, c.path, this.worktreePath);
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

      // Also surface image file links ([img.jpg](file:///...) or bare file:///.../img.png)
      // in assistant messages directly as inline gallery previews (skipping images already rendered via ![alt](url))
      if (m.kind === 'assistant' && m.text.length > 0) {
        const linkedImgs = MarkdownParser.extractLinkedOnlyImageRefs(m.text);
        for (let k = 0; k < linkedImgs.length; k++) {
          const ref = linkedImgs[k];
          const normKey = ImagePreviewCache.normalizeImageTarget(ref.url, this.worktreePath);
          if (normKey.length === 0 || seenImageKeys.has(normKey)) {
            continue;
          }
          seenImageKeys.add(normKey);
          const cached = ImagePreviewCache.getCachedUri(ctx, ref.url, this.worktreePath);
          anyUpdated = true;
          nextAtts.push({
            name: ref.alt.length > 0 ? ref.alt : FilePreviewService.extractBasename(normKey),
            path: ref.url,
            isImage: true,
            localUri: cached,
            byteLength: 0
          });
        }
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
    const seenNormalized = new Set<string>();
    const svgsToFetch: string[] = [];
    const seenSvgs = new Set<string>();
    const visualsToFetch: string[] = [];
    const seenVisuals = new Set<string>();

    const queueImagePath = (rawPath: string): void => {
      if (!rawPath || rawPath.length === 0) {
        return;
      }
      const norm = ImagePreviewCache.normalizeImageTarget(rawPath, this.worktreePath);
      if (norm.length === 0 || seenNormalized.has(norm)) {
        return;
      }
      if (ImagePreviewCache.getCachedUri(ctx, rawPath, this.worktreePath).length > 0) {
        return;
      }
      if (ImagePreviewCache.hasFailed(rawPath, this.worktreePath)) {
        return;
      }
      seenNormalized.add(norm);
      pathsToFetch.push(rawPath);
    };

    const queueSvgPath = (rawPath: string): void => {
      if (!rawPath || rawPath.length === 0) {
        return;
      }
      const key = InlineVisualCache.svgCacheKey(rawPath, this.worktreePath);
      if (key.length === 0 || seenSvgs.has(key)) {
        return;
      }
      const existing = InlineVisualCache.getSvg(rawPath, this.worktreePath);
      if (existing && (existing.state === 'ready' || existing.state === 'empty' || existing.state === 'error' || existing.state === 'loading')) {
        return;
      }
      seenSvgs.add(key);
      svgsToFetch.push(rawPath);
    };

    const queueVisualFile = (file: string): void => {
      const clean = (file || '').trim();
      if (clean.length === 0) {
        return;
      }
      const key = InlineVisualCache.visualCacheKey(this.sessionId, clean);
      if (key.length === 0 || seenVisuals.has(key)) {
        return;
      }
      const existing = InlineVisualCache.getVisual(this.sessionId, clean);
      if (existing && (existing.state === 'ready' || existing.state === 'empty' || existing.state === 'error' || existing.state === 'loading')) {
        return;
      }
      seenVisuals.add(key);
      visualsToFetch.push(clean);
    };

    for (let i = 0; i < items.length; i++) {
      const m = items[i];
      for (let j = 0; j < m.attachments.length; j++) {
        const c = m.attachments[j];
        if (c.isImage && c.localUri.length === 0 && c.path.length > 0) {
          queueImagePath(c.path);
        }
      }
      if (m.kind === 'assistant' && m.text.length > 0) {
        const inlineImgs = MarkdownParser.extractInlineImageRefs(m.text);
        for (let k = 0; k < inlineImgs.length; k++) {
          queueImagePath(inlineImgs[k].url);
        }
        const svgRefs = MarkdownParser.extractSvgRefs(m.text);
        for (let k = 0; k < svgRefs.length; k++) {
          queueSvgPath(svgRefs[k].url);
        }
        const visualRefs = MarkdownParser.extractVisualRefs(m.text);
        for (let k = 0; k < visualRefs.length; k++) {
          queueVisualFile(visualRefs[k].file);
        }
      }
    }

    for (let i = 0; i < pathsToFetch.length; i++) {
      const targetPath = pathsToFetch[i];
      ImagePreviewCache.fetchPreviewUri(ctx, rpc, targetPath, this.worktreeSelector, this.worktreePath)
        .then((uri: string) => {
          if (uri.length > 0) {
            this.applyResolvedImageUri(targetPath, uri);
          }
          this.imageCacheRevision += 1;
        })
        .catch(() => {
          this.imageCacheRevision += 1;
        });
    }

    for (let i = 0; i < svgsToFetch.length; i++) {
      const svgTarget = svgsToFetch[i];
      InlineVisualCache.fetchSvg(rpc, this.worktreeSelector, this.worktreePath, this.sessionId, svgTarget)
        .then(() => {
          this.visualCacheRevision += 1;
        })
        .catch(() => {
          this.visualCacheRevision += 1;
        });
    }

    for (let i = 0; i < visualsToFetch.length; i++) {
      const visualFile = visualsToFetch[i];
      InlineVisualCache.fetchVisual(rpc, this.worktreeSelector, this.worktreePath, this.sessionId, visualFile)
        .then(() => {
          this.visualCacheRevision += 1;
        })
        .catch(() => {
          this.visualCacheRevision += 1;
        });
    }
  }

  private retryRemoteSvg(rawUrl: string): void {
    if (!this.rpcClient || !rawUrl || rawUrl.length === 0) {
      return;
    }
    const key = InlineVisualCache.svgCacheKey(rawUrl, this.worktreePath);
    InlineVisualCache.clearEntry(key);
    this.visualCacheRevision += 1;
    InlineVisualCache.fetchSvg(this.rpcClient, this.worktreeSelector, this.worktreePath, this.sessionId, rawUrl, true)
      .then(() => {
        this.visualCacheRevision += 1;
      })
      .catch(() => {
        this.visualCacheRevision += 1;
      });
  }

  private retryRemoteVisual(file: string): void {
    if (!this.rpcClient || !file || file.length === 0) {
      return;
    }
    const key = InlineVisualCache.visualCacheKey(this.sessionId, file);
    InlineVisualCache.clearEntry(key);
    this.visualCacheRevision += 1;
    InlineVisualCache.fetchVisual(this.rpcClient, this.worktreeSelector, this.worktreePath, this.sessionId, file, true)
      .then(() => {
        this.visualCacheRevision += 1;
      })
      .catch(() => {
        this.visualCacheRevision += 1;
      });
  }

  private retryRemoteImage(rawUrl: string): void {
    if (!this.rpcClient || !rawUrl || rawUrl.length === 0) {
      return;
    }
    const rpc = this.rpcClient;
    const ctx = getContext(this);
    ImagePreviewCache.clearFailure(rawUrl, this.worktreePath);
    this.imageCacheRevision += 1;
    ImagePreviewCache.fetchPreviewUri(ctx, rpc, rawUrl, this.worktreeSelector, this.worktreePath, true)
      .then((uri: string) => {
        if (uri.length > 0) {
          this.applyResolvedImageUri(rawUrl, uri);
        }
        this.imageCacheRevision += 1;
      })
      .catch(() => {
        this.imageCacheRevision += 1;
      });
  }

  private applyResolvedImageUri(hostPath: string, resolvedUri: string): void {
    const targetNorm = ImagePreviewCache.normalizeImageTarget(hostPath, this.worktreePath);
    let changed = false;
    const nextList: NativeChatItem[] = [];
    for (let i = 0; i < this.messages.length; i++) {
      const m = this.messages[i];
      let itemChanged = false;
      const nextAtts: ChatAttachmentChip[] = [];
      for (let j = 0; j < m.attachments.length; j++) {
        const c = m.attachments[j];
        const chipNorm = ImagePreviewCache.normalizeImageTarget(c.path, this.worktreePath);
        if (c.isImage && (c.path === hostPath || (targetNorm.length > 0 && chipNorm === targetNorm)) && c.localUri !== resolvedUri) {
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
    if (step.kind === 'diff') {
      return this.theme().accentSoftText;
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
    if (item.kind === 'assistant') {
      const imgRev = `_i${this.imageCacheRevision}_v${this.visualCacheRevision}`;
      return `${item.id}_assistant_${item.deliveryState}_${this.attachmentsRenderKey(item.attachments)}${imgRev}_${this.colorScheme}`;
    }
    const tcKey = item.toolCall
      ? `${item.toolCall.state}_${item.toolCall.outputSummary.length}_${item.toolCall.inputSummary.length}`
      : '';
    const diffLen = item.diff ? item.diff.patchHead.length : 0;
    const exp = this.isCardExpanded(item.id) ? '1' : '0';
    const busy = this.respondingItemId === item.id ? '1' : '0';
    const qDraft = item.kind === 'question' ? `_${this.questionDraftRevision}` : '';
    const imgRev = item.attachments.length > 0 ? `_i${this.imageCacheRevision}` : '';
    return `${item.id}_${item.revision ?? 0}_${item.text.length}_${item.deliveryState}_${tcKey}_${diffLen}_${this.attachmentsRenderKey(item.attachments)}_${item.approval?.resolutionState ?? ''}_${item.question?.resolutionState ?? ''}_${busy}_${exp}${qDraft}${imgRev}_${this.colorScheme}`;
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

  private cancelPendingBottomScroll(): void {
    if (this.pendingBottomScrollTimer >= 0) {
      clearTimeout(this.pendingBottomScrollTimer);
      this.pendingBottomScrollTimer = -1;
    }
    this.pendingChatBottomScrolls = 0;
  }

  private scrollToBottom(force: boolean = true): void {
    if (force) {
      this.autoFollowBottom = true;
      this.chatListAtEnd = true;
    } else if (!this.autoFollowBottom || this.isUserDraggingList) {
      return;
    }
    const isChat = this.sessionKind === 'agent-chat';
    if (this.pendingBottomScrollTimer >= 0) {
      clearTimeout(this.pendingBottomScrollTimer);
      this.pendingBottomScrollTimer = -1;
    }
    if (isChat) {
      this.pendingChatBottomScrolls = 1;
    }
    this.pendingBottomScrollTimer = setTimeout(() => {
      this.pendingBottomScrollTimer = -1;
      try {
        if (!force && (!this.autoFollowBottom || this.isUserDraggingList)) {
          return;
        }
        if (this.sessionKind === 'terminal' && !this.isDraftSession) {
          this.rawScroller.scrollEdge(Edge.Bottom);
        } else if (this.messages.length > 0 || this.reviewHomeScope().length > 0) {
          this.listScroller.scrollEdge(Edge.Bottom);
        }
      } catch {
        // ignore
      } finally {
        if (isChat) {
          this.pendingChatBottomScrolls = 0;
        }
      }
    }, force ? 40 : 80);
  }

  private updateChatListEnd(): void {
    const atEnd = this.listScroller.isAtEnd();
    // The list can lay out above the latest message before an automatic scroll runs.
    if (!atEnd && this.pendingChatBottomScrolls > 0 && this.autoFollowBottom && !this.isUserDraggingList) {
      return;
    }
    if (!atEnd && this.isUserDraggingList) {
      this.autoFollowBottom = false;
      this.cancelPendingBottomScroll();
    } else if (atEnd && !this.isUserDraggingList) {
      this.autoFollowBottom = true;
    }
    if (this.chatListAtEnd !== atEnd) {
      this.chatListAtEnd = atEnd;
    }
  }

  private isChatListActive(): boolean {
    return this.v2HomeState === 'chat' &&
      this.phase === 'ready' &&
      !(this.sessionKind === 'terminal' && !this.isDraftSession) &&
      (this.messages.length > 0 || this.isWorking || this.hasOlder || this.reviewHomeScope().length > 0);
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

  private formatFirstMessageTitle(text: string): string {
    const clean = text.replace(/\s+/g, ' ').trim();
    if (clean.length === 0) {
      return '新对话';
    }
    return clean.length > 36 ? `${clean.slice(0, 36)}...` : clean;
  }

  private commitDraftSessionAfterFirstSend(
    createdSessionId: string,
    createdTabId: string,
    firstMessageText: string
  ): void {
    const targetGroupId = this.draftGroupId.length > 0 ? this.draftGroupId : V2_DEFAULT_GROUP_ID;
    const targetGroup = this.findSelectableGroupById(targetGroupId);
    const sessionKey = `agent-chat:${createdSessionId}`;
    const firstTitle = this.formatFirstMessageTitle(firstMessageText);

    this.isDraftSession = false;
    this.pendingDraftSessionId = '';
    this.pendingDraftSessionHostId = '';
    this.pendingDraftSessionWorktree = '';
    this.pendingDraftSessionTabId = '';
    this.sessionId = createdSessionId;
    this.activeSessionKey = sessionKey;
    this.title = firstTitle;
    this.agentName = this.draftAgent;
    this.sessionCommittedAgent = this.draftAgent;
    this.pendingSwitchAgent = '';

    if (targetGroup && (targetGroup.isDefault || targetGroup.isCustom)) {
      V2DrawerStore.getInstance().setSessionGroupOverride(this.hostId, sessionKey, createdSessionId, targetGroupId);
    } else {
      V2DrawerStore.getInstance().setGroupExpanded(this.hostId, targetGroupId, true);
    }

    const newSummary: NativeSessionSummary = {
      key: sessionKey,
      kind: 'agent-chat',
      title: firstTitle,
      subtitle: '原生对话',
      worktreeId: this.worktreeId,
      worktreeSelector: this.worktreeSelector,
      worktreeName: this.worktreeName,
      worktreePath: this.worktreePath,
      repoName: this.repoName,
      sessionId: createdSessionId,
      terminalHandle: '',
      tabId: createdTabId || `agent-session:${createdSessionId}`,
      paneKey: `agent-session:${createdSessionId}`,
      agent: this.draftAgent,
      status: 'working',
      preview: firstMessageText.slice(0, 80),
      updatedAt: Date.now(),
      unread: false
    };
    V2DrawerStore.getInstance().setLastOpenedSession(this.sessionRouteParams(newSummary));

    // Optimistically insert into raw workspace groups so drawer Recent & Group update immediately
    let inserted = false;
    const nextGroups: NativeWorkspaceGroup[] = [];
    for (let i = 0; i < this.v2RawWorkspaceGroups.length; i++) {
      const g = this.v2RawWorkspaceGroups[i];
      const matches = (this.worktreeId.length > 0 && g.worktreeId === this.worktreeId) ||
        (this.worktreeSelector.length > 0 && g.worktreeSelector === this.worktreeSelector);
      if (matches && !inserted) {
        inserted = true;
        const filtered = g.sessions.filter((s: NativeSessionSummary) => s.sessionId !== createdSessionId);
        nextGroups.push({
          worktreeId: g.worktreeId,
          worktreeSelector: g.worktreeSelector,
          repoName: g.repoName,
          worktreeName: g.worktreeName,
          branch: g.branch,
          worktreePath: g.worktreePath,
          sessions: [newSummary, ...filtered],
          expanded: true
        });
      } else {
        nextGroups.push(g);
      }
    }
    if (!inserted) {
      nextGroups.unshift({
        worktreeId: this.worktreeId,
        worktreeSelector: this.worktreeSelector,
        repoName: this.repoName,
        worktreeName: this.worktreeName,
        branch: '',
        worktreePath: this.worktreePath,
        sessions: [newSummary],
        expanded: true
      });
    }
    this.v2RawWorkspaceGroups = nextGroups;
    this.recomputeV2Projection();
    this.persistV2WorkspaceSnapshot(nextGroups, this.v2Worktrees, this.v2RecentSessions.length);

    LocalNotificationService.getInstance().setActiveChatSession(createdSessionId);
    this.setSessionWorking(true, false, false);
    if (this.rpcClient) {
      this.startAgentChatStream(this.rpcClient);
      this.refreshV2Workspaces(true);
    }
  }

  private handleSend(): void {
    if (!this.rpcClient || this.rpcClient.getSnapshot().state !== 'connected') {
      this.showToast('发送失败：当前主机未连接，请重连后重试');
      return;
    }
    const text = this.inputText.trim();
    const attachmentsToSend = this.pendingAttachments.slice();
    if (text.length === 0 && attachmentsToSend.length === 0) {
      return;
    }

    // 1. Synchronously clear input & attachments BEFORE any RPC awaits so composer responds in 0ms
    this.showAttachMenu = false;
    this.inputText = '';
    this.pendingAttachments = [];

    // 2. Build immediate local preview chips from staged files/photos
    const initialChips: ChatAttachmentChip[] = [];
    for (let i = 0; i < attachmentsToSend.length; i++) {
      const att = attachmentsToSend[i];
      const previewUri = att.uri.startsWith('/') ? `file://${att.uri}` : att.uri;
      initialChips.push({
        name: att.name,
        path: att.uploadedHostPath || att.uri,
        isImage: att.isImage,
        localUri: att.isImage ? previewUri : '',
        byteLength: att.byteLength
      });
    }

    // 3. Synchronously append optimistic user bubble into the message stream (or queue) immediately
    this.outboundJobSeq += 1;
    const optimisticId = `local_optimistic_${Date.now().toString(36)}_${this.outboundJobSeq}`;
    const shouldMarkQueued = this.isWorking || this.outboundQueueRunning || this.outboundSendQueue.length > 0;
    const initialDelivery: 'pending' | 'queued' = shouldMarkQueued ? 'queued' : 'pending';

    if (this.sessionKind === 'agent-chat') {
      let maxSeq = 1;
      this.rawAgentItems.forEach((it: NativeChatItem) => {
        if (it.sequence >= maxSeq) {
          maxSeq = it.sequence + 1;
        }
      });
      if (this.messages.length > 0) {
        const lastSeq = this.messages[this.messages.length - 1].sequence + 1;
        if (lastSeq > maxSeq) {
          maxSeq = lastSeq;
        }
      }
      const optimisticMsg: NativeChatItem = {
        id: optimisticId,
        kind: 'user',
        text: text,
        timestamp: Date.now(),
        sequence: maxSeq,
        sequenceIndex: 0,
        deliveryState: initialDelivery,
        attachments: initialChips
      };
      this.inFlightOptimisticIds.add(optimisticId);
      this.rawAgentItems.set(optimisticId, optimisticMsg);
      this.rebuildDisplayedAgentMessages();
      this.scrollToBottom();
    } else {
      this.terminalActiveReplyId = '';
      this.terminalActiveRawChunks = '';
      this.terminalSeq += 1;
      const userMsg: NativeChatItem = {
        id: optimisticId,
        kind: 'user',
        text: text.length > 0 ? text : `已上传 ${initialChips.length} 个文件到桌面工作区`,
        timestamp: Date.now(),
        sequence: this.terminalSeq,
        sequenceIndex: 0,
        deliveryState: initialDelivery,
        attachments: initialChips
      };
      const next = this.messages.slice();
      next.push(userMsg);
      this.messages = next;
      this.scrollToBottom();
    }

    // 4. Enqueue into FIFO serial outbound queue so rapid follow-ups never collide or stall UI
    this.outboundSendQueue.push({
      optimisticId,
      text,
      attachments: attachmentsToSend,
      initialChips,
      sessionKind: this.sessionKind,
      generation: this.chatSendGeneration
    });
    if (!this.outboundQueueRunning) {
      this.drainOutboundSendQueue();
    }
  }

  private async drainOutboundSendQueue(): Promise<void> {
    if (this.outboundQueueRunning) {
      return;
    }
    this.outboundQueueRunning = true;
    this.isSending = true;

    try {
      while (this.outboundSendQueue.length > 0) {
        const job = this.outboundSendQueue.shift();
        if (!job) {
          continue;
        }
        if (job.generation !== this.chatSendGeneration) {
          this.inFlightOptimisticIds.delete(job.optimisticId);
          continue;
        }
        await this.executeOutboundSendJob(job);
      }
    } finally {
      this.outboundQueueRunning = false;
      this.isSending = false;
      this.sendStatusHint = '';
    }
  }

  private removeOptimisticBubble(optimisticId: string, kind: 'agent-chat' | 'terminal'): void {
    this.inFlightOptimisticIds.delete(optimisticId);
    if (kind === 'agent-chat') {
      if (this.rawAgentItems.has(optimisticId)) {
        this.rawAgentItems.delete(optimisticId);
        this.rebuildDisplayedAgentMessages();
      }
    } else {
      const filtered = this.messages.filter((m: NativeChatItem) => m.id !== optimisticId);
      if (filtered.length !== this.messages.length) {
        this.messages = filtered;
      }
    }
  }

  private updateOptimisticBubbleState(
    optimisticId: string,
    kind: 'agent-chat' | 'terminal',
    deliveryState: 'pending' | 'queued' | 'sent',
    updatedChips?: ChatAttachmentChip[]
  ): void {
    if (kind === 'agent-chat') {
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
          deliveryState,
          attachments: updatedChips ?? existingOpt.attachments
        });
        this.rebuildDisplayedAgentMessages();
      }
    } else {
      const next: NativeChatItem[] = [];
      let changed = false;
      for (let i = 0; i < this.messages.length; i++) {
        const m = this.messages[i];
        if (m.id === optimisticId) {
          changed = true;
          next.push({
            id: m.id,
            revision: (m.revision ?? 0) + 1,
            kind: m.kind,
            text: m.text,
            timestamp: m.timestamp,
            sequence: m.sequence,
            sequenceIndex: m.sequenceIndex,
            deliveryState,
            attachments: updatedChips ?? m.attachments
          });
        } else {
          next.push(m);
        }
      }
      if (changed) {
        this.messages = next;
      }
    }
  }

  private async executeOutboundSendJob(job: OutboundSendJob): Promise<void> {
    if (!this.rpcClient || this.rpcClient.getSnapshot().state !== 'connected') {
      this.removeOptimisticBubble(job.optimisticId, job.sessionKind);
      if (this.inputText.trim().length === 0 && this.pendingAttachments.length === 0) {
        this.inputText = job.text;
        this.pendingAttachments = job.attachments;
      }
      this.showToast('发送失败：当前主机未连接，请重连后重试');
      return;
    }

    const uploaded: UploadedFileResult[] = [];
    const chipList: ChatAttachmentChip[] = [];
    const wasDraft = job.sessionKind === 'agent-chat' && this.isDraftSession;
    let draftSessionIdToCommit = '';
    let draftTabIdToCommit = '';

    try {
      // 0. If sending from a blank draft, create the real Orca session first (reusing if retrying after send failure)
      if (wasDraft) {
        this.sendStatusHint = '正在创建会话...';
        this.syncDraftWorktreeFields();
        if (this.worktreeSelector.length === 0) {
          throw new Error('当前主机暂无可用工作区目录，请先在抽屉「分组 +」添加项目');
        }
        const canReusePending =
          this.pendingDraftSessionId.length > 0 &&
          this.pendingDraftSessionHostId === this.hostId &&
          this.pendingDraftSessionWorktree === this.worktreeSelector;

        if (canReusePending) {
          draftSessionIdToCommit = this.pendingDraftSessionId;
          draftTabIdToCommit = this.pendingDraftSessionTabId;
        } else {
          const created = await OrcaNativeService.createNewSession(
            this.rpcClient,
            this.worktreeSelector,
            this.draftAgent
          );
          if (job.generation !== this.chatSendGeneration) {
            return;
          }
          if (created.sessionId.length === 0) {
            throw new Error('桌面主机未返回有效的会话标识');
          }
          draftSessionIdToCommit = created.sessionId;
          draftTabIdToCommit = created.tabId;
          this.pendingDraftSessionId = created.sessionId;
          this.pendingDraftSessionHostId = this.hostId;
          this.pendingDraftSessionWorktree = this.worktreeSelector;
          this.pendingDraftSessionTabId = created.tabId;
          this.currentFence = 1;
        }

        // Apply the draft model & reasoning effort before sending the first message.
        if (this.currentModelId.length > 0) {
          const requireModel = this.draftModelExplicitlySelected;
          try {
            const rpc = this.rpcClient;
            const modelId = this.currentModelId;
            let mRes = await OrcaNativeService.setSessionModel(rpc, draftSessionIdToCommit, modelId, this.currentFence);
            if (job.generation !== this.chatSendGeneration) {
              return;
            }
            if (requireModel && !mRes.ok && mRes.fence !== null && mRes.fence !== this.currentFence) {
              this.currentFence = mRes.fence;
              mRes = await OrcaNativeService.setSessionModel(rpc, draftSessionIdToCommit, modelId, this.currentFence);
              if (job.generation !== this.chatSendGeneration) {
                return;
              }
            }
            if (mRes.fence !== null && mRes.fence > 0) {
              this.currentFence = mRes.fence;
            }
            if (requireModel && !mRes.ok) {
              throw new Error(mRes.errorMessage || '桌面端未应用所选模型');
            }
          } catch (e) {
            if (requireModel) {
              throw e as Error;
            }
          }
        }
        if (this.currentEffort.trim().length > 0) {
          const requireEffort = this.draftEffortExplicitlySelected;
          try {
            const rpc = this.rpcClient;
            const effortKey = this.effortOptionKey.trim().length > 0 ? this.effortOptionKey.trim() : 'effort';
            const effortVal = this.currentEffort.trim();
            let eRes = await OrcaNativeService.setSessionOption(
              rpc,
              draftSessionIdToCommit,
              effortKey,
              effortVal,
              this.currentFence
            );
            if (job.generation !== this.chatSendGeneration) {
              return;
            }
            if (!eRes.ok && eRes.fence !== null && eRes.fence !== this.currentFence) {
              this.currentFence = eRes.fence;
              eRes = await OrcaNativeService.setSessionOption(
                rpc,
                draftSessionIdToCommit,
                effortKey,
                effortVal,
                this.currentFence
              );
              if (job.generation !== this.chatSendGeneration) {
                return;
              }
            }
            if (eRes.fence !== null && eRes.fence > 0) {
              this.currentFence = eRes.fence;
            }
            if (requireEffort && !eRes.ok) {
              throw new Error(eRes.errorMessage || '桌面端未应用所选思考强度');
            }
          } catch (e) {
            if (requireEffort) {
              throw e as Error;
            }
          }
        }
        this.sessionId = draftSessionIdToCommit;
      }

      // 1. Upload every attached image/file over E2EE v2 RPC
      for (let i = 0; i < job.attachments.length; i++) {
        const att = job.attachments[i];
        this.sendStatusHint = `正在上传 (${i + 1}/${job.attachments.length}) ${att.name}`;

        let res: UploadedFileResult;
        if (job.sessionKind === 'agent-chat' && this.sessionId.length > 0) {
          res = await FileTransferService.uploadForAgentSession(
            this.rpcClient,
            this.sessionId,
            this.worktreeSelector,
            this.worktreePath,
            att,
            (sent: number, total: number) => {
              const pct = total > 0 ? Math.min(99, Math.floor((sent / total) * 100)) : 100;
              this.sendStatusHint = `正在上传 (${i + 1}/${job.attachments.length}) ${att.name} ${pct}%`;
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
              this.sendStatusHint = `正在上传 (${i + 1}/${job.attachments.length}) ${att.name} ${pct}%`;
            }
          );
        }

        if (job.generation !== this.chatSendGeneration) {
          return;
        }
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

      // 2. Dispatch message to desktop host (optimistic bubble is ALREADY displayed in list)
      this.sendStatusHint = '';
      if (job.sessionKind === 'agent-chat') {
        const queued = await this.dispatchAgentChatMessage(job.optimisticId, job.text, uploaded, chipList);
        if (job.generation !== this.chatSendGeneration) {
          return;
        }
        this.inFlightOptimisticIds.delete(job.optimisticId);
        this.updateOptimisticBubbleState(
          job.optimisticId,
          'agent-chat',
          queued ? 'queued' : 'sent',
          chipList.length > 0 ? chipList : undefined
        );
      } else {
        await this.dispatchTerminalMessage(job.text, uploaded);
        if (job.generation !== this.chatSendGeneration) {
          return;
        }
        this.inFlightOptimisticIds.delete(job.optimisticId);
        this.updateOptimisticBubbleState(
          job.optimisticId,
          'terminal',
          'sent',
          chipList.length > 0 ? chipList : undefined
        );
      }

      // 3. Commit blank draft into Recent & selected group ONLY AFTER first send succeeds!
      if (wasDraft && draftSessionIdToCommit.length > 0) {
        this.commitDraftSessionAfterFirstSend(draftSessionIdToCommit, draftTabIdToCommit, job.text);
      }
    } catch (e) {
      if (job.generation !== this.chatSendGeneration) {
        return;
      }
      this.removeOptimisticBubble(job.optimisticId, job.sessionKind);
      if (wasDraft) {
        // Keep draft editable and preserve text & attachments for retry!
        this.sessionId = '';
        this.isDraftSession = true;
      }
      if (this.inputText.trim().length === 0 && this.pendingAttachments.length === 0) {
        this.inputText = job.text;
        this.pendingAttachments = job.attachments;
      }
      this.showToast(`发送失败：${(e as Error).message}`);
    } finally {
      if (this.outboundSendQueue.length === 0) {
        this.sendStatusHint = '';
      }
    }
  }

  private async dispatchAgentChatMessage(
    _optimisticId: string,
    text: string,
    uploaded: UploadedFileResult[],
    _chips: ChatAttachmentChip[]
  ): Promise<boolean> {
    const rpc = this.rpcClient;
    if (!rpc) {
      return false;
    }
    const sessionId = this.sessionId;
    const generation = this.chatSendGeneration;
    const stillActive = (): boolean =>
      this.chatSendGeneration === generation && this.rpcClient === rpc && this.sessionId === sessionId;

    let targetSelection: AgentTargetSelection | undefined = undefined;
    const switchTarget = !this.isDraftSession ? this.pendingSwitchAgent.trim() : '';
    if (
      switchTarget.length > 0 &&
      V2WorkspaceHelper.sessionAgentKey(switchTarget) !== V2WorkspaceHelper.sessionAgentKey(this.sessionCommittedAgent)
    ) {
      targetSelection = {
        agent: switchTarget,
        modelId: this.currentModelId.trim().length > 0 ? this.currentModelId.trim() : undefined,
        effort: this.currentEffort.trim().length > 0 ? this.currentEffort.trim() : undefined,
        effortOptionKey: this.effortOptionKey.trim().length > 0 ? this.effortOptionKey.trim() : 'effort',
        queueIfActive: this.isWorking
      };
    }

    let sendRes = await OrcaNativeService.sendAgentMessage(
      rpc,
      sessionId,
      this.currentFence,
      text,
      uploaded,
      targetSelection
    );
    if (!stillActive()) {
      return false;
    }

    // Retry once if desktop host reported a newer runtime fence
    if (!sendRes.ok && sendRes.fence !== null && sendRes.fence !== this.currentFence) {
      this.currentFence = sendRes.fence;
      sendRes = await OrcaNativeService.sendAgentMessage(
        rpc,
        sessionId,
        this.currentFence,
        text,
        uploaded,
        targetSelection
      );
      if (!stillActive()) {
        return false;
      }
    }

    if (!sendRes.ok) {
      throw new Error(sendRes.errorMessage || '桌面端拒绝发送');
    }

    if (sendRes.fence !== null) {
      this.currentFence = sendRes.fence;
    }
    if (targetSelection) {
      this.sessionCommittedAgent = targetSelection.agent;
      this.agentName = targetSelection.agent;
      this.pendingSwitchAgent = '';
      this.updateLocalSessionAgentInGroups(sessionId, targetSelection.agent);
    }
    this.setSessionWorking(true, false, false);
    HostSessionManager.getInstance().markSessionWorking(sessionId);
    return sendRes.queued;
  }

  private async dispatchTerminalMessage(
    text: string,
    uploaded: UploadedFileResult[]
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
    if (this.terminalHandle.length > 0) {
      HostSessionManager.getInstance().markSessionWorking(`term:${this.terminalHandle}`);
    }
    this.startTerminalScreenSync(25000, true);
  }

  private async handleCancelTurn(): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    if (this.sessionKind === 'agent-chat') {
      const ok = await OrcaNativeService.cancelAgentTurn(this.rpcClient, this.sessionId, this.currentFence);
      if (ok) {
        this.capsuleCancelPending = true;
      }
      this.showToast(ok ? '已发送停止指令' : '停止指令发送失败');
    } else {
      await this.sendTerminalQuickAction('ctrl-c');
    }
  }

  private async sendTerminalQuickAction(action: 'ctrl-c' | 'esc' | 'tab' | 'shift-tab' | 'enter' | 'ctrl-l' | 'refresh'): Promise<void> {
    if (!this.rpcClient || this.terminalHandle.length === 0) {
      return;
    }
    try {
      if (action === 'ctrl-c') {
        await OrcaNativeService.interruptTerminal(this.rpcClient, this.terminalHandle, this.deviceClientId);
        this.showToast('已发送 Ctrl+C');
        this.startTerminalScreenSync(8000, true);
      } else if (action === 'esc') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\x1b', false);
        this.showToast('已发送 Esc');
        this.startTerminalScreenSync(6000, true);
      } else if (action === 'tab') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\t', false);
        this.startTerminalScreenSync(6000, true);
      } else if (action === 'shift-tab') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\x1b[Z', false);
        this.showToast('已发送 Shift+Tab');
        this.startTerminalScreenSync(6000, true);
      } else if (action === 'ctrl-l') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '\x0c', false);
        this.showToast('已发送清屏 Ctrl+L');
        this.startTerminalScreenSync(6000, true);
      } else if (action === 'enter') {
        await OrcaNativeService.sendTerminalInput(this.rpcClient, this.terminalHandle, this.deviceClientId, '', true);
        this.startTerminalScreenSync(12000, true);
      } else if (action === 'refresh') {
        const screen = await OrcaNativeService.readTerminalScreen(this.rpcClient, this.terminalHandle);
        if (screen.length > 0) {
          this.applyTerminalScreenText(screen);
          this.scrollToBottom();
          this.showToast('已同步最新终端内容');
        } else {
          this.showToast('当前终端暂无可同步内容');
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

  private activeEffortShortLabel(): string {
    if (this.availableEfforts.length === 0 || this.currentEffort.trim().length === 0) {
      return '';
    }
    const found = this.availableEfforts.find((item: AgentEffortOption) => item.value === this.currentEffort);
    return OrcaNativeService.formatEffortShortLabel(this.currentEffort, found?.label ?? '');
  }

  private activeEffortIndex(): number {
    if (this.availableEfforts.length === 0) {
      return 0;
    }
    if (this.effortDragPreviewIdx >= 0 && this.effortDragPreviewIdx < this.availableEfforts.length) {
      return this.effortDragPreviewIdx;
    }
    const idx = this.availableEfforts.findIndex((item: AgentEffortOption) => item.value === this.currentEffort);
    return idx >= 0 ? idx : 0;
  }

  private effortTierForIndex(idx: number): 'normal' | 'high' | 'max' {
    const count = this.availableEfforts.length;
    const ratio = count > 1 ? idx / (count - 1) : 1;
    if (ratio >= 0.9) {
      return 'max';
    }
    if (ratio >= 0.6) {
      return 'high';
    }
    return 'normal';
  }

  private effortBadgeTextColor(tier: 'normal' | 'high' | 'max'): string {
    if (this.theme().isDark) {
      return tier === 'max' ? '#C4B5FD' : '#93C5FD';
    }
    if (tier === 'max') {
      return '#6D28D9';
    }
    return tier === 'high' ? '#1D4ED8' : '#0A59F7';
  }

  private effortBadgeBgColor(tier: 'normal' | 'high' | 'max'): string {
    if (this.theme().isDark) {
      if (tier === 'max') {
        return '#428B5CF6';
      }
      return tier === 'high' ? '#3D3B82F6' : '#2E60A5FA';
    }
    if (tier === 'max') {
      return '#247C3AED';
    }
    return tier === 'high' ? '#242563EB' : '#1C0A59F7';
  }

  private effortAccentColor(): string {
    return this.theme().isDark ? '#7CC4FF' : '#0A59F7';
  }

  private effortSliderSelectedGradient(): LinearGradient {
    if (this.theme().isDark) {
      return new LinearGradient([
        { color: '#38BDF8', offset: 0 },
        { color: '#2563EB', offset: 0.58 },
        { color: '#818CF8', offset: 1 }
      ]);
    }
    return new LinearGradient([
      { color: '#38BDF8', offset: 0 },
      { color: '#0A59F7', offset: 0.62 },
      { color: '#6366F1', offset: 1 }
    ]);
  }

  private applySessionOptionsSnapshot(opts: AgentSessionOptionsSnapshot, preserveDraftChoice: boolean): void {
    this.effortDragPreviewIdx = -1;
    this.availableModels = opts.models;
    this.effortOptionKey = opts.effortOptionKey || 'effort';
    this.sessionDefaultEfforts = opts.efforts;
    this.sessionSnapshotModelId = opts.currentModelId;

    if (!preserveDraftChoice || this.currentModelId.length === 0) {
      if (opts.currentModelId.length > 0) {
        this.currentModelId = opts.currentModelId;
      }
      if (opts.currentModelLabel.length > 0) {
        this.currentModelLabel = opts.currentModelLabel;
      }
    }

    const activeModel = this.availableModels.find((m: AgentModelOption) => m.id === this.currentModelId);
    this.availableEfforts = OrcaNativeService.resolveEffortsForModel(
      this.currentModelId,
      this.availableModels,
      this.sessionDefaultEfforts,
      this.sessionSnapshotModelId
    );
    const preferredEffort = (preserveDraftChoice && this.draftEffortExplicitlySelected && this.currentEffort.length > 0)
      ? this.currentEffort
      : opts.currentEffort;
    this.currentEffort = OrcaNativeService.resolveEffectiveEffort(
      activeModel,
      this.availableEfforts,
      preferredEffort
    );
  }

  private async loadDraftModels(): Promise<void> {
    if (!this.rpcClient || !this.isDraftSession) {
      return;
    }
    const request = ++this.modelOptionsRequest;
    this.syncDraftWorktreeFields();
    this.loadingModels = true;
    try {
      const opts = await OrcaNativeService.loadSessionOptions(
        this.rpcClient,
        '',
        this.worktreeSelector,
        this.draftAgent
      );
      if (request !== this.modelOptionsRequest || !this.isDraftSession) {
        return;
      }
      this.applySessionOptionsSnapshot(opts, true);
    } catch {
      // keep default model label
    } finally {
      if (request === this.modelOptionsRequest) {
        this.loadingModels = false;
      }
    }
  }

  private async loadSessionModels(): Promise<void> {
    if (this.isDraftSession) {
      await this.loadDraftModels();
      return;
    }
    if (!this.rpcClient || this.sessionKind !== 'agent-chat' || this.sessionId.length === 0) {
      return;
    }
    const request = ++this.modelOptionsRequest;
    this.loadingModels = true;
    const isPendingAgentSwitch = this.pendingSwitchAgent.trim().length > 0;
    const targetAgent = isPendingAgentSwitch ? this.pendingSwitchAgent.trim() : this.agentName;
    try {
      const opts = await OrcaNativeService.loadSessionOptions(
        this.rpcClient,
        isPendingAgentSwitch ? '' : this.sessionId,
        this.worktreeSelector,
        targetAgent
      );
      if (request !== this.modelOptionsRequest) {
        return;
      }
      this.applySessionOptionsSnapshot(opts, isPendingAgentSwitch);
    } catch {
      // keep existing model label if host does not expose options
    } finally {
      if (request === this.modelOptionsRequest) {
        this.loadingModels = false;
      }
    }
  }

  private openModelPicker(): void {
    if (this.phase !== 'ready' || this.isSending) {
      return;
    }
    this.showAttachMenu = false;
    this.effortDragPreviewIdx = -1;
    this.showModelSheet = true;
    if (this.availableModels.length === 0 && !this.loadingModels) {
      this.loadSessionModels();
    }
  }

  private async handleSelectModel(option: AgentModelOption): Promise<void> {
    if (this.switchingModel) {
      return;
    }
    if (this.isDraftSession || this.pendingSwitchAgent.trim().length > 0) {
      const prevEffort = this.currentEffort;
      this.currentModelId = option.id;
      this.currentModelLabel = option.label;
      if (this.isDraftSession) {
        this.draftModelExplicitlySelected = true;
      }
      const nextEfforts = OrcaNativeService.resolveEffortsForModel(
        option.id,
        this.availableModels,
        this.sessionDefaultEfforts,
        this.sessionSnapshotModelId
      );
      const nextEffort = OrcaNativeService.resolveEffectiveEffort(option, nextEfforts, prevEffort);
      this.availableEfforts = nextEfforts;
      this.currentEffort = nextEffort;
      if (nextEffort !== prevEffort && this.isDraftSession) {
        this.draftEffortExplicitlySelected = false;
      }
      if (nextEfforts.length > 0) {
        const adjusted = prevEffort.length > 0 && nextEffort.length > 0 && prevEffort !== nextEffort
          ? `（思考强度已调整为 ${OrcaNativeService.formatEffortShortLabel(nextEffort)}）`
          : '';
        this.showToast(`已预选模型：${option.label}${adjusted}`);
      } else {
        this.showModelSheet = false;
        this.showToast(`已预选模型：${option.label}`);
      }
      return;
    }
    if (!this.rpcClient || this.sessionId.length === 0) {
      return;
    }
    if (option.id === this.currentModelId) {
      if (this.availableEfforts.length === 0) {
        this.showModelSheet = false;
      }
      return;
    }
    this.switchingModel = true;
    const prevEffort = this.currentEffort;
    const targetSessionId = this.sessionId;
    try {
      let res = await OrcaNativeService.setSessionModel(
        this.rpcClient,
        targetSessionId,
        option.id,
        this.currentFence
      );
      if (!res.ok && res.fence !== null && res.fence > 0 && res.fence !== this.currentFence) {
        this.currentFence = res.fence;
        res = await OrcaNativeService.setSessionModel(
          this.rpcClient,
          targetSessionId,
          option.id,
          this.currentFence
        );
      }
      if (res.fence !== null && res.fence > 0) {
        this.currentFence = res.fence;
      }
      if (!res.ok) {
        this.showToast(`切换模型失败：${res.errorMessage || '桌面主机拒绝请求'}`);
        return;
      }
      if (this.sessionId !== targetSessionId) {
        return;
      }
      this.currentModelId = option.id;
      this.currentModelLabel = option.label;

      // Sync authoritative efforts & active effort from desktop host for the newly selected model.
      let syncedFromHost = false;
      try {
        const refreshed = await OrcaNativeService.loadSessionOptions(
          this.rpcClient,
          targetSessionId,
          this.worktreeSelector,
          this.agentName
        );
        if (this.sessionId === targetSessionId) {
          this.effortOptionKey = refreshed.effortOptionKey || this.effortOptionKey;
          this.sessionDefaultEfforts = refreshed.efforts;
          this.sessionSnapshotModelId = refreshed.currentModelId || option.id;
          if (refreshed.models.length > 0) {
            this.availableModels = refreshed.models;
          }
          const matchedModel = this.availableModels.find((m: AgentModelOption) => m.id === option.id) ?? option;
          this.availableEfforts = OrcaNativeService.resolveEffortsForModel(
            option.id,
            this.availableModels,
            this.sessionDefaultEfforts,
            this.sessionSnapshotModelId
          );
          this.currentEffort = OrcaNativeService.resolveEffectiveEffort(
            matchedModel,
            this.availableEfforts,
            refreshed.currentEffort
          );
          syncedFromHost = true;
        }
      } catch {
        // Fallback to local catalog metadata below
      }
      if (!syncedFromHost) {
        const nextEfforts = OrcaNativeService.resolveEffortsForModel(
          option.id,
          this.availableModels,
          this.sessionDefaultEfforts,
          this.sessionSnapshotModelId
        );
        this.availableEfforts = nextEfforts;
        this.currentEffort = OrcaNativeService.resolveEffectiveEffort(option, nextEfforts, prevEffort);
      }

      if (this.availableEfforts.length > 0) {
        const adjusted = prevEffort.length > 0 && this.currentEffort.length > 0 && prevEffort !== this.currentEffort
          ? `（思考强度已调整为 ${OrcaNativeService.formatEffortShortLabel(this.currentEffort)}）`
          : '';
        this.showToast(`已切换模型：${option.label}${adjusted}`);
      } else {
        this.showModelSheet = false;
        this.showToast(`已切换模型：${option.label}`);
      }
    } catch (e) {
      this.showToast(`切换模型失败：${(e as Error).message}`);
    } finally {
      this.switchingModel = false;
    }
  }

  private async handleSelectEffort(option: AgentEffortOption): Promise<void> {
    if (this.switchingModel) {
      return;
    }
    const targetIdx = this.availableEfforts.findIndex((item: AgentEffortOption) => item.value === option.value);
    if (option.value === this.currentEffort) {
      this.effortDragPreviewIdx = -1;
      this.showModelSheet = false;
      return;
    }
    const shortLabel = OrcaNativeService.formatEffortShortLabel(option.value, option.label);
    if (this.isDraftSession || this.pendingSwitchAgent.trim().length > 0) {
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.effortDragPreviewIdx = targetIdx;
        this.currentEffort = option.value;
      });
      if (this.isDraftSession) {
        this.draftEffortExplicitlySelected = true;
      }
      this.showToast(`已预选思考强度：${shortLabel}`);
      setTimeout(() => {
        this.effortDragPreviewIdx = -1;
        this.showModelSheet = false;
      }, 140);
      return;
    }
    if (!this.rpcClient || this.sessionId.length === 0) {
      this.effortDragPreviewIdx = -1;
      return;
    }
    // Keep slider & badge smoothly locked at the user's chosen step while RPC is in-flight
    // so the thumb never snaps back to the old position before the host responds.
    if (targetIdx >= 0) {
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.effortDragPreviewIdx = targetIdx;
      });
    }
    this.switchingModel = true;
    const targetSessionId = this.sessionId;
    const effortKey = this.effortOptionKey.trim().length > 0 ? this.effortOptionKey.trim() : 'effort';
    let succeeded = false;
    try {
      let res = await OrcaNativeService.setSessionOption(
        this.rpcClient,
        targetSessionId,
        effortKey,
        option.value,
        this.currentFence
      );
      if (this.sessionId !== targetSessionId) {
        return;
      }
      if (!res.ok && res.fence !== null && res.fence > 0 && res.fence !== this.currentFence) {
        this.currentFence = res.fence;
        res = await OrcaNativeService.setSessionOption(
          this.rpcClient,
          targetSessionId,
          effortKey,
          option.value,
          this.currentFence
        );
        if (this.sessionId !== targetSessionId) {
          return;
        }
      }
      if (res.fence !== null && res.fence > 0) {
        this.currentFence = res.fence;
      }
      if (!res.ok) {
        this.showToast(`切换思考强度失败：${res.errorMessage || '桌面主机拒绝请求'}`);
        return;
      }
      succeeded = true;
      this.currentEffort = option.value;
      this.showToast(`已切换思考强度：${shortLabel}`);
      setTimeout(() => {
        if (this.sessionId === targetSessionId) {
          this.effortDragPreviewIdx = -1;
          this.showModelSheet = false;
        }
      }, 110);
    } catch (e) {
      if (this.sessionId === targetSessionId) {
        this.showToast(`切换思考强度失败：${(e as Error).message}`);
      }
    } finally {
      this.switchingModel = false;
      if (!succeeded) {
        animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
          this.effortDragPreviewIdx = -1;
        });
      }
    }
  }

  private handleVoiceButtonTouch(event: TouchEvent): void {
    if (this.phase !== 'ready' || event.touches.length === 0) {
      return;
    }
    const touch = event.touches[0];
    if (event.type === TouchType.Down) {
      this.voiceTouchStartY = touch.windowY;
      this.voiceRecording = true;
      this.voiceCancelling = false;
      this.voiceTranscript = '';
      const abilityCtx = getContext(this) as common.UIAbilityContext;
      VoiceInputService.getInstance().startListening(abilityCtx, {
        onPartialResult: (text: string) => {
          this.voiceTranscript = text;
        },
        onComplete: (finalText: string) => {
          this.voiceRecording = false;
          this.voiceCancelling = false;
          this.voiceTranscript = '';
          const cleaned = finalText.trim();
          if (cleaned.length === 0) {
            this.showToast('未识别到语音内容，请按住说话重试');
            return;
          }
          this.inputText = cleaned;
          this.handleSend();
        },
        onError: (message: string) => {
          this.voiceRecording = false;
          this.voiceCancelling = false;
          this.voiceTranscript = '';
          this.showToast(message);
        }
      }).then((started: boolean) => {
        if (!started) {
          this.voiceRecording = false;
          this.voiceCancelling = false;
          this.voiceTranscript = '';
        }
      }).catch(() => {
        this.voiceRecording = false;
        this.voiceCancelling = false;
        this.voiceTranscript = '';
      });
    } else if (event.type === TouchType.Move) {
      if (!this.voiceRecording) {
        return;
      }
      const dy = this.voiceTouchStartY - touch.windowY;
      this.voiceCancelling = dy > 56;
    } else if (event.type === TouchType.Up) {
      if (!this.voiceRecording) {
        return;
      }
      if (this.voiceCancelling) {
        this.voiceRecording = false;
        this.voiceCancelling = false;
        this.voiceTranscript = '';
        VoiceInputService.getInstance().cancelListening();
        this.showToast('已取消语音发送');
      } else {
        this.voiceRecording = false;
        this.voiceCancelling = false;
        VoiceInputService.getInstance().finishListening();
      }
    } else if (event.type === TouchType.Cancel) {
      if (this.voiceRecording) {
        this.voiceRecording = false;
        this.voiceCancelling = false;
        this.voiceTranscript = '';
        VoiceInputService.getInstance().cancelListening();
      }
    }
  }

  private isImageLightboxOpen(): boolean {
    return this.fullScreenImageUri.length > 0 || this.fullScreenImageLoading || this.fullScreenImageError.length > 0;
  }

  private closeImageViewer(): void {
    if (this.savingLightboxImage) {
      return;
    }
    this.showLightboxActionSheet = false;
    this.savingLightboxImage = false;
    this.fullScreenImageUri = '';
    this.fullScreenImageTitle = '';
    this.fullScreenImageSizeText = '';
    this.fullScreenImageRawUrl = '';
    this.fullScreenImageLoading = false;
    this.fullScreenImageError = '';
    this.lightboxScale = 1;
    this.lightboxOffsetX = 0;
    this.lightboxOffsetY = 0;
  }

  private async saveCurrentLightboxImage(): Promise<void> {
    if (this.savingLightboxImage || this.fullScreenImageUri.length === 0) {
      return;
    }
    const targetUri = this.fullScreenImageUri;
    const targetTitle = this.fullScreenImageTitle;
    this.savingLightboxImage = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await ImagePreviewCache.saveImageToGallery(ctx, targetUri, targetTitle);
      this.showLightboxActionSheet = false;
      this.showToast('已保存到相册');
    } catch (e) {
      const msg = (e as Error)?.message || '未知错误';
      this.showToast(`保存失败：${msg}`);
    } finally {
      this.savingLightboxImage = false;
    }
  }

  private updateLightboxImageSize(uri: string): void {
    const bytes = ImagePreviewCache.getImageFileSizeBytes(uri);
    this.fullScreenImageSizeText = bytes > 0 ? formatFileSize(bytes) : '';
  }

  private openImageViewer(rawUrl: string, resolvedUri: string, title: string): void {
    this.showLightboxActionSheet = false;
    this.savingLightboxImage = false;
    this.fullScreenImageSizeText = '';
    this.lightboxScale = 1;
    this.lightboxOffsetX = 0;
    this.lightboxOffsetY = 0;
    this.fullScreenImageRawUrl = rawUrl;
    const fallbackName = FilePreviewService.extractBasename(
      ImagePreviewCache.normalizeImageTarget(rawUrl, this.worktreePath) || rawUrl
    );
    this.fullScreenImageTitle = title.trim().length > 0 ? title.trim() : fallbackName;
    this.fullScreenImageError = '';

    const normalizedResolved = resolvedUri.startsWith('/') ? `file://${resolvedUri}` : resolvedUri;
    if (normalizedResolved.length > 0) {
      this.fullScreenImageLoading = false;
      this.fullScreenImageUri = normalizedResolved;
      this.updateLightboxImageSize(normalizedResolved);
      return;
    }

    const ctx = getContext(this);
    const cached = ImagePreviewCache.getCachedUri(ctx, rawUrl, this.worktreePath);
    if (cached.length > 0) {
      this.fullScreenImageLoading = false;
      this.fullScreenImageUri = cached;
      this.updateLightboxImageSize(cached);
      return;
    }

    if (!this.rpcClient) {
      this.fullScreenImageUri = '';
      this.fullScreenImageLoading = false;
      this.fullScreenImageError = '当前未连接到桌面主机，无法加载图片';
      return;
    }

    this.fullScreenImageUri = '';
    this.fullScreenImageLoading = true;
    const reqUrl = rawUrl;
    ImagePreviewCache.fetchPreviewUri(ctx, this.rpcClient, reqUrl, this.worktreeSelector, this.worktreePath, true)
      .then((uri: string) => {
        if (this.fullScreenImageRawUrl !== reqUrl) {
          return;
        }
        this.fullScreenImageLoading = false;
        if (uri.length > 0) {
          this.fullScreenImageUri = uri;
          this.updateLightboxImageSize(uri);
          this.applyResolvedImageUri(reqUrl, uri);
          this.imageCacheRevision += 1;
        } else {
          this.fullScreenImageError = '无法从主机读取该图片（文件可能不存在或不在授权目录内）';
          this.imageCacheRevision += 1;
        }
      })
      .catch((err: Error) => {
        if (this.fullScreenImageRawUrl !== reqUrl) {
          return;
        }
        this.fullScreenImageLoading = false;
        this.fullScreenImageError = `加载图片失败：${err.message}`;
        this.imageCacheRevision += 1;
      });
  }

  private openFilePreview(url: string, label: string): void {
    const parsed = FilePreviewService.parseLink(url, label, this.worktreePath);
    if (parsed.previewKind === 'image' || ImagePreviewCache.isImageUrlOrPath(url)) {
      this.openImageViewer(url, '', label || parsed.displayTitle);
      return;
    }
    if (!parsed.supported && !DocumentTransferService.isDocumentLink(parsed) && !VideoTransferService.isVideoLink(parsed)) {
      this.showToast('暂不支持预览该类型链接');
      return;
    }
    this.openPreviewPage(url, label);
  }

  private openChatMarkdownLink(url: string, label: string): void {
    const itemNumber = OrcaBotItemService.parseLink(url);
    if (!itemNumber) {
      this.openFilePreview(url, label);
      return;
    }
    if (this.isDraftSession || this.sessionKind !== 'agent-chat' || !this.hostId || !this.sessionId ||
      (this.botsHostId === this.hostId && this.botsPhase === 'ready' && this.botsCatalog?.enabled &&
        !this.confirmedHomeBot(this.sessionId) && !this.workspaceBot())) {
      this.showToast(OrcaBotItemService.noChatScope);
      return;
    }
    const params: BotItemRouteParams = {
      hostId: this.hostId,
      sessionId: this.sessionId,
      worktreeId: this.worktreeId,
      worktreeSelector: this.worktreeSelector,
      itemNumber
    };
    router.pushUrl({ url: 'pages/BotItemPage', params }).catch(() => {
      this.showToast('打开任务详情失败，请重试');
    });
  }

  private openPreviewPage(url: string, label: string, tableMarkdown?: string): void {
    const routeParams: FilePreviewRouteParams = {
      hostId: this.hostId,
      worktreeSelector: this.worktreeSelector,
      worktreePath: this.worktreePath,
      sessionId: this.sessionId,
      url,
      label,
      tableMarkdown
    };
    const parsedTarget = tableMarkdown === undefined
      ? FilePreviewService.parseLink(url, label, this.worktreePath)
      : null;
    const destination = parsedTarget !== null && VideoTransferService.isVideoLink(parsedTarget)
      ? 'pages/VideoPreviewPage'
      : (parsedTarget !== null && DocumentTransferService.isDocumentLink(parsedTarget)
        ? 'pages/DocumentPreviewPage'
        : 'pages/FilePreviewPage');
    router.pushUrl({
      url: destination,
      params: routeParams
    }).catch((err: Error) => {
      this.showToast(`打开预览失败：${err.message}`);
    });
  }

  private openDocumentActions(url: string, label: string): void {
    if (this.savingChatDocument || this.savingChatVideoGallery || this.savingChatVideoLocal) {
      return;
    }
    const parsed = FilePreviewService.parseLink(url, label, this.worktreePath);
    if (DocumentTransferService.isDocumentLink(parsed) || VideoTransferService.isVideoLink(parsed)) {
      this.documentActionTarget = parsed;
      this.showDocumentActions = true;
    }
  }

  private async saveChatVideo(toGallery: boolean): Promise<void> {
    const target = this.documentActionTarget;
    const rpc = this.rpcClient;
    if (!target || this.savingChatVideoGallery || this.savingChatVideoLocal) {
      return;
    }
    if (!rpc || rpc.getSnapshot().state !== 'connected') {
      this.showDocumentActions = false;
      this.showToast('连接桌面主机后可保存视频');
      return;
    }
    const hostId = this.hostId;
    const sessionId = this.sessionId;
    if (toGallery) {
      this.savingChatVideoGallery = true;
    } else {
      this.showDocumentActions = false;
      this.savingChatVideoLocal = true;
    }
    try {
      this.showToast('正在读取原视频…');
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const token: VideoDownloadToken = { cancelled: false };
      const file = await VideoTransferService.download(
        context,
        rpc,
        target,
        this.worktreeSelector,
        this.worktreePath,
        token
      );
      if (hostId !== this.hostId || sessionId !== this.sessionId) {
        return;
      }
      if (toGallery) {
        await VideoTransferService.saveToGallery(context, file);
        this.showDocumentActions = false;
        this.showToast('已保存到相册');
      } else if (await VideoTransferService.saveToLocalFile(context, file)) {
        this.showToast('已保存到手机');
      }
    } catch (error) {
      const msg = (error as Error).message || '请重试';
      if (toGallery && /permission|auth|401|201/i.test(msg)) {
        this.showToast('视频已缓存，请再次点击保存到相册');
      } else {
        this.showToast(`保存失败：${msg}`);
      }
    } finally {
      this.savingChatVideoGallery = false;
      this.savingChatVideoLocal = false;
    }
  }

  private async saveChatDocument(): Promise<void> {
    const target = this.documentActionTarget;
    const rpc = this.rpcClient;
    this.showDocumentActions = false;
    if (!target || this.savingChatDocument) {
      return;
    }
    if (!rpc || rpc.getSnapshot().state !== 'connected') {
      this.showToast('连接桌面主机后可保存文件');
      return;
    }
    const hostId = this.hostId;
    const sessionId = this.sessionId;
    this.savingChatDocument = true;
    try {
      this.showToast('正在读取原文件…');
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const file = await DocumentTransferService.download(context, rpc, target, this.worktreeSelector, this.worktreePath);
      if (hostId === this.hostId && sessionId === this.sessionId && await DocumentTransferService.save(context, file)) {
        this.showToast('已保存到手机');
      }
    } catch (error) {
      this.showToast(`保存失败：${(error as Error).message || '请重试'}`);
    } finally {
      this.savingChatDocument = false;
    }
  }

  @Builder
  private buildChatDocumentActions() {
    if (this.documentActionTarget && VideoTransferService.isVideoLink(this.documentActionTarget)) {
      VideoFileActions({
        fileName: this.documentActionTarget.displayTitle || '',
        format: VideoTransferService.formatName(this.documentActionTarget.extension),
        allowSystemPreview: false,
        savingGallery: this.savingChatVideoGallery,
        savingLocal: this.savingChatVideoLocal,
        onSaveGallery: () => { this.saveChatVideo(true); },
        onSaveGalleryDenied: () => { this.showToast('保存失败：未获得相册临时授权，请重试'); },
        onSaveLocal: () => { this.saveChatVideo(false); },
        onClose: () => { this.showDocumentActions = false; }
      })
    } else {
      DocumentFileActions({
        fileName: this.documentActionTarget?.displayTitle || '',
        format: this.documentActionTarget ? DocumentTransferService.formatName(this.documentActionTarget.extension) : '',
        onSave: () => { this.saveChatDocument(); },
        onClose: () => { this.showDocumentActions = false; }
      })
    }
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
    if (!alignEnd && images.length === 1) {
      Column({ space: 4 }) {
        if (images[0].localUri.length > 0) {
          Image(images[0].localUri.startsWith('/') ? `file://${images[0].localUri}` : images[0].localUri)
            .width('100%')
            .constraintSize({ minHeight: 110, maxHeight: 300 })
            .borderRadius(12)
            .objectFit(ImageFit.Contain)
            .autoResize(true)
            .backgroundColor(this.theme().subCardBg)
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .onClick(() => {
              this.openImageViewer(images[0].path, images[0].localUri, images[0].name);
            })
        } else if (ImagePreviewCache.hasFailed(images[0].path, this.worktreePath)) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.picture'))
              .fontSize(18)
              .fontColor([this.theme().textMuted])
            Column({ space: 2 }) {
              Text(images[0].name || '图片')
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
            this.retryRemoteImage(images[0].path);
          })
        } else {
          Column({ space: 6 }) {
            LoadingProgress()
              .width(24)
              .height(24)
              .color(this.theme().accent)
            Text('加载图片中...')
              .fontSize(11.5)
              .fontColor(this.theme().textMuted)
          }
          .width('100%')
          .height(148)
          .borderRadius(12)
          .backgroundColor(this.theme().subCardBg)
          .border({ width: 1, color: this.theme().border })
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    } else {
      Flex({
        wrap: FlexWrap.Wrap,
        justifyContent: alignEnd ? FlexAlign.End : FlexAlign.Start
      }) {
        ForEach(images, (chip: ChatAttachmentChip, idx: number) => {
          if (chip.localUri.length > 0) {
            Image(chip.localUri.startsWith('/') ? `file://${chip.localUri}` : chip.localUri)
              .width(images.length === 1 ? 210 : (alignEnd ? 124 : 138))
              .height(images.length === 1 ? 220 : (alignEnd ? 124 : 138))
              .borderRadius(14)
              .objectFit(ImageFit.Cover)
              .backgroundColor(this.theme().subCardBg)
              .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
              .margin({ left: alignEnd ? 6 : 0, right: alignEnd ? 0 : 8, bottom: 8 })
              .onClick(() => {
                this.openImageViewer(chip.path, chip.localUri, chip.name);
              })
          } else if (ImagePreviewCache.hasFailed(chip.path, this.worktreePath)) {
            Column({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.picture'))
                .fontSize(20)
                .fontColor([this.theme().textMuted])
              Text('加载失败')
                .fontSize(11)
                .fontColor(this.theme().textMuted)
              Text('点击重试')
                .fontSize(10.5)
                .fontColor(this.theme().accentSoftText)
            }
            .width(images.length === 1 ? 180 : (alignEnd ? 124 : 138))
            .height(images.length === 1 ? 150 : (alignEnd ? 124 : 138))
            .borderRadius(14)
            .backgroundColor(this.theme().subCardBg)
            .border({ width: 1, color: this.theme().border })
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .margin({ left: alignEnd ? 6 : 0, right: alignEnd ? 0 : 8, bottom: 8 })
            .onClick(() => {
              this.retryRemoteImage(chip.path);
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
            .width(images.length === 1 ? 180 : (alignEnd ? 124 : 138))
            .height(images.length === 1 ? 150 : (alignEnd ? 124 : 138))
            .borderRadius(14)
            .backgroundColor(this.theme().subCardBg)
            .border({ width: 1, color: this.theme().border })
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .margin({ left: alignEnd ? 6 : 0, right: alignEnd ? 0 : 8, bottom: 8 })
          }
        }, (chip: ChatAttachmentChip, idx: number) => `${chip.path}_${chip.localUri.length}_${this.imageCacheRevision}_${idx}_${this.colorScheme}`)
      }
      .width('100%')
    }
  }

  @Builder
  private buildFileChips(files: ChatAttachmentChip[], onDarkBlue: boolean) {
    Column({ space: 6 }) {
      ForEach(files, (chip: ChatAttachmentChip, idx: number) => {
        if (!onDarkBlue && (
          DocumentTransferService.isDocumentLink(FilePreviewService.parseLink(chip.path, chip.name, this.worktreePath)) ||
          VideoTransferService.isVideoLink(FilePreviewService.parseLink(chip.path, chip.name, this.worktreePath))
        )) {
          DocumentFileCard({
            fileName: chip.name || FilePreviewService.extractBasename(chip.path),
            format: VideoTransferService.isVideoLink(FilePreviewService.parseLink(chip.path, chip.name, this.worktreePath))
              ? VideoTransferService.formatName(FilePreviewService.parseLink(chip.path, chip.name, this.worktreePath).extension)
              : DocumentTransferService.formatName(FilePreviewService.parseLink(chip.path, chip.name, this.worktreePath).extension),
            detail: chip.byteLength > 0 ? formatFileSize(chip.byteLength) : '',
            onOpen: () => this.openFilePreview(chip.path, chip.name),
            onActions: () => this.openDocumentActions(chip.path, chip.name)
          })
        } else {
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
        }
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
    if (!this.isCardExpanded(item.id)) {
      // PC-style lightweight single-line collapsed trigger ("工作了 7m 53s ›")
      Row({ space: 6 }) {
        if (this.isActivityGroupRunning(item, group)) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(this.theme().accent)
        } else if (group.failedCount > 0) {
          Circle({ width: 7, height: 7 })
            .fill('#F85149')
        }

        Text(this.activityGroupHeaderTitle(item, group))
          .fontSize(13)
          .fontWeight(this.isActivityGroupRunning(item, group) ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.isActivityGroupRunning(item, group) ? this.theme().textPrimary : this.theme().textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '82%' })

        if (group.failedCount > 0) {
          Text(`${group.failedCount} 失败`)
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().dangerSoftText)
            .backgroundColor(this.theme().dangerSoftBg)
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        }

        if (this.canExpandActivityGroup(group)) {
          Text('›')
            .fontSize(15)
            .fontColor(this.theme().textMuted)
            .opacity(0.75)
        }
      }
      .padding({ left: 4, right: 8, top: 3, bottom: 3 })
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        if (this.canExpandActivityGroup(group)) {
          this.toggleCardExpanded(item.id);
        }
      })
    } else {
      // Expanded process card showing thinking, tool calls, and file diffs in order
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          if (this.isActivityGroupRunning(item, group)) {
            LoadingProgress()
              .width(14)
              .height(14)
              .color(this.theme().accent)
          } else if (group.failedCount > 0) {
            Circle({ width: 7, height: 7 })
              .fill('#F85149')
          }

          Text(this.activityGroupHeaderTitle(item, group))
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().textPrimary)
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

          Text('▾')
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.toggleCardExpanded(item.id);
        })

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
                    if (step.kind === 'tool' || step.kind === 'diff') {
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

                  if (step.kind === 'diff') {
                    Text('Diff')
                      .fontSize(10)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().accentSoftText)
                      .backgroundColor(this.theme().accentSoftBg)
                      .borderRadius(6)
                      .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                  } else if (step.state === 'running') {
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
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
      .borderRadius(14)
      .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  private buildAsyncQuestionDock() {
    Column({ space: 10 }) {
      Text('Agent 提问')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme().textMuted)
      Scroll() {
        Column({ space: 14 }) {
          ForEach(this.asyncQuestions, (question: AsyncAgentQuestion) => {
            Column({ space: 7 }) {
              Text(question.title)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textPrimary)
                .lineHeight(20)
                .width('100%')
              ForEach(question.options, (option: string) => {
                Row({ space: 9 }) {
                  Circle()
                    .width(14)
                    .height(14)
                    .fill(this.asyncAnswerChoice(question.id) === option
                      ? this.theme().buttonPrimaryBg : Color.Transparent)
                    .stroke(this.asyncAnswerChoice(question.id) === option
                      ? this.theme().buttonPrimaryBg : this.theme().textMuted)
                    .strokeWidth(1)
                  Text(option)
                    .fontSize(14)
                    .fontColor(this.theme().textPrimary)
                    .layoutWeight(1)
                }
                .padding({ top: 8, bottom: 8, left: 10, right: 10 })
                .constraintSize({ minHeight: 36 })
                .width('100%')
                .backgroundColor(this.asyncAnswerChoice(question.id) === option
                  ? this.theme().accentSoftBg : this.theme().questionOptionBg)
                .borderRadius(10)
                .border({ width: 1, color: this.asyncAnswerChoice(question.id) === option
                  ? this.theme().buttonPrimaryBg : this.theme().divider })
                .accessibilityText(option)
                .accessibilitySelected(this.asyncAnswerChoice(question.id) === option)
                .onClick(() => this.changeAsyncAnswer(question.id, option, undefined))
              }, (option: string) => option)
              TextInput({
                text: this.asyncAnswerValue(question.id),
                placeholder: question.options.length > 0 ? '补充说明或自填答案' : '输入回答'
              })
                .id(`async-answer:${question.id}`)
                .height(40)
                .width('100%')
                .fontSize(13)
                .fontColor(this.theme().textPrimary)
                .placeholderColor(this.theme().textMuted)
                .backgroundColor(this.theme().questionOptionBg)
                .border({ width: 1, color: this.theme().divider })
                .borderRadius(10)
                .onChange((text: string) => this.changeAsyncAnswer(question.id, undefined, text))
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (question: AsyncAgentQuestion) => question.id)
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: 244 })
      .scrollBar(BarState.Auto)
      .nestedScroll({ scrollForward: NestedScrollMode.SELF_ONLY, scrollBackward: NestedScrollMode.SELF_ONLY })
      .enabled(!this.hasQueuedAsyncAnswer() && (this.asyncAnswerPhase === 'ready' || this.asyncAnswerPhase === 'error'))

      if (this.asyncAnswerStatusText().length > 0) {
        Text(this.asyncAnswerStatusText())
          .fontSize(13)
          .fontColor(this.asyncAnswerPhase === 'error' ? this.theme().dangerSoftText : this.theme().textMuted)
      }
      Button(this.asyncAnswerPhase === 'error' || this.asyncAnswerPhase === 'unconfirmed' ? '重试' : '提交')
        .width('100%')
        .height(40)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(this.theme().buttonPrimaryBg)
        .fontColor(this.theme().buttonPrimaryText)
        .opacity(this.canSubmitAsyncAnswer() ? 1 : 0.54)
        .enabled(this.canSubmitAsyncAnswer())
        .onClick(() => { this.asyncSubmitAnswer(); })
    }
    .alignItems(HorizontalAlign.Start)
    .width('calc(100% - 30vp)')
    .padding(14)
    .margin({ bottom: 5 })
    .borderRadius(16)
    .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
    .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
    .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
                      .fontColor(this.theme().buttonPrimaryText)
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
            .fontColor(this.theme().buttonPrimaryText)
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
    .width('100%')
    .padding(14)
    .backgroundEffect({
      radius: 28,
      saturation: 1.55,
      brightness: this.theme().isDark ? 1.08 : 1.04,
      color: this.theme().isDark ? '#B8132238' : '#C4EEF5FF'
    })
    .borderRadius(16)
    .border({ width: 1, color: this.theme().questionCardBorder })
    .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      // Let the list's symmetric insets define the assistant card width.
      Row() {
        Column({ space: 8 }) {
          LiveAssistantMarkdown({
            state: this.getLiveAssistantState(item),
            baseFontSize: 15,
            worktreePath: this.worktreePath,
            sessionId: this.sessionId,
            imageCacheRevision: this.imageCacheRevision,
            visualCacheRevision: this.visualCacheRevision,
            onLinkClick: (url: string, label: string) => {
              this.openChatMarkdownLink(url, label);
            },
            onDocumentActions: (url: string, label: string) => {
              this.openDocumentActions(url, label);
            },
            onTablePreview: (markdown: string) => {
              this.openPreviewPage('', '表格', markdown);
            },
            onImageClick: (rawUrl: string, resolvedUri: string, alt: string) => {
              this.openImageViewer(rawUrl, resolvedUri, alt);
            },
            onImageRetry: (rawUrl: string) => {
              this.retryRemoteImage(rawUrl);
            },
            onSvgRetry: (rawUrl: string) => {
              this.retryRemoteSvg(rawUrl);
            },
            onVisualRetry: (file: string) => {
              this.retryRemoteVisual(file);
            }
          })
          if (this.getImageAttachments(item.attachments).length > 0) {
            this.buildImagePreviews(this.getImageAttachments(item.attachments), false)
          }
          if (this.getFileAttachments(item.attachments).length > 0) {
            this.buildFileChips(this.getFileAttachments(item.attachments), false)
          }
          Row({ space: 8 }) {
            Text(this.formatMsgTime(item.timestamp))
              .fontSize(10)
              .fontColor(this.theme().textMuted)
            if (this.sessionKind !== 'terminal') {
              Text('内容由 AI 生成')
                .fontSize(10)
                .fontColor(this.theme().textMuted)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .backgroundColor(this.theme().subCardBg)
                .borderRadius(999)
                .border({ width: 0.8, color: this.theme().divider })
            }
            Blank()
            Text('复制')
              .fontSize(11)
              .fontColor(this.theme().accentSoftText)
              .onClick(() => {
                this.copyText(this.liveAssistantStates.get(item.id)?.text ?? item.text);
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 2 })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 10 })
        .backgroundColor(this.theme().assistantBubbleBg)
        .borderRadius({ topLeft: 5, topRight: 18, bottomLeft: 18, bottomRight: 18 })
        .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
        .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
      .borderRadius(14)
      .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
      .borderRadius(14)
      .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      .width('100%')
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .backgroundEffect({
        radius: 26,
        saturation: 1.5,
        brightness: this.theme().isDark ? 1.08 : 1.04,
        color: this.theme().isDark ? '#B8132238' : '#C4EEF5FF'
      })
      .borderRadius(14)
      .border({ width: 1, color: this.theme().questionCardBorder })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      .width('100%')
      .padding(14)
      .backgroundEffect({
        radius: 28,
        saturation: 1.5,
        brightness: this.theme().isDark ? 1.08 : 1.04,
        color: this.theme().isDark ? '#BF2A2010' : '#CCFFF8EA'
      })
      .borderRadius(16)
      .border({ width: 1, color: this.theme().warningCardBorder })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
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
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
      .borderRadius(14)
      .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
      .alignItems(HorizontalAlign.Start)
    } else {
      // Short single-line system status pill
      Row() {
        Text(item.text)
          .fontSize(12)
          .fontColor(this.theme().textMuted)
          .textAlign(TextAlign.Center)
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
          .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
          .borderRadius(12)
          .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
  }

  @Builder
  private buildQuickChip(label: string, action: 'ctrl-c' | 'esc' | 'tab' | 'shift-tab' | 'enter' | 'ctrl-l' | 'refresh') {
    Text(label)
      .fontSize(12)
      .fontWeight(action === 'ctrl-c' ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(action === 'ctrl-c' ? this.theme().dangerSoftText : this.theme().textPrimary)
      .backgroundEffect(
        action === 'ctrl-c'
          ? {
            radius: 20,
            saturation: 1.4,
            brightness: this.theme().isDark ? 1.08 : 1.03,
            color: this.theme().isDark ? '#A63A181C' : '#CCFDECEC'
          }
          : ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark)
      )
      .borderRadius(15)
      .border({
        width: 1,
        color: action === 'ctrl-c'
          ? (this.theme().isDark ? '#4DF85149' : '#40CF222E')
          : ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark)
      })
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        this.sendTerminalQuickAction(action);
      })
  }

  // ─── V2 Calm-Light UI Builders ─────────────────────────────────────────────

  private agentBrandIconResource(agent: string): Resource | null {
    const key = V2WorkspaceHelper.sessionAgentKey(agent);
    if (key === 'antigravity') {
      return $r('app.media.ic_agent_antigravity');
    }
    if (key === 'codex') {
      return $r('app.media.ic_agent_codex');
    }
    if (key === 'dsh') {
      return $r('app.media.ic_agent_dsh');
    }
    if (key === 'claude') {
      return $r('app.media.ic_agent_claude');
    }
    if (key === 'gemini') {
      return $r('app.media.ic_agent_gemini');
    }
    if (key === 'copilot') {
      return $r('app.media.ic_agent_copilot');
    }
    if (key === 'opencode' || key === 'opencode2') {
      return $r('app.media.ic_agent_opencode');
    }
    if (key === 'cursor') {
      return $r('app.media.ic_agent_cursor');
    }
    if (key === 'kimi') {
      return $r('app.media.ic_agent_kimi');
    }
    if (key === 'qwen-code') {
      return $r('app.media.ic_agent_qwen_code');
    }
    if (key === 'goose') {
      return $r('app.media.ic_agent_goose');
    }
    if (key === 'grok') {
      return $r('app.media.ic_agent_grok');
    }
    if (key === 'kiro') {
      return $r('app.media.ic_agent_kiro');
    }
    if (key === 'hermes') {
      return $r('app.media.ic_agent_hermes');
    }
    if (key === 'cline') {
      return $r('app.media.ic_agent_cline');
    }
    if (key === 'devin') {
      return $r('app.media.ic_agent_devin');
    }
    if (key === 'droid') {
      return $r('app.media.ic_agent_droid');
    }
    if (key === 'aug') {
      return $r('app.media.ic_agent_aug');
    }
    if (key === 'codebuddy') {
      return $r('app.media.ic_agent_codebuddy');
    }
    if (key === 'qoder' || key === 'qoder-cn') {
      return $r('app.media.ic_agent_qoder');
    }
    if (key === 'kilo') {
      return $r('app.media.ic_agent_kilo');
    }
    if (key === 'mimo-code') {
      return $r('app.media.ic_agent_mimo_code');
    }
    if (key === 'pi') {
      return $r('app.media.ic_agent_pi');
    }
    if (key === 'openclaw') {
      return $r('app.media.ic_agent_openclaw');
    }
    return null;
  }

  private isMonochromeAgentSvg(agent: string): boolean {
    const key = V2WorkspaceHelper.sessionAgentKey(agent);
    return key === 'codex' || key === 'pi';
  }

  @Builder
  private buildActiveAgentBrandIcon(size: number = 16) {
    if (this.agentBrandIconResource(this.agentName) !== null) {
      if (this.isMonochromeAgentSvg(this.agentName)) {
        Image(this.agentBrandIconResource(this.agentName)!)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .fillColor(this.theme().textPrimary)
          .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(this.agentName))
      } else {
        Image(this.agentBrandIconResource(this.agentName)!)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(this.agentName))
      }
    } else if (this.agentName.trim().length > 0 && this.agentName.trim().toLowerCase() !== 'terminal') {
      Stack({ alignContent: Alignment.Center }) {
        Text(V2WorkspaceHelper.agentBadgeMeta(this.agentName).text)
          .fontSize(Math.max(8, Math.round(size * 0.44)))
          .fontWeight(FontWeight.Bold)
          .fontColor(V2WorkspaceHelper.agentBadgeMeta(this.agentName).fg)
          .maxLines(1)
      }
      .width(size)
      .height(size)
      .borderRadius(size / 2)
      .backgroundColor(V2WorkspaceHelper.agentBadgeMeta(this.agentName).bg)
      .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(this.agentName))
    }
  }

  @Builder
  private buildAgentBrandIcon(agent: string, size: number = 16) {
    if (this.agentBrandIconResource(agent) !== null) {
      if (this.isMonochromeAgentSvg(agent)) {
        Image(this.agentBrandIconResource(agent)!)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .fillColor(this.theme().textPrimary)
          .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(agent))
      } else {
        Image(this.agentBrandIconResource(agent)!)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(agent))
      }
    } else if (agent.trim().length > 0 && agent.trim().toLowerCase() !== 'terminal') {
      Stack({ alignContent: Alignment.Center }) {
        Text(V2WorkspaceHelper.agentBadgeMeta(agent).text)
          .fontSize(Math.max(8, Math.round(size * 0.44)))
          .fontWeight(FontWeight.Bold)
          .fontColor(V2WorkspaceHelper.agentBadgeMeta(agent).fg)
          .maxLines(1)
      }
      .width(size)
      .height(size)
      .borderRadius(size / 2)
      .backgroundColor(V2WorkspaceHelper.agentBadgeMeta(agent).bg)
      .accessibilityText(V2WorkspaceHelper.formatAgentDisplayName(agent))
    }
  }

  @Builder
  private buildV2CloseCircleButton(onCloseAction: () => void, enabledFlag: boolean = true) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(14)
        .fontColor([this.theme().textSecondary])
    }
    .width(32)
    .height(32)
    .backgroundColor(Color.Transparent)
    .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
    .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
    .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
    .enabled(enabledFlag)
    .onClick(() => {
      onCloseAction();
    })
  }

  private resolveHostBadgeState(includeWorking: boolean): 'online' | 'working' | 'connecting' | 'offline' {
    if (this.hostId.length === 0 || this.connectionState === 'disconnected' || this.connectionState === 'auth-failed') {
      return 'offline';
    }
    if (
      this.connectionState === 'connecting' ||
      this.connectionState === 'handshaking' ||
      this.connectionState === 'reconnecting'
    ) {
      return 'connecting';
    }
    if (includeWorking && this.isWorking) {
      return 'working';
    }
    return 'online';
  }

  private hostBadgeColor(state: 'online' | 'working' | 'connecting' | 'offline'): string {
    if (state === 'offline') {
      return '#F85149';
    }
    if (state === 'connecting') {
      return '#E5A93C';
    }
    if (state === 'working') {
      return '#3FB950';
    }
    return '#2FD180';
  }

  @Builder
  private buildHostStatusIcon(includeWorking: boolean, sizeVp: number) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Image($r('app.media.ic_host_monitor_notched'))
        .width(sizeVp)
        .height(sizeVp)
        .objectFit(ImageFit.Contain)
        .fillColor(includeWorking ? this.theme().textMuted : this.theme().accentSoftText)

      if (this.resolveHostBadgeState(includeWorking) === 'working') {
        Circle({ width: sizeVp * 0.44, height: sizeVp * 0.44 })
          .fill('#473FB950')
          .margin({ top: sizeVp * 0.01, right: sizeVp * 0.01 })
      }

      Circle({ width: sizeVp * 0.3, height: sizeVp * 0.3 })
        .fill(this.hostBadgeColor(this.resolveHostBadgeState(includeWorking)))
        .margin({ top: sizeVp * 0.08, right: sizeVp * 0.08 })
    }
    .width(sizeVp)
    .height(sizeVp)
  }

  @Builder
  private buildCapsuleStatusIndicator() {
    if (this.capsuleIndicatorState === 'working') {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(22)
          .height(22)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 11,
            colors: [
              [this.theme().isDark ? '#9E34E28B' : '#9E16A35F', 0.12],
              [this.theme().isDark ? '#5734E28B' : '#5716A35F', 0.48],
              [this.theme().isDark ? '#1A34E28B' : '#1A16A35F', 0.8],
              [Color.Transparent, 1]
            ]
          })
          .scale({ x: this.breathExpanded ? 1.85 : 0.8, y: this.breathExpanded ? 1.85 : 0.8 })
          .opacity(this.breathExpanded ? 1 : 0.16)

        Column()
          .width(20)
          .height(20)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 10,
            colors: [
              [this.theme().isDark ? '#9934E28B' : '#9916A35F', 0.25],
              [this.theme().isDark ? '#4234E28B' : '#4216A35F', 0.65],
              [Color.Transparent, 1]
            ]
          })
          .scale({ x: this.breathExpanded ? 1.15 : 0.65, y: this.breathExpanded ? 1.15 : 0.65 })
          .opacity(this.breathExpanded ? 0.9 : 0.32)

        Column()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(this.breathExpanded
            ? (this.theme().isDark ? '#72EDA9' : '#24B76C')
            : (this.theme().isDark ? '#32D688' : '#15965A'))
          .shadow({
            radius: this.breathExpanded ? 10 : 4,
            color: this.breathExpanded
              ? (this.theme().isDark ? '#C734E28B' : '#C716A35F')
              : (this.theme().isDark ? '#6134E28B' : '#6116A35F'),
            offsetX: 0,
            offsetY: 0
          })
          .scale({ x: this.breathExpanded ? 1.12 : 0.88, y: this.breathExpanded ? 1.12 : 0.88 })
      }
      .width(22)
      .height(22)
      .clip(false)
      .onAppear(() => {
        this.getUIContext().keyframeAnimateTo({ iterations: -1 }, [
          {
            duration: 990,
            curve: Curve.EaseInOut,
            event: () => { this.breathExpanded = true; }
          },
          {
            duration: 1260,
            curve: Curve.EaseInOut,
            event: () => { this.breathExpanded = false; }
          }
        ]);
      })
    } else if (this.capsuleIndicatorState === 'done' || this.capsuleIndicatorState === 'leaving') {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 20, height: 20 })
          .fill(this.theme().isDark ? '#2E2FD180' : '#261FA866')
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor([this.theme().isDark ? '#2FD180' : '#178F55'])
      }
      .width(22)
      .height(22)
      .scale({ x: this.doneCheckScale, y: this.doneCheckScale })
      .opacity(this.doneCheckOpacity)
    }
  }

  @Builder
  private buildV2Header() {
    Row({ space: 10 }) {
      // In-scope Navigation Title Bar circular glass button (Real HarmonyOS 7.0 ImmersiveMaterial!)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.text_alignleft'))
          .fontSize(18)
          .fontColor([this.theme().textPrimary])
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
      .scale({ x: this.headerSwapDip ? 0.82 : 1, y: this.headerSwapDip ? 0.82 : 1 })
      .opacity(this.headerSwapDip ? 0.35 : 1)
      .accessibilityText('打开会话抽屉')
      .onClick(() => {
        this.openDrawerAnimated();
      })

      if (this.v2HomeState !== 'chat') {
        Text(this.v2HomeState === 'empty-hosts' ? 'KoraDeck' : this.v2HostName)
          .layoutWeight(1)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.theme().textPrimary)
        Blank().width(44)
      } else {
        Row({ space: 8 }) {
          Column({ space: 1.5 }) {
            Text(this.resolveHeaderTitle())
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .lineHeight(19)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')

            Row({ space: 7 }) {
              Row({ space: 4 }) {
                this.buildHostStatusIcon(true, 15)
                Text(this.v2HostName)
                  .fontSize(12)
                  .fontColor(this.theme().textSecondary)
                  .lineHeight(15)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 112 })
              }
              .alignItems(VerticalAlign.Center)

              if (this.resolveHeaderContext()) {
                Row()
                  .width(1.2)
                  .height(11)
                  .borderRadius(0.6)
                  .backgroundColor(this.theme().textMuted)
                  .opacity(0.65)

                Text(this.resolveHeaderContext())
                  .fontSize(12)
                  .fontColor(this.theme().textSecondary)
                  .lineHeight(15)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          .alignItems(HorizontalAlign.Start)
          .justifyContent(FlexAlign.Center)
          .layoutWeight(1)

          Row({ space: 6 }) {
            if (this.canSwitchSessionAgent() && this.agentName.trim().length > 0) {
              this.buildActiveAgentBrandIcon(19)
            }
            if (this.capsuleIndicatorState !== 'hidden') {
              this.buildCapsuleStatusIndicator()
            }
          }
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(VerticalAlign.Center)
        .layoutWeight(1)
        .padding({ left: 14, right: 12, top: 5, bottom: 5 })
        .borderRadius(28)
        .backgroundColor(Color.Transparent)
        .systemMaterial(ImmersiveMaterialHelper.floatingCapsule(this.theme().isDark))
        .onClick(() => {
          this.openTaskSettingsSheet();
        })

        if (!this.isCurrentBotHome()) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.message_badge_plus'))
              .fontSize(18)
              .fontColor([this.theme().textPrimary])
          }
          .width(44)
          .height(44)
          .backgroundColor(Color.Transparent)
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .scale({ x: this.headerSwapDip ? 0.82 : 1, y: this.headerSwapDip ? 0.82 : 1 })
          .opacity(this.headerSwapDip ? 0.35 : 1)
          .accessibilityText('新建会话')
          .onClick(() => {
            this.handleHeaderNewChatClick();
          })
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 6, bottom: 6 })
    .backgroundEffect(this.isChatListActive() ? ImmersiveMaterialHelper.headerBarGlassEffect(this.theme().isDark) : undefined)
    .reverse(this.headerOnRight)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildV2HomeStateBody() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.v2HomeState === 'host-loading') {
          LoadingProgress().width(34).height(34).color(this.theme().accent)
          Text(this.v2HostStageText).fontSize(14).fontColor(this.theme().textMuted)
        } else if (this.v2HomeState === 'empty-hosts') {
          HOrcaHero({ title: '欢迎使用 KoraDeck', subtitle: '连接电脑，随时继续你的会话。' })
          HOrcaAction({
            label: '配对主机',
            action: () => { router.pushUrl({ url: 'pages/PairPage' }).catch(() => {}); }
          }).margin({ top: 34 })
        } else if (this.v2HomeState === 'host-offline') {
          if (this.isProxySpecificOfflineError()) {
            HOrcaHero({ title: '连接未完成', subtitle: '', pairing: true })
            Column({ space: 8 }) {
              Text(this.proxyOfflineErrorTitle())
                .fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
              Text(this.proxyOfflineErrorDesc())
                .fontSize(13.5).lineHeight(20).fontColor(this.theme().textSecondary)
              Row({ space: 10 }) {
                Button('检查代理设置')
                  .height(42).layoutWeight(1)
                  .fontSize(14).fontColor(this.theme().textPrimary)
                  .backgroundColor(this.theme().glassCardBg)
                  .border({ width: 1, color: this.theme().glassBorder })
                  .borderRadius(21)
                  .onClick(() => {
                    router.pushUrl({ url: 'pages/ProxySettingsPage', params: { from: 'home' } }).catch(() => {});
                  })
                Button('重新测试')
                  .height(42).layoutWeight(1)
                  .fontSize(14).fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().buttonPrimaryText)
                  .backgroundColor(this.theme().accent)
                  .borderRadius(21)
                  .onClick(() => {
                    router.pushUrl({
                      url: 'pages/ProxySettingsPage',
                      params: { from: 'home', autoTest: true }
                    }).catch(() => {});
                  })
              }.width('100%').margin({ top: 6 })
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor(this.theme().glassCardBg)
            .border({ width: 1, color: this.theme().glassBorder })
            .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))

            HOrcaAction({
              label: '重新连接', primary: false,
              action: () => { this.selectAndConnectHost(this.hostId, false); }
            })
          } else {
            HOrcaHero({ title: '主机已离线', subtitle: '请检查电脑端客户端是否正在运行。', pairing: true })
            HOrcaAction({
              label: '重新连接',
              action: () => { this.selectAndConnectHost(this.hostId, false); }
            }).margin({ top: 34 })
            HOrcaAction({
              label: '选择其他主机', primary: false,
              action: () => {
                this.hostManageMode = false;
                this.showHostPickerSheet = true;
              }
            })
            Button(isProxyConfigUsable(ProxyRoutingPolicy.getInstance().getConfig())
              ? '检查网络代理设置'
              : '无法连接？配置网络代理')
              .fontSize(14)
              .height(40)
              .backgroundColor(Color.Transparent)
              .fontColor(this.theme().accent)
              .onClick(() => {
                router.pushUrl({ url: 'pages/ProxySettingsPage', params: { from: 'home' } }).catch(() => {});
              })
          }
        } else {
          HOrcaHero()
          HOrcaAction({
            label: '新建会话',
            action: () => { this.startDraftSession(V2_DEFAULT_GROUP_ID); }
          }).margin({ top: 34 })
        }
      }
      .width('100%')
      .padding({ left: 30, right: 30, top: 20, bottom: this.navBarHeightVp + 48 })
    }
    .align(Alignment.Center)
    .width('100%')
    .layoutWeight(1)
  }

  private isDrawerSessionDoneUnread(sess: NativeSessionSummary): boolean {
    return sess.status !== 'working' && sess.status !== 'attention' && sess.status !== 'error' && sess.unread;
  }

  private hasDrawerSessionStatusBadge(sess: NativeSessionSummary): boolean {
    return (
      sess.status === 'working' ||
      sess.status === 'attention' ||
      sess.status === 'error' ||
      sess.unread
    );
  }

  @Builder
  private buildDrawerSessionStatusBadge(sess: NativeSessionSummary) {
    if (sess.status === 'working') {
      Stack({ alignContent: Alignment.Center }) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color('#3FB950')
      }
      .width(16)
      .height(16)
      .clip(true)
    } else if (sess.status === 'attention') {
      Stack({ alignContent: Alignment.Center }) {
        Text('!')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E5A93C')
      }
      .width(16)
      .height(16)
      .borderRadius(8)
      .backgroundColor('#33E5A93C')
    } else if (sess.status === 'error') {
      Stack({ alignContent: Alignment.Center }) {
        Text('!')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().dangerSoftText)
      }
      .width(16)
      .height(16)
      .borderRadius(8)
      .backgroundColor(this.theme().dangerSoftBg)
    } else if (sess.unread) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(10.5)
          .fontColor([this.theme().greenSoftText])
      }
      .width(16)
      .height(16)
      .borderRadius(8)
      .backgroundColor(this.theme().greenSoftBg)
    }
  }

  @Builder
  private buildDrawerSessionRow(sess: NativeSessionSummary) {
    Row({ space: 10 }) {
      // Left: session title (left-aligned, WorkBuddy / Celia readable 16fp scale)
      Text(sess.title)
        .fontSize(15)
        .fontWeight(
          (!this.isDraftSession && this.activeSessionKey === sess.key) || this.isDrawerSessionDoneUnread(sess)
            ? FontWeight.Medium
            : FontWeight.Normal
        )
        .fontColor(
          !this.isDraftSession && this.activeSessionKey === sess.key
            ? this.theme().accentSoftText
            : this.theme().textPrimary
        )
        .textAlign(TextAlign.Start)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      // Right: status badge + pin icon + agent brand icon (right-aligned)
      if (this.hasDrawerSessionStatusBadge(sess) || this.isDrawerSessionPinned(sess.key) || sess.kind === 'agent-chat') {
        Row({ space: 7 }) {
          if (this.hasDrawerSessionStatusBadge(sess)) {
            this.buildDrawerSessionStatusBadge(sess)
          }
          if (this.isDrawerSessionPinned(sess.key)) {
            SymbolGlyph($r('sys.symbol.pin'))
              .fontSize(14)
              .fontColor([this.theme().textMuted])
          }
          if (sess.kind === 'agent-chat') {
            this.buildAgentBrandIcon(sess.agent, 18)
          }
        }
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ left: 10, right: 10, top: 9, bottom: 9 })
    .backgroundColor(
      !this.isDraftSession && this.activeSessionKey === sess.key
        ? this.theme().accentSoftBg
        : Color.Transparent
    )
    .borderRadius(15)
    .alignItems(VerticalAlign.Center)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick(() => {
      if (Date.now() < this.v2SuppressRowClickUntil) {
        return;
      }
      this.openSessionInPlace(sess);
    })
    .gesture(
      LongPressGesture({ duration: 420 })
        .onAction(() => {
          this.openSessionContextMenu(sess);
        })
    )
  }

  @Builder
  private buildDrawerBotsTree() {
    Column() {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.robot')).fontSize(17).fontColor([this.theme().textSecondary])
          Text('Bots').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
            .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(14).fontColor([this.theme().textMuted])
            .rotate({ angle: this.botsExpanded ? 0 : -90 })
        }
        .width('100%')
      }
      .width('100%')
      .height(44)
      .padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent)
      .borderRadius(12)
      .accessibilityText(this.botsExpanded ? 'Bots，已展开' : 'Bots，已收起')
      .onClick(() => this.toggleBotsTree())

      if (this.botsExpanded) {
        Column({ space: 2 }) {
          if (this.botsHostId !== this.hostId || this.resolveHostBadgeState(false) === 'connecting' ||
            (this.connectionState === 'connected' && this.botsPhase === 'loading')) {
            Row({ space: 8 }) {
              LoadingProgress().width(15).height(15).color(this.theme().accent)
              Text('正在读取 Bots…').fontSize(13).fontColor(this.theme().textMuted)
            }
            .width('100%')
            .height(44)
            .padding({ left: 8, right: 8 })
          } else if (this.connectionState !== 'connected') {
            this.buildBotsNotice('主机离线，暂时无法连接', '重试')
          } else if (this.botsPhase === 'error') {
            this.buildBotsNotice('无法读取 Bots', '重试')
          } else if (!this.botsCatalog?.enabled) {
            this.buildBotsNotice('主机尚未启用 Bots', '刷新')
          } else if (this.botsCatalog.bots.length === 0) {
            this.buildBotsNotice('暂无 Bot', '刷新')
          } else {
            ForEach(this.botsCatalog.bots, (bot: OrcaBot) => {
              this.buildBotDrawerRow(this.botsHostId, bot)
            }, (bot: OrcaBot) => `${this.botsHostId}:${bot.id}:${bot.homeSessionId}:${bot.name}:${bot.agent}:${bot.homeAgent}`)
          }
        }
        .width('100%')
        .padding({ left: 6, top: 2, bottom: 4 })
        .margin({ left: 13 })
        .border({ width: { left: 1 }, color: this.theme().divider })
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .margin({ bottom: 5 })
  }

  @Builder
  private buildBotsNotice(message: string, action: string) {
    Row({ space: 6 }) {
      Text(message).fontSize(13).fontColor(this.theme().textMuted).layoutWeight(1)
      Button(action)
        .height(44)
        .padding({ left: 4, right: 4 })
        .fontSize(13)
        .fontColor(this.theme().textPrimary)
        .backgroundColor(Color.Transparent)
        .onClick(() => this.retryBotsCatalog())
    }
    .width('100%')
    .padding({ left: 8, right: 8 })
  }

  @Builder
  private buildBotDrawerRow(hostId: string, bot: OrcaBot) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(bot.name)
          .fontSize(15)
          .fontColor(bot.homeSessionId ? this.theme().textPrimary : this.theme().textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (!bot.homeSessionId) {
          Text('暂无主会话').fontSize(12).fontColor(this.theme().textMuted)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (bot.homeAgent || bot.agent) {
        this.buildAgentBrandIcon(bot.homeAgent || bot.agent, 18)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 44 })
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(15)
    .backgroundColor(!this.isDraftSession && bot.homeSessionId.length > 0 && this.sessionId === bot.homeSessionId
      ? this.theme().accentSoftBg : Color.Transparent)
    .onClick(() => this.openBotHome(hostId, bot.id))
  }

  @Builder
  private buildDrawerTopBar() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        // In-scope Navigation Title Bar floating glass capsule for Host Switcher (Real HarmonyOS 7.0 ImmersiveMaterial!)
        Row({ space: 9 }) {
          this.buildHostStatusIcon(false, 22)

          Column({ space: 1.5 }) {
            Text(this.v2HostName)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.hostConnectionCaption())
              .fontSize(11.5)
              .fontColor(this.theme().textMuted)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(13)
            .fontColor([this.theme().textMuted])
        }
        .layoutWeight(1)
        .height(44)
        .padding({ left: 12, right: 12 })
        .borderRadius(22)
        .backgroundColor(Color.Transparent)
        .systemMaterial(ImmersiveMaterialHelper.floatingCapsule(this.theme().isDark))
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.hostManageMode = false;
          this.showHostPickerSheet = true;
        })

        // In-scope Navigation Title Bar circular glass Settings button (Real HarmonyOS 7.0 ImmersiveMaterial!)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(17)
            .fontColor([this.theme().textPrimary])
        }
        .width(38)
        .height(38)
        .backgroundColor(Color.Transparent)
        .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
        .onClick(() => {
          this.closeDrawerAnimated(true);
          router.pushUrl({ url: 'pages/SettingsPage', params: { hostId: this.hostId } }).catch(() => {});
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.v2Hosts.length > 0) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(18)
            .fontColor([this.theme().buttonPrimaryText])
          Text('新建会话')
            .fontSize(15.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().buttonPrimaryText)
        }
        .width('100%')
        .height(46)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .borderRadius(23)
        .backgroundColor(this.theme().buttonPrimaryBg)
        .opacity(this.connectionState === 'connected' ? 1 : 0.5)
        .enabled(this.connectionState === 'connected')
        .onClick(() => {
          this.openNewSessionSheet();
        })

      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: this.statusBarHeightVp + 6, bottom: 8 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private buildHiddenDrawerButton() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.eye_slash'))
          .fontSize(15)
          .fontColor([this.theme().textSecondary])
        Text('已隐藏')
          .fontSize(13)
          .fontColor(this.theme().textSecondary)
        if (this.v2HiddenGroups.length + this.v2HiddenSessions.length > 0) {
          Text((this.v2HiddenGroups.length + this.v2HiddenSessions.length).toString())
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
      }
    }
    .height(44)
    .padding({ left: 8, right: 8 })
    .borderRadius(12)
    .backgroundColor(Color.Transparent)
    .accessibilityText(`已隐藏 ${this.v2HiddenGroups.length + this.v2HiddenSessions.length} 项`)
    .onClick(() => this.openHiddenItemsSheet())
  }

  @Builder
  private buildV2DrawerOverlay() {
    Stack({ alignContent: this.drawerOnRight ? Alignment.TopEnd : Alignment.TopStart }) {
      // Move the scrim with the chat page so it only covers the area outside the drawer.
      Column()
        .width('100%')
        .height('100%')
        .borderRadius(this.drawerChatCorners())
        .backgroundEffect(ImmersiveMaterialHelper.drawerVeilEffect(this.theme().isDark))
        .shadow({ radius: 18, color: this.theme().isDark ? '#33000000' : '#1F0C1C34' })
        .opacity(this.drawerProgress)
        .translate({ x: this.drawerInwardDirection() * this.getDrawerWidthVp() * this.drawerProgress })
        .onClick(() => {
          this.closeDrawerAnimated();
        })
        .gesture(
          PanGesture({ direction: this.drawerOnRight ? PanDirection.Right : PanDirection.Left, distance: 8 })
            .onActionStart(() => this.beginDrawerDrag())
            .onActionUpdate((event: GestureEvent) => this.updateDrawerDrag(event.offsetX))
            .onActionEnd((event: GestureEvent) => this.endDrawerDrag(event.velocityX, false))
            .onActionCancel(() => this.cancelDrawerDrag())
        )

      // Edge-to-edge full-height push drawer with HarmonyOS 7.0 Navigation Title Bar ImmersiveMaterial
      Column({ space: 0 }) {
        Navigation(this.drawerNavStack) {
        // Scrollable Drawer Body: Recent + Groups
        Scroll() {
          Column({ space: 0 }) {
            if (this.v2Hosts.length === 0) {
              Column({ space: 10 }) {
                Text('配对主机后，这里会显示会话和分组。')
                  .fontSize(12)
                  .fontColor(this.theme().textMuted)
                Button('去配对主机')
                  .height(36)
                  .fontSize(13)
                  .fontColor(this.theme().buttonPrimaryText)
                  .backgroundColor(this.theme().buttonPrimaryBg)
                  .borderRadius(10)
                  .padding({ left: 18, right: 18 })
                  .onClick(() => {
                    this.closeDrawerAnimated(true);
                    router.pushUrl({ url: 'pages/PairPage' }).catch(() => {});
                  })
              }
              .width('100%')
              .padding({ top: 32 })
              .alignItems(HorizontalAlign.Center)
            } else {
              if (this.hostId.length > 0) {
                this.buildDrawerBotsTree()
              }
              // Section 1: 最近 (Label first, chevron on the right of label per V2 prototype)
              Column({ space: 2 }) {
                Row() {
                  Row({ space: 6 }) {
                    Text('最近')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().textMuted)
                    SymbolGlyph($r('sys.symbol.chevron_down'))
                      .fontSize(14)
                      .fontColor([this.theme().textMuted])
                      .rotate({ angle: this.v2RecentExpanded ? 0 : -90 })
                  }
                  .height(38)
                  .padding({ left: 10, right: 8 })
                  .borderRadius(8)
                  .alignItems(VerticalAlign.Center)
                  .onClick(() => {
                    this.toggleRecentSection();
                  })

                  Blank()

                  if (this.v2IsRefreshingHost) {
                    LoadingProgress()
                      .width(14)
                      .height(14)
                      .color(this.theme().textMuted)
                      .margin({ right: 6 })
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                if (this.v2RecentExpanded) {
                  if (this.v2RecentSessions.length === 0) {
                    Text('暂无会话')
                      .fontSize(13.5)
                      .fontColor(this.theme().textMuted)
                      .padding({ left: 10, top: 10, bottom: 10 })
                  } else {
                    ForEach(this.getDisplayedRecentSessions(), (sess: NativeSessionSummary) => {
                      this.buildDrawerSessionRow(sess)
                    }, (sess: NativeSessionSummary) => `rec_${sess.key}_${sess.title}_${sess.status}_${sess.unread ? '1' : '0'}_${this.activeSessionKey === sess.key && !this.isDraftSession ? '1' : '0'}_${this.v2PinnedRevision}_${this.colorScheme}`)

                    if (this.v2RecentSessions.length > 5) {
                      Row() {
                        Text(this.v2ShowMoreRecent ? '收起' : '查看更多')
                          .fontSize(14)
                          .fontColor(this.theme().textMuted)
                          .padding({ left: 10, right: 10, top: 10, bottom: 10 })
                          .onClick(() => {
                            this.v2ShowMoreRecent = !this.v2ShowMoreRecent;
                          })
                      }
                      .width('100%')
                    }
                  }
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Divider()
                .color(this.theme().divider)
                .strokeWidth(1)
                .margin({ top: 12, bottom: 10 })

              // Section 2: 分组 (Label + chevron on left, circular + on right)
              Column({ space: 2 }) {
                Row() {
                  Row({ space: 6 }) {
                    Text('分组')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().textMuted)
                    SymbolGlyph($r('sys.symbol.chevron_down'))
                      .fontSize(14)
                      .fontColor([this.theme().textMuted])
                      .rotate({ angle: this.v2GroupsExpanded ? 0 : -90 })
                  }
                  .height(38)
                  .padding({ left: 10, right: 8 })
                  .borderRadius(8)
                  .alignItems(VerticalAlign.Center)
                  .onClick(() => {
                    this.toggleGroupsSection();
                  })

                  Blank()

                  if (this.hostId.length > 0) {
                    this.buildHiddenDrawerButton()
                  }

                  Button({ type: ButtonType.Circle }) {
                    SymbolGlyph($r('sys.symbol.plus'))
                      .fontSize(15)
                      .fontColor([this.theme().textPrimary])
                  }
                  .width(32)
                  .height(32)
                  .backgroundColor(Color.Transparent)
                  .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
                  .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
                  .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
                  .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
                  .onClick(() => {
                    if (!this.rpcClient || this.connectionState !== 'connected') {
                      this.showToast('当前主机未连接，无法添加主机目录');
                      return;
                    }
                    this.showAddProjectSheet = true;
                  })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                if (this.v2GroupsExpanded) {
                  if (this.v2DrawerGroups.length === 0) {
                    Text('暂无分组')
                      .fontSize(13.5)
                      .fontColor(this.theme().textMuted)
                      .padding({ left: 10, top: 10, bottom: 10 })
                  } else {
                    ForEach(this.v2DrawerGroups, (grp: V2DrawerGroup) => {
                      Column({ space: 0 }) {
                        // Group Row: [folder] [name] [pin?] [chevron on far right]
                        Row({ space: 10 }) {
                          SymbolGlyph($r('sys.symbol.folder'))
                            .fontSize(20)
                            .fontColor([this.theme().textPrimary])
                          Text(grp.name)
                            .fontSize(16)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(this.theme().textPrimary)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                          if (grp.pinnedOrder > 0) {
                            SymbolGlyph($r('sys.symbol.pin'))
                              .fontSize(14)
                              .fontColor([this.theme().textMuted])
                          }
                          SymbolGlyph($r('sys.symbol.chevron_down'))
                            .fontSize(15)
                            .fontColor([this.theme().textMuted])
                            .rotate({ angle: grp.expanded ? 0 : -90 })
                        }
                        .width('100%')
                        .constraintSize({ minHeight: 46 })
                        .padding({ left: 10, right: 8, top: 8, bottom: 8 })
                        .borderRadius(10)
                        .alignItems(VerticalAlign.Center)
                        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
                        .onClick(() => {
                          if (Date.now() < this.v2SuppressRowClickUntil) {
                            return;
                          }
                          this.toggleDrawerGroupExpanded(grp.id);
                        })
                        .gesture(
                          LongPressGesture({ duration: 420 })
                            .onAction(() => {
                              this.openGroupContextMenu(grp);
                            })
                        )

                        if (grp.expanded) {
                          Column({ space: 2 }) {
                            if (grp.sessions.length === 0) {
                              Text('此分组暂无会话')
                                .fontSize(13.5)
                                .fontColor(this.theme().textMuted)
                                .padding({ left: 10, top: 8, bottom: 8 })
                            } else {
                              ForEach(grp.sessions, (sess: NativeSessionSummary) => {
                                this.buildDrawerSessionRow(sess)
                              }, (sess: NativeSessionSummary) => `grp_${grp.id}_${sess.key}_${sess.title}_${sess.status}_${sess.unread ? '1' : '0'}_${this.activeSessionKey === sess.key && !this.isDraftSession ? '1' : '0'}_${this.v2PinnedRevision}_${this.colorScheme}`)
                            }
                          }
                          .width('100%')
                          .padding({ left: 6, top: 2, bottom: 4 })
                          .margin({ left: 13 })
                          .border({ width: { left: 1 }, color: this.theme().divider })
                          .alignItems(HorizontalAlign.Start)
                        }
                      }
                      .width('100%')
                      .alignItems(HorizontalAlign.Start)
                    }, (grp: V2DrawerGroup) => `dgrp_${grp.id}_${grp.name}_${grp.expanded ? '1' : '0'}_${grp.sessions.length}_${grp.pinnedOrder}_${this.v2PinnedRevision}_${this.colorScheme}`)
                  }
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 2, bottom: Math.max(20, this.navBarHeightVp + 10) })
          .alignItems(HorizontalAlign.Start)
        }
        .align(Alignment.TopStart)
        .height('100%')
        .scrollBar(BarState.Off)
        .width('100%')
        }
        .mode(NavigationMode.Stack)
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .title(
          {
            builder: this.buildDrawerTopBar(),
            height: this.statusBarHeightVp + (this.v2Hosts.length > 0 ? 116 : 66)
          },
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
      }
      .width(this.getDrawerWidthVp())
      .height('100%')
      .translate({ x: -this.drawerInwardDirection() * this.getDrawerWidthVp() * (1 - this.drawerProgress) })
      .gesture(
        PanGesture({ direction: this.drawerOnRight ? PanDirection.Right : PanDirection.Left, distance: 12 })
          .onActionStart(() => this.beginDrawerDrag())
          .onActionUpdate((event: GestureEvent) => this.updateDrawerDrag(event.offsetX))
          .onActionEnd((event: GestureEvent) => this.endDrawerDrag(event.velocityX, false))
          .onActionCancel(() => this.cancelDrawerDrag())
      )
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildNewSessionOption(label: string, selected: boolean, onSelect: () => void,
    agentId: string = '', isGroup: boolean = false) {
    Row({ space: 10 }) {
      if (isGroup) {
        SymbolGlyph($r('sys.symbol.folder'))
          .fontSize(18)
          .fontColor([this.theme().textMuted])
      } else if (agentId.length > 0) {
        this.buildAgentBrandIcon(agentId, 21)
      }
      Text(label)
        .fontSize(14)
        .fontColor(this.theme().textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (selected) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(14)
          .fontColor([this.theme().accentSoftText])
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor(selected ? this.theme().accentSoftBg : this.theme().glassCardBg)
    .accessibilityText(selected ? `${label}，已选中` : label)
    .onClick(onSelect)
  }

  private newSessionSheetTitle(view: string): string {
    switch (view) {
      case 'group': return '选择分组';
      case 'agent': return '选择 Agent';
      case 'model': return '选择模型';
      case 'effort': return '选择思考强度';
      default: return '新建会话';
    }
  }

  private newSessionAgentLabel(agents: HostAgentOption[], agentId: string, loadState: string): string {
    const agent = agents.find((item: HostAgentOption) => item.id === agentId);
    return agent?.displayName ?? (loadState === 'error' ? '读取失败' : '正在读取 Agent…');
  }

  private newSessionModelValue(loadState: string, modelLabel: string): string {
    if (loadState === 'loading') {
      return '正在读取模型…';
    }
    if (loadState === 'error') {
      return '读取失败';
    }
    return modelLabel || '桌面默认模型';
  }

  @Builder
  private buildNewSessionSheet() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        if (this.newSessionSheetView !== 'main') {
          Button('返回')
            .height(32)
            .fontSize(13)
            .fontColor(this.theme().textSecondary)
            .backgroundColor(this.theme().glassIconBg)
            .borderRadius(16)
            .onClick(() => {
              this.newSessionSheetView = 'main';
            })
        }
        Text(this.newSessionSheetTitle(this.newSessionSheetView))
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
          .layoutWeight(1)
        this.buildV2CloseCircleButton(() => {
          this.showNewSessionSheet = false;
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.newSessionSheetView === 'main') {
        Column() {
          Row({ space: 9 }) {
            Text('分组')
              .fontSize(14)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            Text(this.newSessionGroupId === V2_DEFAULT_GROUP_ID
              ? '~（默认分组）' : (this.findSelectableGroupById(this.newSessionGroupId)?.name || '~（默认分组）'))
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 180 })
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([this.theme().textMuted])
          }
          .width('100%')
          .height(50)
          .padding({ left: 12, right: 12 })
          .onClick(() => { this.newSessionSheetView = 'group'; })

          Divider().color(this.theme().divider).strokeWidth(0.5)

          Row({ space: 9 }) {
            Text('Agent')
              .fontSize(14)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            if (this.newSessionAgentId.length > 0) {
              this.buildAgentBrandIcon(this.newSessionAgentId, 16)
            }
            Text(this.newSessionAgentLabel(this.newSessionAgents, this.newSessionAgentId, this.newSessionLoadState))
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 180 })
            if (this.newSessionAgents.length > 0) {
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(13)
                .fontColor([this.theme().textMuted])
            }
          }
          .width('100%')
          .height(50)
          .padding({ left: 12, right: 12 })
          .enabled(this.newSessionAgents.length > 0)
          .onClick(() => { this.newSessionSheetView = 'agent'; })

          Divider().color(this.theme().divider).strokeWidth(0.5)

          Row({ space: 9 }) {
            Text('模型')
              .fontSize(14)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            Text(this.newSessionModelValue(this.newSessionLoadState, this.newSessionModelLabel))
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 180 })
            if (this.newSessionLoadState === 'ready' && this.newSessionModels.length > 0) {
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(13)
                .fontColor([this.theme().textMuted])
            }
          }
          .width('100%')
          .height(50)
          .padding({ left: 12, right: 12 })
          .enabled(this.newSessionLoadState === 'ready' && this.newSessionModels.length > 0)
          .onClick(() => { this.newSessionSheetView = 'model'; })

          if (this.newSessionLoadState === 'ready' && this.newSessionEfforts.length > 0) {
            Divider().color(this.theme().divider).strokeWidth(0.5)

            Row({ space: 9 }) {
              Text('思考强度')
                .fontSize(14)
                .fontColor(this.theme().textPrimary)
                .layoutWeight(1)
              Text(OrcaNativeService.formatEffortShortLabel(
                this.newSessionEffort,
                this.newSessionEfforts.find((item: AgentEffortOption) => item.value === this.newSessionEffort)?.label ?? ''
              ))
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 180 })
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(13)
                .fontColor([this.theme().textMuted])
            }
            .width('100%')
            .height(50)
            .padding({ left: 12, right: 12 })
            .onClick(() => { this.newSessionSheetView = 'effort'; })
          }
        }
        .width('100%')
        .backgroundColor(this.theme().glassCardBg)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().glassBorder })

        if (this.newSessionLoadState === 'error') {
          Row({ space: 10 }) {
            Text(this.newSessionError)
              .fontSize(13)
              .fontColor(this.theme().dangerSoftText)
              .layoutWeight(1)
            Button('重试')
              .height(32)
              .fontSize(13)
              .fontColor(this.theme().accentSoftText)
              .backgroundColor(this.theme().accentSoftBg)
              .borderRadius(16)
              .onClick(() => {
                this.loadNewSessionOptions();
              })
          }
          .width('100%')
        }

        Button('开始会话')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().buttonPrimaryText)
          .backgroundColor(this.theme().buttonPrimaryBg)
          .borderRadius(22)
          .enabled(this.newSessionLoadState === 'ready')
          .onClick(() => {
            this.confirmNewSession();
          })
      } else {
        Scroll() {
          Column({ space: 6 }) {
            if (this.newSessionSheetView === 'group') {
              if (this.v2SelectableGroups.length === 0) {
                this.buildNewSessionOption('~（默认分组）', true, () => {
                  this.selectNewSessionGroup(V2_DEFAULT_GROUP_ID);
                }, '', true)
              }
              ForEach(this.v2SelectableGroups, (group: V2DrawerGroup) => {
                this.buildNewSessionOption(group.isDefault ? '~（默认分组）' : group.name,
                  group.id === this.newSessionGroupId, () => { this.selectNewSessionGroup(group.id); }, '', true)
              }, (group: V2DrawerGroup) => `${group.id}_${group.name}`)
            } else if (this.newSessionSheetView === 'agent') {
              ForEach(this.newSessionAgents, (agent: HostAgentOption) => {
                this.buildNewSessionOption(agent.displayName, agent.id === this.newSessionAgentId,
                  () => { this.selectNewSessionAgent(agent.id); }, agent.id)
              }, (agent: HostAgentOption) => agent.id)
            } else if (this.newSessionSheetView === 'model') {
              ForEach(this.newSessionModels, (model: AgentModelOption) => {
                this.buildNewSessionOption(model.label, model.id === this.newSessionModelId,
                  () => { this.selectNewSessionModel(model); })
              }, (model: AgentModelOption) => model.id)
            } else {
              ForEach(this.newSessionEfforts, (effort: AgentEffortOption) => {
                this.buildNewSessionOption(
                  OrcaNativeService.formatEffortShortLabel(effort.value, effort.label),
                  effort.value === this.newSessionEffort,
                  () => { this.selectNewSessionEffort(effort); }
                )
              }, (effort: AgentEffortOption) => effort.value)
            }
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 320 })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildV2TaskSettingsSheet() {
    Column({ space: 14 }) {
        if (this.taskSheetView === 'main') {
          Row({ space: 10 }) {
            Text('任务运行设置')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            this.buildV2CloseCircleButton(() => {
              this.showTaskSettingsSheet = false;
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Column() {
            // Row 1: 主机
            Row({ space: 10 }) {
              Text('主机')
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
              Blank()
              SymbolGlyph($r('sys.symbol.pc'))
                .fontSize(14)
                .fontColor([this.theme().textMuted])
              Text(this.v2HostName)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textPrimary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 180 })
              if (this.isDraftSession) {
                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(14)
                  .fontColor([this.theme().textMuted])
              }
            }
            .width('100%')
            .height(50)
            .padding({ left: 14, right: 14 })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              if (this.isDraftSession) {
                this.taskSheetView = 'host';
              }
            })

            Divider().color(this.theme().divider).strokeWidth(0.5).margin({ left: 14, right: 14 })

            // Row 2: 分组
            Row({ space: 10 }) {
              Text('分组')
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
              Blank()
              SymbolGlyph($r('sys.symbol.folder'))
                .fontSize(14)
                .fontColor([this.theme().textMuted])
              Text(this.resolveCurrentHeaderGroupName())
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textPrimary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 180 })
              if (this.isDraftSession) {
                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(14)
                  .fontColor([this.theme().textMuted])
              }
            }
            .width('100%')
            .height(50)
            .padding({ left: 14, right: 14 })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              if (this.isDraftSession) {
                this.taskSheetView = 'group';
              }
            })

            // Row 3: Agent (editable for BOTH blank drafts AND already-created native chat sessions!)
            if (this.canSwitchSessionAgent()) {
              Divider().color(this.theme().divider).strokeWidth(0.5).margin({ left: 14, right: 14 })

              Row({ space: 10 }) {
                Text('Agent')
                  .fontSize(14)
                  .fontColor(this.theme().textSecondary)
                Blank()
                this.buildActiveAgentBrandIcon(16)
                Text(V2WorkspaceHelper.formatAgentDisplayName(this.agentName))
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().textPrimary)
                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(14)
                  .fontColor([this.theme().textMuted])
              }
              .width('100%')
              .height(50)
              .padding({ left: 14, right: 14 })
              .alignItems(VerticalAlign.Center)
              .onClick(() => {
                this.taskSheetView = 'agent';
                this.ensureHostAgentsLoaded(false);
              })
            }
          }
          .width('100%')
          .backgroundColor(this.theme().glassCardBg)
          .borderRadius(16)
          .border({ width: 1, color: this.theme().glassBorder })
        } else if (this.taskSheetView === 'host') {
          Row({ space: 10 }) {
            Button() {
              Row({ space: 3 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(14)
                  .fontColor([this.theme().textSecondary])
                Text('返回')
                  .fontSize(13)
                  .fontColor(this.theme().textSecondary)
              }
            }
            .height(30)
            .padding({ left: 8, right: 10 })
            .backgroundColor(this.theme().glassIconBg)
            .borderRadius(15)
            .border({ width: 1, color: this.theme().glassIconBorder })
            .onClick(() => {
              this.taskSheetView = 'main';
            })

            Text('选择主机')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            this.buildV2CloseCircleButton(() => {
              this.showTaskSettingsSheet = false;
              this.taskSheetView = 'main';
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.v2Hosts, (h: PairedHostRecord) => {
                Row({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.pc'))
                    .fontSize(16)
                    .fontColor([h.id === this.hostId ? this.theme().accentSoftText : this.theme().textSecondary])
                  Column({ space: 2 }) {
                    Text(h.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(h.relay ? 'Cloud Relay · 局域网' : h.endpoint)
                      .fontSize(11)
                      .fontColor(this.theme().textMuted)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (h.id === this.hostId) {
                    Text('✓')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().accentSoftText)
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .backgroundColor(h.id === this.hostId ? this.theme().accentSoftBg : this.theme().glassCardBg)
                .borderRadius(14)
                .border({
                  width: 1,
                  color: h.id === this.hostId ? this.theme().accent : this.theme().glassBorder
                })
                .onClick(() => {
                  this.switchDraftHost(h.id);
                })
              }, (h: PairedHostRecord) => `th_${h.id}_${h.id === this.hostId ? '1' : '0'}_${this.colorScheme}`)
            }
            .width('100%')
          }
          .constraintSize({ maxHeight: 320 })
          .scrollBar(BarState.Off)
          .width('100%')
        } else if (this.taskSheetView === 'group') {
          Row({ space: 10 }) {
            Button() {
              Row({ space: 3 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(14)
                  .fontColor([this.theme().textSecondary])
                Text('返回')
                  .fontSize(13)
                  .fontColor(this.theme().textSecondary)
              }
            }
            .height(30)
            .padding({ left: 8, right: 10 })
            .backgroundColor(this.theme().glassIconBg)
            .borderRadius(15)
            .border({ width: 1, color: this.theme().glassIconBorder })
            .onClick(() => {
              this.taskSheetView = 'main';
            })

            Text('选择分组')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            this.buildV2CloseCircleButton(() => {
              this.showTaskSettingsSheet = false;
              this.taskSheetView = 'main';
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // Create New Group entry
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.plus'))
              .fontSize(15)
              .fontColor([this.theme().accentSoftText])
            Text('新建分组')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().accentSoftText)
          }
          .width('100%')
          .height(44)
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.theme().accentSoftBg)
          .borderRadius(12)
          .border({ width: 1, color: this.theme().glassBorder })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.newGroupNameInput = '';
            this.newGroupError = '';
            this.taskSheetView = 'create-group';
          })

          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.v2SelectableGroups, (grp: V2DrawerGroup) => {
                Row({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.folder'))
                    .fontSize(15)
                    .fontColor([grp.id === this.draftGroupId ? this.theme().accentSoftText : this.theme().textSecondary])
                  Text(grp.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.theme().textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (grp.id === this.draftGroupId) {
                    Text('✓')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().accentSoftText)
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .backgroundColor(grp.id === this.draftGroupId ? this.theme().accentSoftBg : this.theme().glassCardBg)
                .borderRadius(14)
                .border({
                  width: 1,
                  color: grp.id === this.draftGroupId ? this.theme().accent : this.theme().glassBorder
                })
                .onClick(() => {
                  this.selectDraftGroup(grp.id);
                })
              }, (grp: V2DrawerGroup) => `tg_${grp.id}_${grp.name}_${grp.id === this.draftGroupId ? '1' : '0'}_${this.colorScheme}`)
            }
            .width('100%')
          }
          .constraintSize({ maxHeight: 280 })
          .scrollBar(BarState.Off)
          .width('100%')
        } else if (this.taskSheetView === 'create-group') {
          Row({ space: 10 }) {
            Button() {
              Row({ space: 3 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(14)
                  .fontColor([this.theme().textSecondary])
                Text('返回')
                  .fontSize(13)
                  .fontColor(this.theme().textSecondary)
              }
            }
            .height(30)
            .padding({ left: 8, right: 10 })
            .backgroundColor(this.theme().glassIconBg)
            .borderRadius(15)
            .border({ width: 1, color: this.theme().glassIconBorder })
            .onClick(() => {
              this.newGroupError = '';
              this.taskSheetView = 'group';
            })

            Text('新建分组')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            this.buildV2CloseCircleButton(() => {
              this.showTaskSettingsSheet = false;
              this.taskSheetView = 'main';
              this.newGroupError = '';
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          TextInput({ placeholder: '输入分组名称', text: this.newGroupNameInput })
            .placeholderColor(this.theme().textMuted)
            .fontColor(this.theme().textPrimary)
            .fontSize(14)
            .backgroundColor(this.theme().inputBg)
            .borderRadius(12)
            .border({
              width: 1,
              color: this.newGroupError.length > 0 ? this.theme().dangerSoftText : this.theme().glassBorder
            })
            .height(44)
            .width('100%')
            .padding({ left: 12, right: 12 })
            .onChange((val: string) => {
              this.newGroupNameInput = val;
              if (this.newGroupError.length > 0) {
                this.newGroupError = '';
              }
            })

          if (this.newGroupError.length > 0) {
            Text(this.newGroupError)
              .fontSize(12)
              .fontColor(this.theme().dangerSoftText)
              .width('100%')
          }

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .onClick(() => {
                this.newGroupError = '';
                this.taskSheetView = 'group';
              })

            Button('创建并选中')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(12)
              .onClick(() => {
                this.handleConfirmCreateGroup();
              })
          }
          .width('100%')
        } else {
          // Agent sub-view
          Row({ space: 10 }) {
            Button() {
              Row({ space: 3 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(14)
                  .fontColor([this.theme().textSecondary])
                Text('返回')
                  .fontSize(13)
                  .fontColor(this.theme().textSecondary)
              }
            }
            .height(30)
            .padding({ left: 8, right: 10 })
            .backgroundColor(this.theme().glassIconBg)
            .borderRadius(15)
            .border({ width: 1, color: this.theme().glassIconBorder })
            .onClick(() => {
              this.taskSheetView = 'main';
            })

            Text('选择 Agent')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            this.buildV2CloseCircleButton(() => {
              this.showTaskSettingsSheet = false;
              this.taskSheetView = 'main';
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.loadingHostAgents && this.availableHostAgents.length === 0) {
            Row({ space: 10 }) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(this.theme().accent)
              Text('正在获取主机开放的 Agent 列表...')
                .fontSize(13)
                .fontColor(this.theme().textMuted)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 28, bottom: 28 })
          } else if (this.availableHostAgents.length === 0) {
            Column({ space: 8 }) {
              Text('当前主机暂未返回可用 Agent')
                .fontSize(14)
                .fontColor(this.theme().textSecondary)
              Button('重新获取')
                .height(34)
                .fontSize(13)
                .fontColor(this.theme().accentSoftText)
                .backgroundColor(this.theme().accentSoftBg)
                .borderRadius(17)
                .padding({ left: 16, right: 16 })
                .onClick(() => {
                  this.ensureHostAgentsLoaded(true);
                })
            }
            .width('100%')
            .padding({ top: 24, bottom: 24 })
            .alignItems(HorizontalAlign.Center)
          } else {
            Row() {
              Text(`${this.v2HostName} 已开放 ${this.availableHostAgents.length} 个 Agent`)
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .layoutWeight(1)
              if (this.loadingHostAgents) {
                LoadingProgress()
                  .width(14)
                  .height(14)
                  .color(this.theme().accent)
              } else {
                Text('刷新')
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.theme().accentSoftText)
                  .padding({ left: 8, right: 4, top: 2, bottom: 2 })
                  .onClick(() => {
                    this.ensureHostAgentsLoaded(true);
                  })
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Scroll() {
              Column({ space: 8 }) {
                ForEach(this.availableHostAgents, (item: HostAgentOption) => {
                  Row({ space: 12 }) {
                    this.buildAgentBrandIcon(item.id, 24)
                    Column({ space: 2 }) {
                      Row({ space: 6 }) {
                        Text(item.displayName)
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(this.theme().textPrimary)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (item.displayName.toLowerCase() !== item.id.toLowerCase()) {
                          Text(item.id)
                            .fontSize(11)
                            .fontColor(this.theme().textMuted)
                            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                            .backgroundColor(this.theme().glassIconBg)
                            .borderRadius(6)
                        }
                        if (item.isDefault) {
                          Text('默认')
                            .fontSize(10.5)
                            .fontColor(this.theme().accentSoftText)
                            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                            .backgroundColor(this.theme().accentSoftBg)
                            .borderRadius(6)
                        }
                      }
                      .alignItems(VerticalAlign.Center)
                      Text(item.subtitle)
                        .fontSize(12)
                        .fontColor(this.theme().textMuted)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (
                      V2WorkspaceHelper.sessionAgentKey(this.activeDisplayedAgent()) ===
                      V2WorkspaceHelper.sessionAgentKey(item.id)
                    ) {
                      Text('✓')
                        .fontSize(15)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(this.theme().accentSoftText)
                    }
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 11, bottom: 11 })
                  .backgroundColor(
                    V2WorkspaceHelper.sessionAgentKey(this.activeDisplayedAgent()) ===
                    V2WorkspaceHelper.sessionAgentKey(item.id)
                      ? this.theme().accentSoftBg
                      : this.theme().glassCardBg
                  )
                  .borderRadius(14)
                  .border({
                    width: 1,
                    color: V2WorkspaceHelper.sessionAgentKey(this.activeDisplayedAgent()) ===
                    V2WorkspaceHelper.sessionAgentKey(item.id)
                      ? this.theme().accent
                      : this.theme().glassBorder
                  })
                  .onClick(() => {
                    this.selectSessionAgent(item.id);
                  })
                }, (item: HostAgentOption) => `agent_${item.id}_${this.activeDisplayedAgent()}_${this.colorScheme}`)
              }
              .width('100%')
            }
            .width('100%')
            .constraintSize({ maxHeight: 400 })
            .scrollBar(BarState.Off)
          }
        }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildV2HostPickerSheet() {
    Column({ space: 14 }) {
        Row({ space: 10 }) {
          Text(this.hostManageMode ? '管理已配对主机' : '选择主机')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .layoutWeight(1)

          this.buildV2CloseCircleButton(() => {
            this.showHostPickerSheet = false;
            this.hostManageMode = false;
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.v2Hosts.length === 0) {
          Text('暂无已配对主机')
            .fontSize(13)
            .fontColor(this.theme().textMuted)
            .padding({ top: 16, bottom: 16 })
        } else {
          Scroll() {
            Column() {
              ForEach(this.v2Hosts, (h: PairedHostRecord) => {
                Row({ space: 10 }) {
                  Stack({ alignContent: Alignment.BottomEnd }) {
                    SymbolGlyph($r('sys.symbol.pc'))
                      .fontSize(18)
                      .fontColor([h.id === this.hostId ? this.theme().accentSoftText : this.theme().textSecondary])
                    if (h.id === this.hostId) {
                      Circle({ width: 7, height: 7 })
                        .fill(this.connectionState === 'connected' ? '#3FB950' : '#8B95A5')
                    }
                  }
                  .width(24)
                  .height(24)

                  Column({ space: 2 }) {
                    Text(h.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(
                      h.id === this.hostId
                        ? this.hostConnectionCaption()
                        : (h.relay ? 'Cloud Relay' : h.endpoint)
                    )
                      .fontSize(11)
                      .fontColor(this.theme().textMuted)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (this.hostManageMode) {
                    Button('移除')
                      .fontSize(12)
                      .fontColor(this.theme().dangerSoftText)
                      .backgroundColor(this.theme().dangerSoftBg)
                      .borderRadius(8)
                      .height(30)
                      .padding({ left: 12, right: 12 })
                      .onClick(() => {
                        this.hostPendingDelete = h;
                      })
                  } else if (h.id === this.hostId) {
                    Text('✓')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().accentSoftText)
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .backgroundColor(h.id === this.hostId ? this.theme().accentSoftBg : Color.Transparent)
                .border({ width: { bottom: 0.5 }, color: this.theme().divider })
                .onClick(() => {
                  if (this.hostManageMode) {
                    return;
                  }
                  this.showHostPickerSheet = false;
                  if (h.id === this.hostId && this.v2HomeState === 'chat' && this.resolveHostBadgeState(false) === 'offline') {
                    this.initSession(true);
                  } else if (h.id !== this.hostId || this.v2HomeState === 'host-offline') {
                    this.selectAndConnectHost(h.id, false);
                  }
                })
              }, (h: PairedHostRecord) => `hp_${h.id}_${h.id === this.hostId ? '1' : '0'}_${this.hostManageMode ? 'm' : 'n'}_${this.connectionState}_${this.colorScheme}`)
            }
            .width('100%')
            .backgroundColor(this.theme().glassCardBg)
            .borderRadius(20)
            .border({ width: 1, color: this.theme().glassBorder })
            .clip(true)
          }
          .constraintSize({ maxHeight: 300 })
          .scrollBar(BarState.Off)
          .width('100%')
        }

        Row({ space: 10 }) {
          Button('配对主机')
            .layoutWeight(1)
            .height(44)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .borderRadius(22)
            .onClick(() => {
              this.showHostPickerSheet = false;
              this.hostManageMode = false;
              this.closeDrawerAnimated(true);
              router.pushUrl({ url: 'pages/PairPage' }).catch(() => {});
            })

          if (this.v2Hosts.length > 0) {
            Button(this.hostManageMode ? '返回选择' : '管理主机')
              .layoutWeight(1)
              .height(44)
              .fontSize(14)
              .fontColor(this.theme().textPrimary)
              .backgroundColor(this.theme().glassIconBg)
              .border({ width: 1, color: this.theme().glassIconBorder })
              .borderRadius(22)
              .onClick(() => {
                this.hostManageMode = !this.hostManageMode;
              })
          }
        }
        .width('100%')
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildV2ContextMenuSheet() {
    Column({ space: 12 }) {
        Row({ space: 10 }) {
          Text(
            this.contextMenuKind === 'session'
              ? (this.contextSession ? this.contextSession.title : '会话操作')
              : (this.contextGroup ? this.contextGroup.name : '分组操作')
          )
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          this.buildV2CloseCircleButton(() => {
            this.showContextMenu = false;
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Column({ space: 8 }) {
          if (this.contextMenuKind === 'group' && this.contextGroup) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.message_badge_plus'))
                .fontSize(17)
                .fontColor([this.theme().accentSoftText])
              Text('新建会话')
                .fontSize(15)
                .fontColor(this.theme().textPrimary)
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.theme().glassCardBg)
            .borderRadius(12)
            .border({ width: 1, color: this.theme().glassBorder })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              const gid = this.contextGroup ? this.contextGroup.id : V2_DEFAULT_GROUP_ID;
              this.showContextMenu = false;
              this.startDraftSession(gid);
            })
          }

          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.pin'))
              .fontSize(17)
              .fontColor([this.theme().textSecondary])
            Text(
              this.contextMenuKind === 'session' && this.contextSession
                ? (this.isDrawerSessionPinned(this.contextSession.key) ? '取消置顶' : '置顶')
                : (this.contextGroup && this.contextGroup.pinnedOrder > 0 ? '取消置顶' : '置顶')
            )
              .fontSize(15)
              .fontColor(this.theme().textPrimary)
          }
          .width('100%')
          .height(46)
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.theme().glassCardBg)
          .borderRadius(12)
          .border({ width: 1, color: this.theme().glassBorder })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.handleContextTogglePin();
          })

          if (this.contextMenuKind === 'session' && this.contextSession) {
            Row({ space: 10 }) {
              if (this.contextSession.unread) {
                SymbolGlyph($r('sys.symbol.checkmark'))
                  .fontSize(16)
                  .fontColor([this.theme().greenSoftText])
              } else {
                Stack({ alignContent: Alignment.Center }) {
                  Circle({ width: 9, height: 9 })
                    .fill(this.theme().accent)
                }
                .width(17)
                .height(17)
              }
              Text(this.contextSession.unread ? '标为已读' : '标记未读')
                .fontSize(15)
                .fontColor(this.theme().textPrimary)
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.theme().glassCardBg)
            .borderRadius(12)
            .border({ width: 1, color: this.theme().glassBorder })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.handleContextToggleUnread();
            })
          }

          if (this.contextMenuKind === 'session' || (this.contextGroup && !this.contextGroup.isDefault)) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.pencil_line'))
                .fontSize(17)
                .fontColor([this.theme().textSecondary])
              Text('重命名')
                .fontSize(15)
                .fontColor(this.theme().textPrimary)
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.theme().glassCardBg)
            .borderRadius(12)
            .border({ width: 1, color: this.theme().glassBorder })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.openContextRenameModal();
            })
          }

          if ((this.contextMenuKind === 'session' && this.contextSession) ||
            (this.contextMenuKind === 'group' && this.contextGroup && !this.contextGroup.isDefault)) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.eye_slash'))
                .fontSize(17)
                .fontColor([this.theme().textSecondary])
              Text(this.contextMenuKind === 'group' ? '隐藏分组' : '隐藏会话')
                .fontSize(15)
                .fontColor(this.theme().textPrimary)
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.theme().glassCardBg)
            .borderRadius(12)
            .border({ width: 1, color: this.theme().glassBorder })
            .alignItems(VerticalAlign.Center)
            .enabled(!this.savingVisibility)
            .onClick(() => {
              if (this.contextMenuKind === 'group') {
                this.showContextMenu = false;
                this.showHideGroupModal = true;
              } else {
                this.handleContextHideSession();
              }
            })
          }

          if (this.contextMenuKind === 'session' && this.contextSession) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.trash'))
                .fontSize(17)
                .fontColor([this.theme().dangerSoftText])
              Text(this.contextSession.kind === 'terminal' ? '关闭终端' : '删除会话')
                .fontSize(15)
                .fontColor(this.theme().dangerSoftText)
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.theme().dangerSoftBg)
            .borderRadius(12)
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.showContextMenu = false;
              this.showDeleteSessionModal = true;
            })
          }
        }
        .width('100%')
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildModelSheetContent() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('模型')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().textPrimary)
          .layoutWeight(1)
        this.buildV2CloseCircleButton(() => {
          this.showModelSheet = false;
        }, !this.switchingModel)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.loadingModels) {
        Row({ space: 10 }) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.theme().accent)
          Text('正在读取可用模型...')
            .fontSize(13)
            .fontColor(this.theme().textMuted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .justifyContent(FlexAlign.Center)
      } else if (this.availableModels.length === 0) {
        Column({ space: 10 }) {
          Text('当前 Agent 暂未上报可选模型，将使用桌面端默认配置。')
            .fontSize(13)
            .fontColor(this.theme().textMuted)
            .textAlign(TextAlign.Center)
          Button('刷新列表')
            .fontSize(13)
            .fontColor(this.theme().accentSoftText)
            .backgroundColor(this.theme().accentSoftBg)
            .borderRadius(10)
            .height(34)
            .padding({ left: 14, right: 14 })
            .onClick(() => {
              this.loadSessionModels();
            })
        }
        .width('100%')
        .padding({ top: 16, bottom: 16 })
        .alignItems(HorizontalAlign.Center)
      } else {
        if (this.availableEfforts.length > 0) {
          Column({ space: 5 }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.bolt'))
                .fontSize(13)
                .fontColor([this.effortAccentColor()])
              Text('思考强度')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().textSecondary)
              Blank()
              Text(
                this.switchingModel
                  ? '切换中…'
                  : OrcaNativeService.formatEffortShortLabel(
                    this.availableEfforts[this.activeEffortIndex()]?.value ?? this.currentEffort,
                    this.availableEfforts[this.activeEffortIndex()]?.label ?? ''
                  )
              )
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.effortBadgeTextColor(this.effortTierForIndex(this.activeEffortIndex())))
                .backgroundColor(this.effortBadgeBgColor(this.effortTierForIndex(this.activeEffortIndex())))
                .borderRadius(9)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            if (this.availableEfforts.length > 1) {
              Slider({
                value: this.activeEffortIndex(),
                min: 0,
                max: this.availableEfforts.length - 1,
                step: 1,
                style: SliderStyle.InSet
              })
                .width('100%')
                .height(24)
                .trackThickness(20)
                .blockColor('#FFFFFF')
                .blockSize({ width: 16, height: 16 })
                .trackColor(this.theme().isDark ? '#1AFFFFFF' : '#140F172A')
                .selectedColor(this.effortSliderSelectedGradient())
                .showSteps(true)
                .stepSize(3.5)
                .stepColor(this.theme().isDark ? '#59FFFFFF' : '#3D0F172A')
                .enableHapticFeedback(true)
                .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK)
                .enabled(!this.switchingModel)
                .opacity(this.switchingModel ? 0.55 : 1)
                .onChange((value: number, mode: SliderChangeMode) => {
                  if (this.switchingModel || this.availableEfforts.length === 0) {
                    return;
                  }
                  const idx = Math.max(0, Math.min(this.availableEfforts.length - 1, Math.round(value)));
                  if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                    if (this.effortDragPreviewIdx !== idx) {
                      this.effortDragPreviewIdx = idx;
                    }
                  } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                    const chosen = this.availableEfforts[idx];
                    if (chosen) {
                      this.effortDragPreviewIdx = idx;
                      this.handleSelectEffort(chosen);
                    } else {
                      this.effortDragPreviewIdx = -1;
                    }
                  }
                })
            }

            Row({ space: 0 }) {
              ForEach(this.availableEfforts, (effort: AgentEffortOption, idx: number) => {
                Text(OrcaNativeService.formatEffortShortLabel(effort.value, effort.label))
                  .layoutWeight(1)
                  .fontSize(11)
                  .lineHeight(15)
                  .fontWeight(idx === this.activeEffortIndex() ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(idx === this.activeEffortIndex() ? this.effortAccentColor() : this.theme().textMuted)
                  .animation({ duration: 150, curve: Curve.EaseOut })
                  .textAlign(
                    idx === 0
                      ? TextAlign.Start
                      : (idx === this.availableEfforts.length - 1 ? TextAlign.End : TextAlign.Center)
                  )
                  .maxLines(1)
                  .enabled(!this.switchingModel)
                  .onClick(() => {
                    this.handleSelectEffort(effort);
                  })
              }, (effort: AgentEffortOption) => `eff_${effort.value}_${this.colorScheme}`)
            }
            .width('100%')
            .padding({ left: 6, right: 6 })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 9, bottom: 8 })
          .borderRadius(16)
          .backgroundColor(this.theme().glassCardBg)
          .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
          .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
        }

        Scroll() {
          Column() {
            ForEach(this.availableModels, (opt: AgentModelOption, idx: number) => {
              Row({ space: 12 }) {
                Text(opt.label)
                  .fontSize(15)
                  .fontWeight(opt.id === this.currentModelId ? 600 : 400)
                  .fontColor(this.theme().textPrimary)
                  .layoutWeight(1)

                if (opt.id === this.currentModelId) {
                  Text('✓')
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.effortAccentColor())
                }
              }
              .width('100%')
              .constraintSize({ minHeight: 48 })
              .padding({ left: 6, right: 6, top: 10, bottom: 10 })
              .border({
                width: { bottom: idx < this.availableModels.length - 1 ? 0.5 : 0 },
                color: this.theme().divider
              })
              .accessibilityText(opt.id === this.currentModelId ? `${opt.label}，当前使用` : opt.label)
              .enabled(!this.switchingModel)
              .onClick(() => {
                this.effortDragPreviewIdx = -1;
                this.handleSelectModel(opt);
              })
            }, (opt: AgentModelOption, idx: number) => `${opt.id}_${idx}_${opt.id === this.currentModelId ? '1' : '0'}_${this.colorScheme}`)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: this.availableEfforts.length > 0 ? 330 : 350 })
        .scrollBar(BarState.Off)
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildAttachSheetContent() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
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
        .backgroundColor(this.theme().glassCardBg)
        .borderRadius(14)
        .border({ width: 1, color: this.theme().glassBorder })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          this.handleTakePhoto();
        })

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
        .backgroundColor(this.theme().glassCardBg)
        .borderRadius(14)
        .border({ width: 1, color: this.theme().glassBorder })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          this.handlePickMedia();
        })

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
        .backgroundColor(this.theme().glassCardBg)
        .borderRadius(14)
        .border({ width: 1, color: this.theme().glassBorder })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          this.handlePickDocuments();
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 20, bottom: Math.max(26, this.navBarHeightVp + 14) })
  }

  @Builder
  private buildV2Dialogs() {
    // 1. Create Group Modal (inside Task Settings -> 选择分组 -> 新建分组)
    if (this.showCreateGroupModal) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme().scrimBg)
          .onClick(() => {
            this.showCreateGroupModal = false;
            this.newGroupError = '';
          })

        Column({ space: 12 }) {
          Row() {
            Text('新建分组')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            this.buildV2CloseCircleButton(() => {
              this.showCreateGroupModal = false;
              this.newGroupError = '';
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          TextInput({ placeholder: '输入分组名称', text: this.newGroupNameInput })
            .placeholderColor(this.theme().textMuted)
            .fontColor(this.theme().textPrimary)
            .fontSize(14)
            .backgroundColor(this.theme().inputBg)
            .borderRadius(12)
            .border({
              width: 1,
              color: this.newGroupError.length > 0 ? this.theme().dangerSoftText : this.theme().glassBorder
            })
            .height(44)
            .width('100%')
            .padding({ left: 12, right: 12 })
            .onChange((val: string) => {
              this.newGroupNameInput = val;
              if (this.newGroupError.length > 0) {
                this.newGroupError = '';
              }
            })

          if (this.newGroupError.length > 0) {
            Text(this.newGroupError)
              .fontSize(12)
              .fontColor(this.theme().dangerSoftText)
              .width('100%')
          }

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .onClick(() => {
                this.showCreateGroupModal = false;
                this.newGroupError = '';
              })

            Button('创建并选中')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(12)
              .onClick(() => {
                this.handleConfirmCreateGroup();
              })
          }
          .width('100%')
        }
        .width('86%')
        .padding(18)
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.04,
          color: this.theme().isDark ? '#D6151C28' : '#E6F9FBFF'
        })
        .border({ width: 1, color: this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF' })
        .shadow({
          radius: 26,
          color: this.theme().isDark ? '#66000000' : '#240F172A',
          offsetX: 0,
          offsetY: 8
        })
      }
      .width('100%')
      .height('100%')
    }

    // 2. Rename Session / Group Modal
    if (this.showRenameModal) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme().scrimBg)
          .onClick(() => {
            if (!this.isMutatingDrawerItem) {
              this.showRenameModal = false;
            }
          })

        Column({ space: 12 }) {
          Row() {
            Text(this.renameTargetKind === 'session' ? '重命名会话' : '重命名分组')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)
            this.buildV2CloseCircleButton(() => {
              this.showRenameModal = false;
            }, !this.isMutatingDrawerItem)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          TextInput({ placeholder: '输入新名称', text: this.renameInputText })
            .placeholderColor(this.theme().textMuted)
            .fontColor(this.theme().textPrimary)
            .fontSize(14)
            .backgroundColor(this.theme().inputBg)
            .borderRadius(12)
            .border({
              width: 1,
              color: this.renameError.length > 0 ? this.theme().dangerSoftText : this.theme().glassBorder
            })
            .height(44)
            .width('100%')
            .padding({ left: 12, right: 12 })
            .onChange((val: string) => {
              this.renameInputText = val;
              if (this.renameError.length > 0) {
                this.renameError = '';
              }
            })

          if (this.renameError.length > 0) {
            Text(this.renameError)
              .fontSize(12)
              .fontColor(this.theme().dangerSoftText)
              .width('100%')
          }

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .enabled(!this.isMutatingDrawerItem)
              .onClick(() => {
                this.showRenameModal = false;
              })

            Button(this.isMutatingDrawerItem ? '保存中...' : '保存')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(12)
              .enabled(!this.isMutatingDrawerItem)
              .onClick(() => {
                this.handleConfirmRenameModal();
              })
          }
          .width('100%')
        }
        .width('86%')
        .padding(18)
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.04,
          color: this.theme().isDark ? '#D6151C28' : '#E6F9FBFF'
        })
        .border({ width: 1, color: this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF' })
        .shadow({
          radius: 26,
          color: this.theme().isDark ? '#66000000' : '#240F172A',
          offsetX: 0,
          offsetY: 8
        })
      }
      .width('100%')
      .height('100%')
    }

    // 3. Delete Session Confirmation Modal
    if (this.showDeleteSessionModal && this.contextSession) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme().scrimBg)
          .onClick(() => {
            if (!this.isMutatingDrawerItem) {
              this.showDeleteSessionModal = false;
            }
          })

        Column({ space: 14 }) {
          Text(this.contextSession.kind === 'terminal' ? '确认关闭终端？' : '确认删除会话？')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
          Text(
            this.contextSession.kind === 'terminal'
              ? `将关闭桌面端终端「${this.contextSession.title}」，运行中的命令行进程也会中止。`
              : `将删除「${this.contextSession.title}」，该操作无法撤销。`
          )
            .fontSize(13)
            .lineHeight(20)
            .fontColor(this.theme().textSecondary)

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .enabled(!this.isMutatingDrawerItem)
              .onClick(() => {
                this.showDeleteSessionModal = false;
              })

            Button(
              this.isMutatingDrawerItem
                ? (this.contextSession.kind === 'terminal' ? '关闭中...' : '删除中...')
                : (this.contextSession.kind === 'terminal' ? '关闭终端' : '删除')
            )
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor('#DA3633')
              .borderRadius(12)
              .enabled(!this.isMutatingDrawerItem)
              .onClick(() => {
                this.handleConfirmDeleteSession();
              })
          }
          .width('100%')
        }
        .width('84%')
        .padding(18)
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.04,
          color: this.theme().isDark ? '#D6151C28' : '#E6F9FBFF'
        })
        .border({ width: 1, color: this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF' })
        .shadow({
          radius: 26,
          color: this.theme().isDark ? '#66000000' : '#240F172A',
          offsetX: 0,
          offsetY: 8
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
    }

    // 4. Hide Group Confirmation Modal
    if (this.showHideGroupModal && this.contextGroup) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme().scrimBg)
          .onClick(() => {
            if (!this.savingVisibility) {
              this.showHideGroupModal = false;
            }
          })

        Column({ space: 14 }) {
          Text('隐藏分组？')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
          Text(`「${this.contextGroup.name}」将从抽屉的分组列表中隐藏。仍可从「最近」打开此分组的会话。`)
            .fontSize(13)
            .lineHeight(20)
            .fontColor(this.theme().textSecondary)

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .enabled(!this.savingVisibility)
              .onClick(() => {
                this.showHideGroupModal = false;
              })

            Button(this.savingVisibility ? '正在隐藏…' : '隐藏分组')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().buttonPrimaryText)
              .backgroundColor(this.theme().buttonPrimaryBg)
              .borderRadius(12)
              .enabled(!this.savingVisibility)
              .onClick(() => {
                this.handleContextHideGroup();
              })
          }
          .width('100%')
        }
        .width('84%')
        .padding(18)
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.04,
          color: this.theme().isDark ? '#D6151C28' : '#E6F9FBFF'
        })
        .border({ width: 1, color: this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF' })
        .shadow({
          radius: 26,
          color: this.theme().isDark ? '#66000000' : '#240F172A',
          offsetX: 0,
          offsetY: 8
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
    }

    // 5. Remove Paired Host Confirmation Modal
    if (this.hostPendingDelete !== null) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme().scrimBg)
          .onClick(() => {
            this.hostPendingDelete = null;
          })

        Column({ space: 14 }) {
          Text('移除已配对主机？')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
          Text(`移除「${this.hostPendingDelete.name}」后，如需再次访问请重新配对。`)
            .fontSize(13)
            .lineHeight(20)
            .fontColor(this.theme().textSecondary)

          Row({ space: 10 }) {
            Button('取消')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(12)
              .onClick(() => {
                this.hostPendingDelete = null;
              })

            Button('移除主机')
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor('#DA3633')
              .borderRadius(12)
              .onClick(() => {
                this.handleConfirmRemoveHost();
              })
          }
          .width('100%')
        }
        .width('84%')
        .padding(18)
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.04,
          color: this.theme().isDark ? '#D6151C28' : '#E6F9FBFF'
        })
        .border({ width: 1, color: this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF' })
        .shadow({
          radius: 26,
          color: this.theme().isDark ? '#66000000' : '#240F172A',
          offsetX: 0,
          offsetY: 8
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
    }
  }

  @Builder
  private buildHiddenItemsSheet() {
    V2HiddenItemsSheet({
      colorScheme: this.colorScheme,
      navBarHeightVp: this.navBarHeightVp,
      hostName: this.v2HostName,
      groups: this.v2HiddenGroups,
      sessions: this.v2HiddenSessions,
      kind: this.hiddenItemKind,
      phase: this.hiddenItemsPhase,
      notice: this.hiddenItemsNotice,
      failedId: this.hiddenRestoreErrorId,
      saving: this.savingVisibility,
      onSelect: (kind: 'group' | 'session') => {
        this.hiddenItemKind = kind;
        this.hiddenItemsNotice = '';
        this.hiddenRestoreErrorId = '';
      },
      onRestore: (id: string) => this.restoreHiddenItem(id),
      onRetry: () => this.loadHiddenItems(),
      onClose: () => { this.showHiddenItemsSheet = false; }
    })
  }

  private resetBotsHost(hostId: string): void {
    if (hostId !== this.botsHostId) {
      this.botsRequest += 1;
      this.botsHostId = hostId;
      this.botsCatalog = null;
      this.botsPhase = 'loading';
      this.botHomeRoute = null;
      this.botSideRequest += 1;
      this.botSideTitle = '';
    }
  }

  private confirmedHomeBot(sessionId: string): OrcaBot | undefined {
    if (!sessionId || this.botsHostId !== this.hostId) {
      return undefined;
    }
    return this.botsCatalog?.bots.find((bot: OrcaBot) => bot.homeSessionId === sessionId);
  }

  private isBotHomeSession(sessionId: string): boolean {
    if (!sessionId || this.botsHostId !== this.hostId) {
      return false;
    }
    if (this.confirmedHomeBot(sessionId)) {
      return true;
    }
    return !this.botsCatalog?.enabled &&
      this.botHomeRoute?.hostId === this.hostId && this.botHomeRoute?.sessionId === sessionId;
  }

  private isCurrentBotHome(): boolean {
    return !this.isDraftSession && this.sessionKind === 'agent-chat' && this.isBotHomeSession(this.sessionId);
  }

  private reviewHomeScope(): NativeChatRouteParams[] {
    if (!this.isCurrentBotHome()) {
      return [];
    }
    const bot = this.confirmedHomeBot(this.sessionId);
    if (bot) {
      return [OrcaBotsService.homeChatRoute(this.hostId, bot)];
    }
    const saved = this.botHomeRoute;
    return saved?.botId && saved.hostId === this.hostId && saved.sessionId === this.sessionId ? [saved] : [];
  }

  private workspaceBot(): OrcaBot | undefined {
    if (this.isDraftSession || this.sessionKind !== 'agent-chat' || !this.sessionId ||
      this.botsHostId !== this.hostId) {
      return undefined;
    }
    const bots = this.botsCatalog?.bots.filter((bot: OrcaBot) => {
      const key = OrcaBotsService.workspaceKey(bot);
      return key.length > 0 && (key === this.worktreeId || key === this.worktreeSelector);
    });
    return bots?.length === 1 ? bots[0] : undefined;
  }

  private async refreshBotSideTitle(rpc: OrcaRpcClient): Promise<void> {
    const bot = this.workspaceBot();
    if (!bot || this.isCurrentBotHome()) {
      return;
    }
    const sessionId = this.sessionId;
    const hostId = this.hostId;
    const request = ++this.botSideRequest;
    const generation = rpc.getSnapshot().generation;
    try {
      const title = await OrcaBotsService.readChatTitle(rpc, bot.id, sessionId);
      if (request === this.botSideRequest && this.hostId === hostId && this.sessionId === sessionId &&
        this.rpcClient === rpc && rpc.getSnapshot().state === 'connected' &&
        rpc.getSnapshot().generation === generation && this.workspaceBot()?.id === bot.id) {
        this.botSideHostId = title === null ? '' : hostId;
        this.botSideSessionId = title === null ? '' : sessionId;
        this.botSideBotId = title === null ? '' : bot.id;
        this.botSideTitle = title && !this.isWorkspaceKeyLabel(title) ? title : '';
      }
    } catch {
      // A later catalog refresh or reconnection can resolve the side chat title.
    }
  }

  private isWorkspaceKeyLabel(label: string): boolean {
    const key = this.worktreeId.startsWith('folder:') ? this.worktreeId : this.worktreeSelector;
    return key.startsWith('folder:') && label.includes(key);
  }

  private resolveHeaderTitle(): string {
    if (this.isCurrentBotHome()) {
      const saved = this.botHomeRoute;
      const fallback = saved?.hostId === this.hostId && saved?.sessionId === this.sessionId
        ? saved.botName || saved.worktreeName : '';
      return this.confirmedHomeBot(this.sessionId)?.name ||
        (!this.isWorkspaceKeyLabel(fallback) && fallback ? fallback : 'Bot');
    }
    const bot = this.workspaceBot();
    if (this.botSideHostId === this.hostId && this.botSideSessionId === this.sessionId &&
      this.botSideBotId === bot?.id && bot) {
      return bot.name;
    }
    return this.title;
  }

  private resolveHeaderContext(): string {
    if (this.isCurrentBotHome()) {
      return '主聊天';
    }
    if (!this.isDraftSession && this.botSideHostId === this.hostId && this.botSideSessionId === this.sessionId &&
      this.botSideBotId === this.workspaceBot()?.id) {
      return this.botSideTitle;
    }
    const group = this.resolveCurrentHeaderGroupName();
    return this.isWorkspaceKeyLabel(group) ? '' : group;
  }

  private isCurrentBotsRequest(request: number, hostId: string, rpc: OrcaRpcClient, generation: number): boolean {
    const snapshot = rpc.getSnapshot();
    return this.botsRequest === request && this.hostId === hostId && this.botsHostId === hostId &&
      this.rpcClient === rpc && snapshot.state === 'connected' && snapshot.generation === generation;
  }

  private async loadBotsCatalog(rpc: OrcaRpcClient): Promise<void> {
    const hostId = this.hostId;
    const snapshot = rpc.getSnapshot();
    if (!hostId || this.botsHostId !== hostId || this.rpcClient !== rpc || snapshot.state !== 'connected') {
      return;
    }
    const request = ++this.botsRequest;
    this.botsPhase = 'loading';
    try {
      const catalog = await OrcaBotsService.list(rpc);
      if (this.isCurrentBotsRequest(request, hostId, rpc, snapshot.generation)) {
        this.botsCatalog = catalog;
        this.botsPhase = 'ready';
        if (catalog.enabled || this.isCurrentBotHome()) {
          this.rememberCurrentBotHome();
        }
        this.refreshBotSideTitle(rpc);
      }
    } catch {
      if (this.isCurrentBotsRequest(request, hostId, rpc, snapshot.generation)) {
        this.botsPhase = 'error';
      }
    }
  }

  private rememberCurrentBotHome(): void {
    const store = V2DrawerStore.getInstance();
    const remembered = store.getLastOpenedSession(this.hostId);
    if (!remembered || this.isDraftSession || remembered.kind !== 'agent-chat' ||
      remembered.sessionId !== this.sessionId) {
      return;
    }
    const isHome = this.isCurrentBotHome();
    const bot = isHome ? this.confirmedHomeBot(this.sessionId) : undefined;
    if (Boolean(remembered.botHomeSession) !== isHome ||
      (bot && (remembered.botId !== bot.id || remembered.botName !== bot.name))) {
      remembered.botHomeSession = isHome;
      remembered.botId = bot?.id;
      remembered.botName = bot?.name;
      store.setLastOpenedSession(remembered);
    }
    this.botHomeRoute = isHome ? remembered : null;
  }

  private toggleBotsTree(): void {
    this.botsExpanded = !this.botsExpanded;
    if (this.botsExpanded && this.connectionState === 'connected' && this.rpcClient && this.botsPhase !== 'loading') {
      this.loadBotsCatalog(this.rpcClient);
    }
  }

  private retryBotsCatalog(): void {
    if (this.rpcClient && this.connectionState === 'connected') {
      this.loadBotsCatalog(this.rpcClient);
    } else if (!this.v2HostConnectionInFlight) {
      if (this.v2HomeState === 'chat') {
        this.initSession(true);
      } else {
        this.selectAndConnectHost(this.hostId, false);
      }
    }
  }

  private openBotHome(hostId: string, botId: string): void {
    if (!this.showDrawer || !this.botsExpanded || this.botsPhase !== 'ready' ||
      hostId !== this.hostId || hostId !== this.botsHostId ||
      this.rpcClient?.getSnapshot().state !== 'connected' || !this.botsCatalog?.enabled) {
      return;
    }
    const bot = this.botsCatalog.bots.find((entry: OrcaBot) => entry.id === botId);
    if (bot?.homeSessionId) {
      this.closeDrawerAnimated(true);
      this.openFromExplicitRouteParams(OrcaBotsService.homeChatRoute(hostId, bot), false);
    }
  }

  @Builder
  private buildAddProjectSheetContent() {
    V2AddProjectSheet({
      colorScheme: this.colorScheme,
      navBarHeightVp: this.navBarHeightVp,
      rpcClient: this.rpcClient,
      onClose: () => {
        this.showAddProjectSheet = false;
      },
      onProjectAdded: (_addedName: string) => {
        this.showAddProjectSheet = false;
        this.refreshV2Workspaces(false);
      }
    })
  }

  @Builder
  private buildChatJumpToBottom() {
    Button({ type: ButtonType.Circle }) {
      Row() {
        SymbolGlyph($r('sys.symbol.arrow_down'))
          .fontSize(18)
          .fontColor([this.theme().textPrimary])
      }
      .width(34)
      .height(34)
      .justifyContent(FlexAlign.Center)
      .borderRadius(17)
      .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
      .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
      .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
    }
    .width(44)
    .height(44)
    .margin({ bottom: this.bottomDockHeightVp + 10 })
    .padding(0)
    .backgroundColor(Color.Transparent)
    .id('chat-jump-to-bottom')
    .accessibilityText('滑到最底部')
    .onClick(() => {
      this.autoFollowBottom = true;
      this.chatListAtEnd = true;
      this.listScroller.scrollEdge(Edge.Bottom, { velocity: 4500 });
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Serene HarmonyOS Immersive Light seamless atmospheric backdrop
      CalmLightBackdrop({
        colorScheme: this.colorScheme,
        quiet: this.v2HomeState === 'chat' && (this.messages.length > 0 || this.sessionKind === 'terminal')
      })

      // Continue the drawer surface behind the curved edge of the moving chat.
      if (this.drawerMounted) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundEffect(ImmersiveMaterialHelper.drawerGlassEffect(this.theme().isDark))
          .opacity(this.drawerProgress)
          .hitTestBehavior(HitTestMode.None)
      }

      // Official HarmonyOS 7.0 Navigation with BarStyle.STACK + frosted glass header & floating glass composer
      // Messages scroll smoothly behind both the top glass title bar and the bottom glass composer/model bar.
      Navigation(this.v2NavStack) {
        Stack({ alignContent: Alignment.Bottom }) {
        // Body: Home States OR Conversation View
        if (this.v2HomeState !== 'chat') {
          Column() {
            this.buildV2HomeStateBody()
          }
          .width('100%')
          .height('100%')
          .padding({ top: this.statusBarHeightVp + 66 })
        } else if (this.phase === 'loading') {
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
        .height('100%')
        .padding({ top: this.statusBarHeightVp + 66, bottom: this.bottomDockHeightVp })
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
        .height('100%')
        .padding({ top: this.statusBarHeightVp + 66, bottom: this.bottomDockHeightVp })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.sessionKind === 'terminal' && !this.isDraftSession) {
        // Full-bleed native monospace terminal view with clickable file & URL links
        Scroll(this.rawScroller) {
          if (this.terminalSegments.length > 0) {
            Text() {
              ForEach(this.terminalSegments, (seg: TerminalTextSegment) => {
                if (seg.kind === 'link' && seg.linkUrl.length > 0) {
                  Span(seg.text)
                    .fontColor('#79C0FF')
                    .decoration({ type: TextDecorationType.Underline, color: '#79C0FF' })
                    .onClick(() => {
                      this.openFilePreview(seg.linkUrl, seg.text);
                    })
                } else if (seg.kind === 'rule') {
                  Span(seg.text)
                    .fontColor('#3A4454')
                } else {
                  Span(seg.text)
                    .fontColor(this.theme().consoleText)
                }
              }, (_seg: TerminalTextSegment, idx: number) => `${this.terminalSegmentsVersion}_${idx}`)
            }
            .fontSize(12)
            .fontColor(this.theme().consoleText)
            .fontFamily('monospace')
            .lineHeight(18)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .padding({ left: 12, right: 12, top: 10, bottom: 12 })
          } else {
            Text('等待终端输出...')
              .fontSize(12)
              .fontColor(this.theme().consoleText)
              .fontFamily('monospace')
              .lineHeight(18)
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 12 })
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.statusBarHeightVp + 66, bottom: this.bottomDockHeightVp })
        .align(Alignment.TopStart)
        .backgroundColor(this.theme().consoleBg)
        .onClick(() => {
          if (this.showAttachMenu) {
            this.showAttachMenu = false;
          }
        })
      } else if (this.messages.length === 0 && !this.isWorking && !this.hasOlder && this.reviewHomeScope().length === 0) {
        Scroll() {
          HOrcaHero({ compact: this.keyboardVisible })
            .padding({ left: 12, right: 12, bottom: this.keyboardVisible ? 0 : 32 })
        }
        .align(Alignment.Center)
        .width('100%')
        .height('100%')
        .padding({ top: this.statusBarHeightVp + 66, bottom: this.bottomDockHeightVp })
        .onClick(() => { this.showAttachMenu = false; })
      } else {
        // Native Conversational Message Stream (scrolls smoothly behind frosted top bar & bottom glass composer)
        Stack({ alignContent: Alignment.Bottom }) {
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

            ForEach(this.messages, (item: NativeChatItem) => {
              ListItem() {
                this.buildChatItemRow(item)
              }
              .onSizeChange(() => this.updateChatListEnd())
            }, (item: NativeChatItem) => this.chatItemRenderKey(item))

            ForEach(this.reviewHomeScope(), (route: NativeChatRouteParams) => {
              ListItem() {
                V2BotReviewCards({
                  colorScheme: this.colorScheme,
                  hostId: route.hostId,
                  botId: route.botId || '',
                  sessionId: route.sessionId,
                  worktree: route.worktreeSelector,
                  available: this.connectionState === 'connected',
                  foreground: this.pageIsForeground,
                  onCardsChanged: () => {
                    if (this.autoFollowBottom && !this.isUserDraggingList) {
                      this.scrollToBottom(false);
                    }
                  }
                })
              }
              .onSizeChange(() => this.updateChatListEnd())
            }, (route: NativeChatRouteParams) => JSON.stringify([route.hostId, route.botId, route.sessionId]))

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
                .backgroundEffect(ImmersiveMaterialHelper.cardGlassEffect(this.theme().isDark))
                .borderRadius(16)
                .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
                .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, false))
              }
            }
          }
          .width('100%')
          .height('100%')
          .padding({ left: 12, right: 12 })
          .contentStartOffset(this.statusBarHeightVp + 74)
          .contentEndOffset(this.bottomDockHeightVp + 10)
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down || event.type === TouchType.Move) {
              this.isUserDraggingList = true;
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.isUserDraggingList = false;
            }
          })
          .onWillScroll((scrollOffset: number, scrollState: ScrollState) => {
            if (scrollState === ScrollState.Scroll && scrollOffset < -0.5) {
              this.autoFollowBottom = false;
              this.cancelPendingBottomScroll();
              if (this.chatListAtEnd) {
                this.chatListAtEnd = false;
              }
            }
          })
          .onDidScroll(() => this.updateChatListEnd())
          .onScrollIndex(() => this.updateChatListEnd())
          .onReachEnd(() => {
            if (!this.isUserDraggingList) {
              this.autoFollowBottom = true;
              if (!this.chatListAtEnd) {
                this.chatListAtEnd = true;
              }
            }
          })
          .onSizeChange(() => this.updateChatListEnd())
          .onDisAppear(() => {
            this.chatListAtEnd = true;
            this.isUserDraggingList = false;
          })
          .onClick(() => {
            if (this.showAttachMenu) {
              this.showAttachMenu = false;
            }
          })

          if (!this.chatListAtEnd) {
            this.buildChatJumpToBottom()
          }
        }
        .width('100%')
        .height('100%')
      }

      // Floating Bottom Dock (frosted glass overlay above message stream)
      Column() {
      // Terminal quick-action pills
      if (this.v2HomeState === 'chat' && this.phase === 'ready' && this.sessionKind === 'terminal') {
        Scroll() {
          Row({ space: 8 }) {
            this.buildQuickChip('中止 Ctrl+C', 'ctrl-c')
            this.buildQuickChip('Esc', 'esc')
            this.buildQuickChip('Tab', 'tab')
            this.buildQuickChip('切模式 Shift+Tab', 'shift-tab')
            this.buildQuickChip('回车', 'enter')
            this.buildQuickChip('清屏', 'ctrl-l')
            this.buildQuickChip('刷新屏幕', 'refresh')
          }
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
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
        .padding({ left: 16, right: 16, top: 4, bottom: 2 })
      }

      // Floating Huawei System Voice Recognition HUD (shown above pill while holding)
      if (this.voiceRecording) {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Circle({ width: 8, height: 8 })
              .fill(this.voiceCancelling ? this.theme().dangerSoftText : this.theme().accent)
            Text(this.voiceCancelling ? '松开手指，取消发送' : '华为系统语音识别 · 正在聆听')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.voiceCancelling ? this.theme().dangerSoftText : this.theme().textMuted)
              .layoutWeight(1)
          }
          .width('100%')

          Text(this.voiceTranscript.length > 0 ? this.voiceTranscript : '请开始说话...')
            .fontSize(15)
            .lineHeight(22)
            .fontColor(this.voiceTranscript.length > 0 ? this.theme().textPrimary : this.theme().textMuted)
            .width('100%')

          Text(this.voiceCancelling ? '已上滑至取消区域' : '松开发送 · 上滑取消')
            .fontSize(11)
            .fontWeight(this.voiceCancelling ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.voiceCancelling ? this.theme().dangerSoftText : this.theme().textMuted)
            .width('100%')
        }
        .width('94%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .margin({ bottom: 8 })
        .borderRadius(20)
        .backgroundEffect({
          radius: 40,
          saturation: 1.45,
          brightness: this.theme().isDark ? 1.10 : 1.05,
          color: this.voiceCancelling
            ? (this.theme().isDark ? '#CC3A181C' : '#E6FDECEC')
            : (this.theme().isDark ? '#CC161E2B' : '#E0F8FAFF')
        })
        .border({
          width: 1,
          color: this.voiceCancelling
            ? this.theme().dangerSoftText
            : (this.theme().isDark ? '#3DFFFFFF' : '#EBFFFFFF')
        })
        .shadow({
          radius: 22,
          color: this.theme().isDark ? '#55000000' : '#1E0F172A',
          offsetX: 0,
          offsetY: 6
        })
      }

      if (this.v2HomeState === 'chat' && this.phase === 'ready' && this.sessionKind === 'agent-chat' &&
        this.asyncQuestions.length > 0 && !this.messages.some((item: NativeChatItem) =>
          item.question?.resolutionState === 'pending' || item.approval?.resolutionState === 'pending')) {
        this.buildAsyncQuestionDock()
      }

      // WorkBuddy-style Floating Bottom Composer (Text Card / Voice Hold Pill)
      if (this.v2HomeState === 'chat') {
      Column() {
        if (this.voiceMode) {
          // Pending Attachments Tray above Voice Pill when present
          if (this.pendingAttachments.length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.pendingAttachments, (att: PendingLocalAttachment) => {
                  Row({ space: 8 }) {
                    if (att.isImage) {
                      Image(att.uri.startsWith('/') ? `file://${att.uri}` : att.uri)
                        .width(34)
                        .height(34)
                        .borderRadius(6)
                        .objectFit(ImageFit.Cover)
                    } else {
                      SymbolGlyph($r('sys.symbol.paperclip'))
                        .fontSize(16)
                        .fontColor([this.theme().textSecondary])
                    }
                    Column({ space: 2 }) {
                      Text(att.name)
                        .fontSize(12)
                        .fontColor(this.theme().textPrimary)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .constraintSize({ maxWidth: 130 })
                      Text(att.uploading ? `上传中 ${att.progress}%` : formatFileSize(att.byteLength))
                        .fontSize(10)
                        .fontColor(att.uploading ? this.theme().accentSoftText : this.theme().textMuted)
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
                }, (att: PendingLocalAttachment) => `v_${att.id}_${att.progress}_${att.uploading}_${this.colorScheme}`)
              }
              .padding({ bottom: 8 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          // Voice Hold Pill (Keyboard | 按住说话 | +)
          Row({ space: 6 }) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.keyboard'))
                .fontSize(21)
                .fontColor([this.theme().textPrimary])
            }
            .width(38)
            .height(38)
            .backgroundColor(Color.Transparent)
            .enabled(!this.voiceRecording)
            .onClick(() => {
              this.voiceMode = false;
            })

            Row() {
              Text(this.voiceCancelling ? '松开取消' : (this.voiceRecording ? '松开发送' : '按住说话'))
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(
                  this.voiceCancelling
                    ? this.theme().dangerSoftText
                    : (this.voiceRecording ? this.theme().accentSoftText : this.theme().textPrimary)
                )
            }
            .layoutWeight(1)
            .height(44)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .borderRadius(22)
            .onTouch((event: TouchEvent) => {
              this.handleVoiceButtonTouch(event);
            })

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.plus'))
                .fontSize(21)
                .fontColor([this.theme().textPrimary])
            }
            .width(38)
            .height(38)
            .backgroundColor(Color.Transparent)
            .enabled(!this.isSending && this.phase === 'ready' && !this.voiceRecording)
            .onClick(() => {
              this.showAttachMenu = true;
            })
          }
          .width('100%')
          .height(54)
          .padding({ left: 10, right: 10 })
          .borderRadius(20)
          .backgroundEffect(
            this.voiceCancelling
              ? {
                radius: 42,
                saturation: 1.65,
                brightness: this.theme().isDark ? 1.12 : 1.05,
                color: this.theme().isDark ? '#B83A181C' : '#CCFDECEC'
              }
              : (this.voiceRecording
                ? {
                  radius: 42,
                  saturation: 1.75,
                  brightness: this.theme().isDark ? 1.14 : 1.06,
                  color: this.theme().isDark ? '#B8152B4A' : '#CCE6F0FF'
                }
                : ImmersiveMaterialHelper.composerGlassEffect(this.theme().isDark))
          )
          .border({
            width: 1,
            color: this.voiceCancelling
              ? this.theme().dangerSoftText
              : (this.voiceRecording ? this.theme().accent : ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark))
          })
          .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
          .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, true))
          .alignItems(VerticalAlign.Center)
        } else {
          // WorkBuddy Text Input Floating Card
          Column({ space: 2 }) {
            // Pending Attachments Tray embedded inside card
            if (this.pendingAttachments.length > 0) {
              Scroll() {
                Row({ space: 8 }) {
                  ForEach(this.pendingAttachments, (att: PendingLocalAttachment) => {
                    Row({ space: 8 }) {
                      if (att.isImage) {
                        Image(att.uri.startsWith('/') ? `file://${att.uri}` : att.uri)
                          .width(34)
                          .height(34)
                          .borderRadius(6)
                          .objectFit(ImageFit.Cover)
                      } else {
                        SymbolGlyph($r('sys.symbol.paperclip'))
                          .fontSize(16)
                          .fontColor([this.theme().textSecondary])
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
                .padding({ bottom: 4 })
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }

            // Borderless multi-line text input
            TextArea({
              placeholder: this.sessionKind === 'terminal' ? '输入终端指令...' : '发消息...',
              text: this.inputText
            })
              .placeholderColor(this.theme().textMuted)
              .fontColor(this.theme().textPrimary)
              .fontSize(16)
              .lineHeight(22)
              .backgroundColor(Color.Transparent)
              .padding({ left: 2, right: 2, top: 2, bottom: 0 })
              .constraintSize({ minHeight: 28, maxHeight: 108 })
              .width('100%')
              .onChange((val: string) => {
                this.inputText = val;
              })

            // Bottom Toolbar: [Voice] [⚡ Model ⌄]   [+] [Send/Stop Circle]
            Row({ space: 6 }) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.wave_3_left'))
                  .fontSize(20)
                  .fontColor([this.theme().textPrimary])
                  .rotate({ angle: 180 })
              }
              .width(34)
              .height(34)
              .backgroundColor(Color.Transparent)
              .enabled(this.phase === 'ready')
              .onClick(() => {
                this.showAttachMenu = false;
                this.voiceMode = true;
              })

              if (this.sessionKind === 'agent-chat') {
                Row({ space: 5 }) {
                  SymbolGlyph($r('sys.symbol.bolt'))
                    .fontSize(15)
                    .fontColor([this.theme().textPrimary])
                  Text(this.switchingModel ? '切换中...' : this.currentModelLabel)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.theme().textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: this.activeEffortShortLabel().length > 0 ? 118 : 168 })
                  if (!this.switchingModel && this.activeEffortShortLabel().length > 0) {
                    Text(`· ${this.activeEffortShortLabel()}`)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().textMuted)
                      .maxLines(1)
                  }
                  SymbolGlyph($r('sys.symbol.chevron_down'))
                    .fontSize(13)
                    .fontColor([this.theme().textMuted])
                }
                .height(32)
                .padding({ left: 9, right: 10 })
                .borderRadius(16)
                .backgroundEffect(ImmersiveMaterialHelper.modelPillGlassEffect(this.theme().isDark))
                .border({ width: 0.8, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
                .alignItems(VerticalAlign.Center)
                .onClick(() => {
                  this.openModelPicker();
                })
              }

              Blank()

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.plus'))
                  .fontSize(21)
                  .fontColor([this.theme().textPrimary])
              }
              .width(34)
              .height(34)
              .backgroundColor(Color.Transparent)
              .enabled(this.phase === 'ready')
              .onClick(() => {
                this.showAttachMenu = true;
              })

              if (
                this.sessionKind === 'agent-chat' &&
                this.isWorking &&
                this.inputText.trim().length === 0 &&
                this.pendingAttachments.length === 0
              ) {
                Button({ type: ButtonType.Circle }) {
                  Row()
                    .width(10)
                    .height(10)
                    .borderRadius(2.5)
                    .backgroundColor('#FFFFFF')
                }
                .width(40)
                .height(40)
                .backgroundColor('#DA3633')
                .onClick(() => {
                  this.handleCancelTurn();
                })
              } else {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.paperplane_fill'))
                    .fontSize(17)
                    .fontColor([
                      (this.inputText.trim().length > 0 || this.pendingAttachments.length > 0)
                        ? this.theme().buttonPrimaryText
                        : '#FFFFFF'
                    ])
                }
                .width(40)
                .height(40)
                .backgroundColor(
                  (this.inputText.trim().length > 0 || this.pendingAttachments.length > 0)
                    ? this.theme().buttonPrimaryBg
                    : (this.theme().isDark ? '#525967' : '#A6AAB2')
                )
                .enabled(
                  this.phase === 'ready' &&
                  (this.inputText.trim().length > 0 || this.pendingAttachments.length > 0)
                )
                .onClick(() => {
                  this.handleSend();
                })
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 10, bottom: 12 })
          .borderRadius(20)
          .backgroundEffect(ImmersiveMaterialHelper.composerGlassEffect(this.theme().isDark))
          .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
          .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
          .shadow(ImmersiveMaterialHelper.glassShadow(this.theme().isDark, true))
        }
      }
      .width('100%')
      .padding({
        left: 12,
        right: 12,
        top: 6,
        bottom: this.keyboardVisible ? 8 : Math.max(16, this.navBarHeightVp + 4)
      })
      }
      }
      .width('100%')
      .linearGradient(
        this.isChatListActive()
          ? {
              angle: 180,
              colors: this.theme().isDark
                ? [['#000C1526', 0.0], ['#000C1526', 0.68], ['#EB0C1526', 0.88], ['#FF0C1526', 1.0]]
                : [['#00F6F9FF', 0.0], ['#00F6F9FF', 0.68], ['#EBF6F9FF', 0.88], ['#FFF6F9FF', 1.0]]
            }
          : { angle: 180, colors: [['#00000000', 0.0], ['#00000000', 1.0]] }
      )
      .onAreaChange((_oldArea: Area, newArea: Area) => {
        const h = Math.ceil(Number(newArea.height));
        if (Number.isFinite(h) && h > 0 && Math.abs(h - this.bottomDockHeightVp) >= 1) {
          this.bottomDockHeightVp = h;
        }
      })
        }
        .width('100%')
        .height('100%')
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title(
        { builder: this.buildV2Header(), height: this.statusBarHeightVp + 66 },
        {
          barStyle: BarStyle.STACK,
          backgroundColor: Color.Transparent,
          paddingStart: LengthMetrics.vp(0),
          paddingEnd: LengthMetrics.vp(0),
          systemMaterial: ImmersiveMaterialHelper.floatingButton(this.theme().isDark)
        }
      )
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
      .borderRadius(this.drawerChatCorners())
      .clip(this.drawerMounted)
      .translate({ x: this.drawerInwardDirection() * this.getDrawerWidthVp() * this.drawerProgress })

      // Pull the drawer inward from the edge that holds the drawer button.
      if (!this.showDrawer) {
        Column()
          .width(20)
          .height('78%')
          .position(this.drawerOnRight
            ? { right: 0, top: this.statusBarHeightVp + 74 }
            : { left: 0, top: this.statusBarHeightVp + 74 })
          .backgroundColor(Color.Transparent)
          .gesture(
            PanGesture({ direction: this.drawerOnRight ? PanDirection.Left : PanDirection.Right, distance: 8 })
              .onActionStart(() => this.beginDrawerDrag())
              .onActionUpdate((event: GestureEvent) => this.updateDrawerDrag(event.offsetX))
              .onActionEnd((event: GestureEvent) => this.endDrawerDrag(event.velocityX, true))
              .onActionCancel(() => this.cancelDrawerDrag())
          )
      }

      // Native HarmonyOS 7.0 ImmersiveMaterial bindSheet anchors (Real native 沉浸光感 semi-modals!)
      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showNewSessionSheet, this.buildNewSessionSheet(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showTaskSettingsSheet, this.buildV2TaskSettingsSheet(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark),
          onDisappear: () => {
            this.taskSheetView = 'main';
            this.newGroupError = '';
          }
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showHostPickerSheet, this.buildV2HostPickerSheet(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark),
          onDisappear: () => {
            this.hostManageMode = false;
          }
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showContextMenu, this.buildV2ContextMenuSheet(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showDocumentActions, this.buildChatDocumentActions(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showModelSheet, this.buildModelSheetContent(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showAttachMenu, this.buildAttachSheetContent(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showHiddenItemsSheet, this.buildHiddenItemsSheet(), {
          height: 382,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.showAddProjectSheet, this.buildAddProjectSheetContent(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          preferType: SheetType.BOTTOM,
          systemMaterial: ImmersiveMaterialHelper.floatingSheet(this.theme().isDark)
        })

      // V2 Push-Drawer Overlay (mounted during open, drag, and close animation)
      if (this.drawerMounted) {
        this.buildV2DrawerOverlay()
      }

      // V2 Dialogs (Create Group, Rename, Confirmations)
      this.buildV2Dialogs()

      // Full-screen Interactive Image Viewer Lightbox (Pinch zoom, double-tap zoom, pan, tap to close)
      if (this.isImageLightboxOpen()) {
        Stack({ alignContent: Alignment.Top }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#F2060A12')
            .onClick(() => {
              if (this.showLightboxActionSheet) {
                if (!this.savingLightboxImage) {
                  this.showLightboxActionSheet = false;
                }
              } else {
                this.closeImageViewer();
              }
            })

          if (this.fullScreenImageLoading) {
            Column({ space: 12 }) {
              LoadingProgress()
                .width(36)
                .height(36)
                .color('#FFFFFF')
              Text('正在加载原图...')
                .fontSize(14)
                .fontColor('#D0D8E8')
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else if (this.fullScreenImageError.length > 0) {
            Column({ space: 14 }) {
              SymbolGlyph($r('sys.symbol.picture'))
                .fontSize(38)
                .fontColor(['#8B98B0'])
              Text(this.fullScreenImageError)
                .fontSize(13.5)
                .fontColor('#E2E8F0')
                .textAlign(TextAlign.Center)
                .padding({ left: 28, right: 28 })
              Row({ space: 12 }) {
                Button('重试')
                  .height(38)
                  .fontSize(13.5)
                  .fontColor(this.theme().buttonPrimaryText)
                  .backgroundColor(this.theme().buttonPrimaryBg)
                  .borderRadius(19)
                  .padding({ left: 22, right: 22 })
                  .onClick(() => {
                    this.openImageViewer(this.fullScreenImageRawUrl, '', this.fullScreenImageTitle);
                  })
                Button('关闭')
                  .height(38)
                  .fontSize(13.5)
                  .fontColor('#E2E8F0')
                  .backgroundColor('#33FFFFFF')
                  .borderRadius(19)
                  .padding({ left: 22, right: 22 })
                  .onClick(() => {
                    this.closeImageViewer();
                  })
              }
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else {
            Stack({ alignContent: Alignment.Center }) {
              Image(this.fullScreenImageUri)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Contain)
                .scale({ x: this.lightboxScale, y: this.lightboxScale })
                .translate({ x: this.lightboxOffsetX, y: this.lightboxOffsetY })
            }
            .width('100%')
            .height('100%')
            .clip(true)
            .gesture(
              GestureGroup(GestureMode.Parallel,
                GestureGroup(GestureMode.Exclusive,
                  LongPressGesture({ repeat: false, duration: 450 })
                    .onAction(() => {
                      if (
                        this.fullScreenImageUri.length > 0 &&
                        !this.fullScreenImageLoading &&
                        this.fullScreenImageError.length === 0
                      ) {
                        this.lightboxLongPressOpenedAt = Date.now();
                        this.showLightboxActionSheet = true;
                      }
                    }),
                  TapGesture({ count: 2 })
                    .onAction(() => {
                      if (this.showLightboxActionSheet) {
                        return;
                      }
                      if (this.lightboxScale > 1.15) {
                        this.lightboxScale = 1;
                        this.lightboxOffsetX = 0;
                        this.lightboxOffsetY = 0;
                      } else {
                        this.lightboxScale = 2.2;
                      }
                    }),
                  TapGesture({ count: 1 })
                    .onAction(() => {
                      if (Date.now() - this.lightboxLongPressOpenedAt < 450) {
                        return;
                      }
                      if (this.showLightboxActionSheet) {
                        if (!this.savingLightboxImage) {
                          this.showLightboxActionSheet = false;
                        }
                      } else if (this.lightboxScale <= 1.05) {
                        this.closeImageViewer();
                      }
                    })
                ),
                PinchGesture({ fingers: 2 })
                  .onActionStart(() => {
                    this.lightboxPinchStartScale = this.lightboxScale;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    const nextScale = Math.max(1, Math.min(4, this.lightboxPinchStartScale * event.scale));
                    this.lightboxScale = nextScale;
                    if (nextScale <= 1.02) {
                      this.lightboxOffsetX = 0;
                      this.lightboxOffsetY = 0;
                    }
                  }),
                PanGesture({ fingers: 1, distance: 6 })
                  .onActionStart(() => {
                    this.lightboxPanStartX = this.lightboxOffsetX;
                    this.lightboxPanStartY = this.lightboxOffsetY;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    if (this.lightboxScale > 1.05) {
                      const limit = (this.lightboxScale - 1) * 180;
                      this.lightboxOffsetX = Math.max(-limit, Math.min(limit, this.lightboxPanStartX + event.offsetX));
                      this.lightboxOffsetY = Math.max(-limit, Math.min(limit, this.lightboxPanStartY + event.offsetY));
                    }
                  })
              )
            )
          }

          // Top Frosted Glass Viewer Bar (Title + Scale indicator + Circular Close)
          Row({ space: 10 }) {
            Text(this.fullScreenImageTitle.length > 0 ? this.fullScreenImageTitle : '图片查看')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (this.lightboxScale > 1.05) {
              Text(`${this.lightboxScale.toFixed(1)}x`)
                .fontSize(12)
                .fontColor('#D0E2FF')
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor('#33FFFFFF')
                .borderRadius(10)
                .onClick(() => {
                  this.lightboxScale = 1;
                  this.lightboxOffsetX = 0;
                  this.lightboxOffsetY = 0;
                })
            }

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(16)
                .fontColor(['#FFFFFF'])
            }
            .width(36)
            .height(36)
            .backgroundColor(Color.Transparent)
            .backgroundEffect({
              radius: 26,
              saturation: 1.5,
              brightness: 1.1,
              color: '#4D1A2233'
            })
            .border({ width: 1, color: '#40FFFFFF' })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
            .onClick(() => {
              this.closeImageViewer();
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: this.statusBarHeightVp + 10, bottom: 10 })
          .linearGradient({
            angle: 180,
            colors: [['#99000000', 0.0], ['#00000000', 1.0]]
          })
          .alignItems(VerticalAlign.Center)

          // Long-Press Bottom Action Sheet (WorkBuddy-style adaptive light/dark sheet + HarmonyOS SaveButton)
          if (this.showLightboxActionSheet) {
            Stack({ alignContent: Alignment.Bottom }) {
              Column()
                .width('100%')
                .height('100%')
                .backgroundColor('#6B000000')
                .onClick(() => {
                  if (Date.now() - this.lightboxLongPressOpenedAt < 450) {
                    return;
                  }
                  if (!this.savingLightboxImage) {
                    this.showLightboxActionSheet = false;
                  }
                })

              Column({ space: 18 }) {
                // Header: "更多操作" + top-right X close icon
                Row({ space: 10 }) {
                  Text('更多操作')
                    .fontSize(17)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.theme().isDark ? '#FFF2F6FC' : '#FF181C24')
                    .layoutWeight(1)

                  Button({ type: ButtonType.Circle }) {
                    SymbolGlyph($r('sys.symbol.xmark'))
                      .fontSize(16)
                      .fontColor([this.theme().isDark ? '#FFB2BDD0' : '#FF5A6475'])
                  }
                  .width(34)
                  .height(34)
                  .backgroundColor(Color.Transparent)
                  .enabled(!this.savingLightboxImage)
                  .onClick(() => {
                    this.showLightboxActionSheet = false;
                  })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                // File info row: blue image icon + filename + file size
                Row({ space: 13 }) {
                  Stack({ alignContent: Alignment.Center }) {
                    SymbolGlyph($r('sys.symbol.picture'))
                      .fontSize(21)
                      .fontColor([this.theme().buttonPrimaryText])
                  }
                  .width(40)
                  .height(40)
                  .borderRadius(10)
                  .backgroundColor(this.theme().buttonPrimaryBg)

                  Column({ space: 3 }) {
                    Text(this.fullScreenImageTitle.length > 0 ? this.fullScreenImageTitle : '图片')
                      .fontSize(16)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().isDark ? '#FFF2F6FC' : '#FF181C24')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')

                    Text(this.fullScreenImageSizeText.length > 0 ? this.fullScreenImageSizeText : '图片文件')
                      .fontSize(13)
                      .fontColor(this.theme().isDark ? '#FF909BB0' : '#FF8A94A6')
                      .maxLines(1)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                // Elevated action card: Save to Gallery via HarmonyOS system SaveButton
                Column() {
                  if (this.savingLightboxImage) {
                    Row({ space: 10 }) {
                      LoadingProgress()
                        .width(18)
                        .height(18)
                        .color(this.theme().isDark ? '#FFFFFFFF' : '#FF181C24')
                      Text('正在保存到相册...')
                        .fontSize(16)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(this.theme().isDark ? '#FFD0D8E8' : '#FF5A6475')
                    }
                    .width('100%')
                    .height(56)
                    .padding({ left: 18, right: 18 })
                    .justifyContent(FlexAlign.Start)
                    .alignItems(VerticalAlign.Center)
                  } else {
                    SaveButton({
                      icon: SaveIconStyle.LINES,
                      text: SaveDescription.SAVE_TO_GALLERY,
                      buttonType: ButtonType.Normal
                    })
                      .width('100%')
                      .height(56)
                      .fontSize(16)
                      .iconSize(19)
                      .fontColor(this.theme().isDark ? '#FFFFFFFF' : '#FF181C24')
                      .iconColor(this.theme().isDark ? '#FFFFFFFF' : '#FF181C24')
                      .backgroundColor(this.theme().isDark ? '#FF262D3D' : '#FFFFFFFF')
                      .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
                        if (result === SaveButtonOnClickResult.SUCCESS) {
                          this.saveCurrentLightboxImage();
                        } else if (result === SaveButtonOnClickResult.TEMPORARY_AUTHORIZATION_FAILED) {
                          this.showToast('保存失败：未获得相册临时授权，请重试');
                        }
                      })
                  }
                }
                .width('100%')
                .backgroundColor(this.theme().isDark ? '#FF262D3D' : '#FFFFFFFF')
                .borderRadius(16)
                .clip(true)
              }
              .width('100%')
              .constraintSize({ minHeight: 288 })
              .padding({
                left: 18,
                right: 18,
                top: 18,
                bottom: Math.max(48, this.navBarHeightVp + 36)
              })
              .backgroundColor(this.theme().isDark ? '#FF1B202C' : '#FFF5F6F8')
              .borderRadius({ topLeft: 24, topRight: 24 })
              .shadow({
                radius: 28,
                color: '#38000000',
                offsetX: 0,
                offsetY: -8
              })
            }
            .width('100%')
            .height('100%')
          }
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
    .clip(true)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w = Number(newArea.width);
      if (Number.isFinite(w) && w > 100 && Math.abs(w - this.rootWidthVp) > 1) {
        this.rootWidthVp = w;
      }
    })
  }
}
