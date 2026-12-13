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

export interface ChatQuestionPayload {
  itemId: string;
  revision: number;
  question: string;
  questionId: string;
  options: ChatPromptOption[];
  resolutionState: 'pending' | 'resolved' | 'cancelled';
  selectedOptionId: string;
  allowFreeText: boolean;
}

export interface ChatDiffPayload {
  path: string;
  patchHead: string;
}

export type ChatMessageKind = 'user' | 'assistant' | 'reasoning' | 'tool' | 'diff' | 'approval' | 'question' | 'system';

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
  rawText?: string;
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
