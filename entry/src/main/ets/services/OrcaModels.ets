export type NativeSessionKind = 'agent-chat' | 'terminal';

export type NativeSessionStatus = 'working' | 'attention' | 'idle' | 'sleeping' | 'error';

export interface NativeRepoInfo {
  id: string;
  name: string;
  path: string;
  kind: string;
}

export interface NativeWorktreeInfo {
  id: string;
  selector: string;
  name: string;
  branch: string;
  path: string;
  repoId: string;
  repoName: string;
  lastActivityAt: number;
  isArchived: boolean;
}

export interface NativeSessionSummary {
  key: string;
  kind: NativeSessionKind;
  title: string;
  subtitle: string;
  worktreeId: string;
  worktreeSelector: string;
  worktreeName: string;
  worktreePath: string;
  repoName: string;
  sessionId: string;
  terminalHandle: string;
  tabId: string;
  paneKey: string;
  agent: string;
  status: NativeSessionStatus;
  preview: string;
  updatedAt: number;
  unread: boolean;
}

export interface NativeWorkspaceGroup {
  worktreeId: string;
  worktreeSelector: string;
  repoName: string;
  worktreeName: string;
  branch: string;
  worktreePath: string;
  sessions: NativeSessionSummary[];
  expanded: boolean;
}

export interface ChatToolCallBlock {
  name: string;
  inputSummary: string;
  outputSummary: string;
  state: 'running' | 'completed' | 'failed';
  callId?: string;
  isResultOnly?: boolean;
}

export interface ChatAttachmentChip {
  name: string;
  path: string;
  isImage: boolean;
  localUri: string;
  byteLength: number;
}

export interface ChatPromptOption {
  id: string;
  label: string;
  description: string;
  intent: string;
}

export interface ChatApprovalPayload {
  itemId: string;
  revision: number;
  title: string;
  detail: string;
  options: ChatPromptOption[];
  resolutionState: 'pending' | 'resolved' | 'cancelled';
  selectedOptionId: string;
}

export interface ChatQuestionItem {
  id: string;
  question: string;
  options: ChatPromptOption[];
  multiSelect: boolean;
  skippable: boolean;
  freeTextQuestionId: string;
  allowEmptyFreeText: boolean;
}

export interface ChatQuestionAnswerInput {
  questionId: string;
  optionIds: string[];
  other?: string;
}

export interface ChatQuestionPayload {
  itemId: string;
  revision: number;
  question: string;
  questionId: string;
  options: ChatPromptOption[];
  questions: ChatQuestionItem[];
  hasQuestionsGroup: boolean;
  resolutionState: 'pending' | 'resolved' | 'cancelled';
  selectedOptionId: string;
  allowFreeText: boolean;
}

export interface AsyncAgentQuestion {
  id: string;
  title: string;
  options: string[];
}

export interface AsyncAgentQuestionCall {
  callId: string;
  questions: AsyncAgentQuestion[];
}

export interface ChatDiffPayload {
  path: string;
  patchHead: string;
}

export type ChatActivityStepCategory = 'read' | 'edit' | 'execute' | 'search' | 'think' | 'other';

export interface ChatActivityStep {
  id: string;
  kind: 'tool' | 'reasoning' | 'diff';
  state: 'running' | 'completed' | 'failed';
  category: ChatActivityStepCategory;
  actionLabel: string;
  targetPreview: string;
  fullInput: string;
  fullOutput: string;
  reasoningText: string;
  timestamp: number;
}

export interface ChatActivityGroupPayload {
  steps: ChatActivityStep[];
  toolCount: number;
  reasoningCount: number;
  diffCount: number;
  runningCount: number;
  failedCount: number;
  readCount: number;
  editCount: number;
  executeCount: number;
  searchCount: number;
  otherToolCount: number;
  collapsedTitle: string;
  runningTitle: string;
  startedAt: number;
  endedAt: number;
  revisionSum: number;
  contentFootprint: number;
}

export type ChatMessageKind =
  'user' | 'assistant' | 'reasoning' | 'tool' | 'diff' | 'approval' | 'question' | 'system' | 'activity-group';

export interface NativeChatItem {
  id: string;
  revision?: number;
  kind: ChatMessageKind;
  text: string;
  timestamp: number;
  sequence: number;
  sequenceIndex: number;
  deliveryState: 'sent' | 'pending' | 'queued' | 'failed';
  attachments: ChatAttachmentChip[];
  toolCall?: ChatToolCallBlock;
  diff?: ChatDiffPayload;
  approval?: ChatApprovalPayload;
  question?: ChatQuestionPayload;
  activityGroup?: ChatActivityGroupPayload;
  rawText?: string;
  asyncQuestionCalls?: AsyncAgentQuestionCall[];
  closesAsyncQuestions?: boolean;
  asyncQuestionInterruptedAt?: number;
  hideFromTranscript?: boolean;
}

export interface PendingLocalAttachment {
  id: string;
  uri: string;
  name: string;
  byteLength: number;
  isImage: boolean;
  uploading: boolean;
  progress: number;
  uploadedHostPath: string;
  error: string;
}

export interface NativeChatRouteParams {
  hostId: string;
  kind: NativeSessionKind;
  title: string;
  worktreeId: string;
  worktreeSelector: string;
  worktreeName: string;
  worktreePath: string;
  repoName: string;
  sessionId: string;
  terminalHandle: string;
  tabId: string;
  agent: string;
  botHomeSession?: boolean;
  botId?: string;
  botName?: string;
}

export interface FilePreviewRouteParams {
  hostId: string;
  worktreeSelector: string;
  worktreePath: string;
  sessionId: string;
  url: string;
  label: string;
  tableMarkdown?: string;
  isolatedReview?: boolean;
}

export interface PairedHostChatRoute {
  hostId: string;
  startDraft: boolean;
}

export interface BotItemRouteParams {
  hostId: string;
  sessionId: string;
  worktreeId: string;
  worktreeSelector: string;
  itemNumber: string;
}

export interface AgentSessionCursor {
  epoch: string;
  sequence: number;
}

export interface AgentSessionSnapshotResult {
  fence: number;
  epoch: string;
  cursor: AgentSessionCursor | null;
  oldestCursor: AgentSessionCursor | null;
  hasOlder: boolean;
  items: NativeChatItem[];
  isWorking: boolean;
}

export interface AgentEffortOption {
  value: string;
  label: string;
  detail: string;
  isDefault: boolean;
}

export interface AgentModelOption {
  id: string;
  label: string;
  detail: string;
  isDefault: boolean;
  hasEffortsMetadata?: boolean;
  efforts?: AgentEffortOption[];
  defaultEffort?: string;
}

export interface AgentSessionOptionsSnapshot {
  currentModelId: string;
  currentModelLabel: string;
  models: AgentModelOption[];
  effortOptionKey: string;
  currentEffort: string;
  efforts: AgentEffortOption[];
}

export interface HostAgentOption {
  id: string;
  displayName: string;
  subtitle: string;
  managedRuntime: boolean;
  isDefault: boolean;
}
