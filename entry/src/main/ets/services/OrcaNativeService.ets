import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient, RpcErrorPayload, RpcResponse } from '../transport/rpc/OrcaRpcClient';
import { randomBytes, sha256, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';
import {
  AgentEffortOption,
  AgentModelOption,
  AgentSessionCursor,
  AgentSessionOptionsSnapshot,
  AgentSessionSnapshotResult,
  AsyncAgentQuestion,
  AsyncAgentQuestionCall,
  ChatApprovalPayload,
  ChatAttachmentChip,
  ChatMessageKind,
  ChatPromptOption,
  ChatQuestionAnswerInput,
  ChatQuestionItem,
  ChatQuestionPayload,
  HostAgentOption,
  NativeChatItem,
  NativeRepoInfo,
  NativeSessionStatus,
  NativeSessionSummary,
  NativeWorkspaceGroup,
  NativeWorktreeInfo
} from './OrcaModels';
import { TerminalTranscriptParser } from './TerminalTranscriptParser';
import { V2WorkspaceHelper } from './V2WorkspaceHelper';
import { UploadedFileResult, isImageFileName, sanitizeUploadFileName } from './FileTransferService';

export interface HostAgentCatalogResult {
  agents: HostAgentOption[];
  defaultAgentId: string;
}

export interface WorkspaceDiscoveryResult {
  repos: NativeRepoInfo[];
  worktrees: NativeWorktreeInfo[];
  groups: NativeWorkspaceGroup[];
  sessions: NativeSessionSummary[];
  hostAgents: HostAgentOption[];
  defaultAgentId: string;
}

export interface AgentSessionStreamCallbacks {
  onSnapshot: (snapshot: AgentSessionSnapshotResult) => void;
  onBatch: (
    items: NativeChatItem[],
    removedIds: string[],
    fence: number | null,
    cursor: AgentSessionCursor | null,
    isWorking: boolean | null
  ) => void;
  onConversationName?: (name: string) => void;
  onSendReceipts?: (receipts: AgentSendReceipt[]) => void;
  onQueuedAnswers?: (texts: string[]) => void;
  onEnd: (reason: string) => void;
  onError: (message: string) => void;
}

export interface TerminalStreamCallbacks {
  onSnapshot: (text: string) => void;
  onOutput: (chunk: string) => void;
  onEnd: (reason: string) => void;
  onError: (message: string) => void;
}

export interface AgentStatusUpdate {
  sessionId: string;
  workspaceId: string;
  agent: string;
  status: NativeSessionStatus;
  title: string;
  preview: string;
  updatedAt: number;
  attentionReason?: string;
  attentionKey?: string;
  turnOutcome?: string;
}

export interface OrcaRemoteNotificationEvent {
  notificationId: string;
  source: string;
  agentState: string;
  title: string;
  body: string;
  sessionId: string;
  terminalHandle: string;
  tabId: string;
  paneKey: string;
  worktreeId: string;
}

export interface AgentStatusCallbacks {
  onSnapshot: (updates: AgentStatusUpdate[]) => void;
  onStatus: (update: AgentStatusUpdate) => void;
  onRemoved: (sessionIds: string[]) => void;
  onConversationNames?: (namesBySessionId: Map<string, string>) => void;
}

export interface SendAgentResult {
  ok: boolean;
  fence: number | null;
  queued: boolean;
  errorMessage: string;
  receipt?: AgentSendReceipt;
}

export interface AgentSendReceipt {
  operationId: string;
  state: string;
}

export interface AgentTargetSelection {
  agent: string;
  modelId?: string;
  effort?: string;
  effortOptionKey?: string;
  queueIfActive?: boolean;
}

interface ParsedEffortCatalog {
  optionKey: string;
  efforts: AgentEffortOption[];
  currentEffort: string;
  defaultEffort: string;
  byModel: Map<string, AgentEffortOption[]>;
}

export interface PromptResponseResult {
  ok: boolean;
  fence: number | null;
  errorMessage: string;
}

export interface CreatedSessionResult {
  sessionId: string;
  terminalHandle: string;
  tabId: string;
  kind: 'agent-chat' | 'terminal';
}

export interface ServerDirEntry {
  name: string;
  isDirectory: boolean;
  isSymlink: boolean;
  isGitRepo: boolean;
}

export interface ServerDirBrowseResult {
  resolvedPath: string;
  entries: ServerDirEntry[];
  isGitRepo: boolean;
  pathFlavor: string;
}

export interface AddedProjectResult {
  id: string;
  name: string;
  path: string;
  kind: string;
}

function asRecord(val: Object | undefined | null): Record<string, Object> | null {
  if (val !== undefined && val !== null && typeof val === 'object' && !Array.isArray(val)) {
    return val as Record<string, Object>;
  }
  return null;
}

function getStr(rec: Record<string, Object> | null, key: string, fallback: string = ''): string {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'string' ? v : fallback;
}

function getNum(rec: Record<string, Object> | null, key: string, fallback: number = 0): number {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback;
}

function getBool(rec: Record<string, Object> | null, key: string, fallback: boolean = false): boolean {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'boolean' ? v : fallback;
}

function getArr(rec: Record<string, Object> | null, key: string): Object[] {
  if (!rec) {
    return [];
  }
  const v = rec[key];
  return Array.isArray(v) ? (v as Object[]) : [];
}

const ASYNC_QUESTION_TOOL = 'request_user_input_async';

function parseAsyncQuestionCall(
  tool: Record<string, Object>,
  sourceId: string,
  slot: number
): AsyncAgentQuestionCall | null {
  let input = tool['input'];
  if (typeof input === 'string') {
    try {
      input = JSON.parse(input) as Object;
    } catch {
      return null;
    }
  }
  const callId = getStr(tool, 'callId');
  const questions: AsyncAgentQuestion[] = [];
  getArr(asRecord(input), 'questions').forEach((entry: Object, index: number) => {
    const title = getStr(asRecord(entry), 'title').trim();
    if (title.length === 0) {
      return;
    }
    const options: string[] = [];
    getArr(asRecord(entry), 'options').forEach((option: Object) => {
      if (typeof option === 'string' && option.trim().length > 0 && !options.includes(option)) {
        options.push(option);
      }
    });
    questions.push({ id: `${sourceId}:${slot}:${index}`, title, options });
  });
  return questions.length > 0 ? { callId, questions } : null;
}

function parseSendReceipt(rec: Record<string, Object> | null): AgentSendReceipt {
  return {
    operationId: getStr(rec, 'clientMessageId'),
    state: getStr(rec, 'notAnswered').length > 0 ? 'rejected' : getStr(rec, 'dispatchState')
  };
}

function publishSendReceipts(callbacks: AgentSessionStreamCallbacks, frame: Record<string, Object> | null): void {
  if (!callbacks.onSendReceipts) {
    return;
  }
  const receipts = getArr(frame, 'submissions')
    .map((raw: Object) => parseSendReceipt(asRecord(raw)))
    .filter((receipt: AgentSendReceipt) => receipt.operationId.length > 0);
  if (receipts.length > 0) {
    callbacks.onSendReceipts(receipts);
  }
}

function publishQueuedAnswers(callbacks: AgentSessionStreamCallbacks, frame: Record<string, Object>): void {
  if (!callbacks.onQueuedAnswers || frame['queuedMessages'] === undefined) {
    return;
  }
  const texts: string[] = [];
  getArr(frame, 'queuedMessages').forEach((raw: Object) => {
    const queued = asRecord(raw);
    if (getStr(queued, 'state') !== 'waiting') {
      return;
    }
    const body = asRecord(queued ? queued['body'] : undefined);
    const text = getArr(body, 'blocks').map((block: Object) => getStr(asRecord(block), 'text')).join('\n').trim();
    if (text.startsWith('> ')) {
      texts.push(text);
    }
  });
  callbacks.onQueuedAnswers(texts);
}

/**
 * Canonical JSON serialization matching Orca's `structured-agent-session-mutation.ts`
 * (keys sorted lexicographically, `undefined` omitted).
 */
function canonicalizeJson(value: Object | null | undefined): string {
  if (value === null || value === undefined || typeof value !== 'object') {
    return JSON.stringify(value ?? null);
  }
  if (Array.isArray(value)) {
    const arr = value as Array<Object | null | undefined>;
    const parts: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      parts.push(canonicalizeJson(arr[i]));
    }
    return `[${parts.join(',')}]`;
  }
  const rec = value as Record<string, Object | null | undefined>;
  const keys = Object.keys(rec).sort();
  const parts: string[] = [];
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const v = rec[k];
    if (v !== undefined) {
      parts.push(`${JSON.stringify(k)}:${canonicalizeJson(v)}`);
    }
  }
  return `{${parts.join(',')}}`;
}

export function computeAgentSessionFingerprint(
  method: string,
  sessionId: string,
  fields: Record<string, Object>
): string {
  const payload: Record<string, Object> = {
    'method': method,
    'sessionId': sessionId,
    'fields': fields
  };
  const canonical = canonicalizeJson(payload);
  return toHex(sha256(utf8Encode(canonical)));
}

export function createClientOperationId(): string {
  const ts = Math.trunc(Date.now()).toString();
  const entropy = toHex(randomBytes(16));
  return `${ts}-${entropy}`;
}

export function createClientUuid(): string {
  const b = randomBytes(16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = toHex(b);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20, 32)}`;
}

function mapProjectedStatus(rawStatus: string): NativeSessionStatus {
  const s = rawStatus.toLowerCase();
  if (s === 'working' || s === 'running' || s === 'active' || s === 'starting' || s === 'busy') {
    return 'working';
  }
  if (s === 'attention' || s === 'waiting' || s === 'approval' || s === 'question' || s === 'blocked') {
    return 'attention';
  }
  if (s === 'sleeping' || s === 'asleep' || s === 'dormant') {
    return 'sleeping';
  }
  if (s === 'error' || s === 'failed') {
    return 'error';
  }
  return 'idle';
}

function parsePromptOptions(rawOpts: Object[]): ChatPromptOption[] {
  const out: ChatPromptOption[] = [];
  for (let i = 0; i < rawOpts.length; i++) {
    const o = asRecord(rawOpts[i]);
    if (!o) {
      continue;
    }
    const id = getStr(o, 'id');
    const label = getStr(o, 'label', id);
    if (id.length === 0) {
      continue;
    }
    out.push({
      id,
      label,
      description: getStr(o, 'description'),
      intent: getStr(o, 'intent')
    });
  }
  return out;
}

function summarizeInputObject(val: Object | undefined): string {
  if (val === undefined || val === null) {
    return '';
  }
  if (typeof val === 'string') {
    return val.length > 240 ? `${val.slice(0, 240)}…` : val;
  }
  try {
    const rec = asRecord(val);
    if (rec) {
      const cmd = getStr(rec, 'command') || getStr(rec, 'cmd') || getStr(rec, 'CommandLine');
      if (cmd.length > 0) {
        return cmd.length > 200 ? `${cmd.slice(0, 200)}…` : cmd;
      }
      const p = getStr(rec, 'path') || getStr(rec, 'file_path') || getStr(rec, 'filePath') || getStr(rec, 'Path');
      if (p.length > 0) {
        return p;
      }
      const q = getStr(rec, 'query') || getStr(rec, 'pattern');
      if (q.length > 0) {
        return q;
      }
    }
    const s = JSON.stringify(val);
    return s.length > 240 ? `${s.slice(0, 240)}…` : s;
  } catch {
    return '';
  }
}

/**
 * Parses an Orca `AgentJournalRenderItem` into a displayable `NativeChatItem`.
 * Returns null for non-visual lifecycle rows (e.g. pure `turn` rows).
 */
export function parseJournalRenderItem(rawObj: Object): NativeChatItem | null {
  const row = asRecord(rawObj);
  if (!row) {
    return null;
  }
  const itemId = getStr(row, 'itemId');
  const revision = getNum(row, 'revision', 1);
  const sequence = getNum(row, 'sequence', 0);
  const sequenceIndex = getNum(row, 'sequenceIndex', 0);
  const observedAt = getNum(row, 'observedAt', Date.now());
  const body = asRecord(row['body']);
  if (!body || itemId.length === 0) {
    return null;
  }

  const kind = getStr(body, 'kind');

  if (kind === 'message') {
    const role = getStr(body, 'role', 'assistant');
    const blocks = getArr(body, 'blocks');
    const textParts: string[] = [];
    const attachments: ChatAttachmentChip[] = [];
    const asyncQuestionCalls: AsyncAgentQuestionCall[] = [];
    let asyncQuestionSlot = 0;
    let toolResultCallId = '';
    let toolResultName = '';
    let toolResultIsError = false;

    for (let i = 0; i < blocks.length; i++) {
      const blk = asRecord(blocks[i]);
      if (!blk) {
        continue;
      }
      const bType = getStr(blk, 'type');
      if (bType === 'text') {
        const t = getStr(blk, 'text');
        if (t.length > 0) {
          textParts.push(t);
        }
      } else if (bType === 'image-ref' || bType === 'image') {
        let p =
          getStr(blk, 'path') ||
          getStr(blk, 'filePath') ||
          getStr(blk, 'url') ||
          getStr(blk, 'uri') ||
          getStr(blk, 'src') ||
          getStr(blk, 'dataUrl');
        if (p.length === 0) {
          const rawData = getStr(blk, 'data') || getStr(blk, 'base64');
          const mime = getStr(blk, 'mimeType') || getStr(blk, 'mediaType') || getStr(blk, 'media_type') || 'image/png';
          if (rawData.length > 0) {
            p = rawData.startsWith('data:') ? rawData : `data:${mime};base64,${rawData}`;
          } else {
            const srcObj = asRecord(blk['source']);
            const srcData = getStr(srcObj, 'data');
            const srcMime = getStr(srcObj, 'media_type') || getStr(srcObj, 'mimeType') || 'image/png';
            if (srcData.length > 0) {
              p = srcData.startsWith('data:') ? srcData : `data:${srcMime};base64,${srcData}`;
            } else {
              const srcUrl = getStr(srcObj, 'url') || getStr(srcObj, 'path');
              if (srcUrl.length > 0) {
                p = srcUrl;
              }
            }
          }
        }
        const alt = getStr(blk, 'alt') || getStr(blk, 'name') || getStr(blk, 'caption');
        const name = alt.length > 0 ? alt : sanitizeUploadFileName(p.startsWith('data:') ? 'image.png' : (p || 'image.png'));
        if (p.length > 0) {
          attachments.push({
            name,
            path: p,
            isImage: true,
            localUri: '',
            byteLength: getNum(blk, 'byteLength', 0)
          });
        }
      } else if (bType === 'file-ref' || bType === 'attachment' || bType === 'media') {
        const p = getStr(blk, 'path') || getStr(blk, 'filePath') || getStr(blk, 'url') || getStr(blk, 'uri');
        const rawName = getStr(blk, 'name') || getStr(blk, 'alt') || sanitizeUploadFileName(p || 'file');
        const mime = getStr(blk, 'mimeType') || getStr(blk, 'mediaType') || getStr(blk, 'kind');
        const isImg = mime.toLowerCase().startsWith('image/') || mime.toLowerCase() === 'image' || isImageFileName(rawName) || isImageFileName(p);
        if (p.length > 0) {
          attachments.push({
            name: rawName,
            path: p,
            isImage: isImg,
            localUri: '',
            byteLength: getNum(blk, 'byteLength', 0)
          });
        }
      } else if (bType === 'tool-call') {
        const name = getStr(blk, 'name', 'tool');
        if (role === 'assistant' && name === ASYNC_QUESTION_TOOL) {
          const call = parseAsyncQuestionCall(blk, itemId, asyncQuestionSlot++);
          if (call !== null) {
            asyncQuestionCalls.push(call);
          }
          continue;
        }
        if (toolResultName.length === 0) {
          toolResultName = name;
        }
        const summary = summarizeInputObject(blk['input']);
        textParts.push(summary.length > 0 ? `[工具 ${name}] ${summary}` : `[工具 ${name}]`);
      } else if (bType === 'tool-result') {
        const cid = getStr(blk, 'callId');
        if (cid.length > 0 && toolResultCallId.length === 0) {
          toolResultCallId = cid;
        }
        if (getBool(blk, 'isError', false)) {
          toolResultIsError = true;
        }
        const output = getStr(blk, 'output');
        if (output.length > 0) {
          const shortOut = output.length > 800 ? `${output.slice(0, 800)}…` : output;
          textParts.push(shortOut);
        }
      }
    }

    const joined = textParts.join('\n').trim();
    if (joined.length === 0 && attachments.length === 0 && asyncQuestionCalls.length === 0) {
      return null;
    }

    if (role === 'tool') {
      const label = toolResultName.length > 0 ? toolResultName : '工具输出';
      return {
        id: itemId,
        revision,
        kind: 'tool',
        text: label,
        timestamp: observedAt,
        sequence,
        sequenceIndex,
        deliveryState: 'sent',
        attachments,
        toolCall: {
          name: label,
          inputSummary: '',
          outputSummary: joined,
          state: toolResultIsError ? 'failed' : 'completed',
          callId: toolResultCallId.length > 0 ? toolResultCallId : undefined,
          isResultOnly: true
        }
      };
    }

    let chatKind: ChatMessageKind = 'assistant';
    if (role === 'user') {
      chatKind = 'user';
    } else if (role === 'reasoning') {
      chatKind = 'reasoning';
    } else if (role === 'system') {
      chatKind = 'system';
    }

    return {
      id: itemId,
      revision,
      kind: chatKind,
      text: joined,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments,
      asyncQuestionCalls: asyncQuestionCalls.length > 0 ? asyncQuestionCalls : undefined,
      hideFromTranscript: joined.length === 0 && attachments.length === 0,
      closesAsyncQuestions: (role === 'user' && getStr(asRecord(body['from']), 'kind') !== 'agent') ||
        (role === 'system' && joined === 'Conversation interrupted')
    };
  }

  if (kind === 'tool-call') {
    const name = getStr(body, 'name', '工具调用');
    if (name === ASYNC_QUESTION_TOOL) {
      const call = parseAsyncQuestionCall(body, itemId, 0);
      const active = call !== null && getStr(body, 'endedAs') !== 'interrupted' && getStr(body, 'state') !== 'failed';
      return {
        id: itemId, revision, kind: 'tool', text: '', timestamp: observedAt, sequence, sequenceIndex,
        deliveryState: 'sent', attachments: [], asyncQuestionCalls: active && call !== null ? [call] : undefined,
        hideFromTranscript: true
      };
    }
    const callId = getStr(body, 'callId');
    const rawState = getStr(body, 'state', 'completed');
    const state: 'running' | 'completed' | 'failed' =
      rawState === 'running' ? 'running' : (rawState === 'failed' ? 'failed' : 'completed');
    const inputSummary = summarizeInputObject(body['input']);
    const outRec = asRecord(body['output']);
    let outputSummary = getStr(outRec, 'head');
    if (outputSummary.length > 800) {
      outputSummary = `${outputSummary.slice(0, 800)}…`;
    }
    return {
      id: itemId,
      revision,
      kind: 'tool',
      text: name,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      toolCall: {
        name,
        inputSummary,
        outputSummary,
        state,
        callId: callId.length > 0 ? callId : undefined
      }
    };
  }

  if (kind === 'diff') {
    const path = getStr(body, 'path', '文件变更');
    const patchRec = asRecord(body['patch']);
    let head = getStr(patchRec, 'head');
    if (head.length > 600) {
      head = `${head.slice(0, 600)}…`;
    }
    return {
      id: itemId,
      revision,
      kind: 'diff',
      text: path,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      diff: {
        path,
        patchHead: head
      }
    };
  }

  if (kind === 'approval') {
    const title = getStr(body, 'displayName') || getStr(body, 'title') || getStr(body, 'toolName', '等待审批');
    const detail = getStr(body, 'detail') || getStr(body, 'description') || getStr(body, 'decisionReason');
    const options = parsePromptOptions(getArr(body, 'options'));
    const resRec = asRecord(body['resolution']);
    const resStateRaw = getStr(resRec, 'state', 'pending');
    const resState: 'pending' | 'resolved' | 'cancelled' =
      resStateRaw === 'resolved' ? 'resolved' : (resStateRaw === 'cancelled' ? 'cancelled' : 'pending');
    const approval: ChatApprovalPayload = {
      itemId,
      revision,
      title,
      detail,
      options,
      resolutionState: resState,
      selectedOptionId: getStr(resRec, 'selectedOptionId')
    };
    return {
      id: itemId,
      revision,
      kind: 'approval',
      text: title,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      approval
    };
  }

  if (kind === 'question') {
    const topQuestionText = getStr(body, 'question', 'Agent 提问');
    const topOptions = parsePromptOptions(getArr(body, 'options'));
    const topFreeTextQid = getStr(body, 'freeTextQuestionId');
    const topFreeTextRec = asRecord(body['freeTextInput']);
    const topAllowEmpty = getBool(topFreeTextRec, 'allowEmpty', false);

    const rawSubQuestions = getArr(body, 'questions');
    const hasQuestionsGroup = rawSubQuestions.length > 0;
    const parsedQuestions: ChatQuestionItem[] = [];

    if (hasQuestionsGroup) {
      for (let i = 0; i < rawSubQuestions.length; i++) {
        const subRec = asRecord(rawSubQuestions[i]);
        if (!subRec) {
          continue;
        }
        const subId = getStr(subRec, 'id') || `q${i + 1}`;
        const subText = getStr(subRec, 'question') || topQuestionText;
        const subOptions = parsePromptOptions(getArr(subRec, 'options'));
        const subMulti = getBool(subRec, 'multiSelect', getBool(subRec, 'is_multi_select', false));
        const subSkippable = getBool(subRec, 'skippable', false);
        const subFreeTextQid = getStr(subRec, 'freeTextQuestionId');
        const subFreeTextRec = asRecord(subRec['freeTextInput']);
        const subAllowEmpty = getBool(subFreeTextRec, 'allowEmpty', false);
        parsedQuestions.push({
          id: subId,
          question: subText,
          options: subOptions,
          multiSelect: subMulti,
          skippable: subSkippable,
          freeTextQuestionId: subFreeTextQid,
          allowEmptyFreeText: subAllowEmpty
        });
      }
    }

    if (parsedQuestions.length === 0) {
      parsedQuestions.push({
        id: topFreeTextQid.length > 0 ? topFreeTextQid : 'q1',
        question: topQuestionText,
        options: topOptions,
        multiSelect: false,
        skippable: false,
        freeTextQuestionId: topFreeTextQid,
        allowEmptyFreeText: topAllowEmpty
      });
    }

    const firstQuestion = parsedQuestions[0];
    let anyFreeText = false;
    for (let i = 0; i < parsedQuestions.length; i++) {
      if (parsedQuestions[i].freeTextQuestionId.length > 0) {
        anyFreeText = true;
        break;
      }
    }

    const resRec = asRecord(body['resolution']);
    const resStateRaw = getStr(resRec, 'state', 'pending');
    const resState: 'pending' | 'resolved' | 'cancelled' =
      resStateRaw === 'resolved' ? 'resolved' : (resStateRaw === 'cancelled' ? 'cancelled' : 'pending');

    const question: ChatQuestionPayload = {
      itemId,
      revision,
      question: firstQuestion.question,
      questionId: firstQuestion.id,
      options: firstQuestion.options,
      questions: parsedQuestions,
      hasQuestionsGroup,
      resolutionState: resState,
      selectedOptionId: getStr(resRec, 'selectedOptionId'),
      allowFreeText: anyFreeText
    };
    return {
      id: itemId,
      revision,
      kind: 'question',
      text: firstQuestion.question,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      question
    };
  }

  if (kind === 'status') {
    const presentation = getStr(body, 'presentation');
    let text = getStr(body, 'text');
    if (presentation === 'harness-switched') {
      const hs = asRecord(body['harnessSwitch']);
      if (hs) {
        const fromRaw = getStr(hs, 'fromAgent');
        const toRaw = getStr(hs, 'toAgent');
        const toModel = getStr(hs, 'toModel');
        const fromLabel = fromRaw.length > 0 ? V2WorkspaceHelper.formatAgentDisplayName(fromRaw) : '原 Agent';
        const toLabel = toRaw.length > 0 ? V2WorkspaceHelper.formatAgentDisplayName(toRaw) : '新 Agent';
        text = toModel.length > 0
          ? `已切换 Agent：${fromLabel} → ${toLabel}（${toModel}）`
          : `已切换 Agent：${fromLabel} → ${toLabel}`;
      }
    }
    if (text.length === 0) {
      return null;
    }
    return {
      id: itemId,
      revision,
      kind: 'system',
      text,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      closesAsyncQuestions: text === 'Conversation interrupted'
    };
  }

  if (kind === 'turn' && getStr(body, 'state') === 'interrupted' && !getBool(body, 'steered') &&
    getStr(row, 'agentId').length === 0) {
    const completedAt = getNum(body, 'completedAt', 0);
    if (completedAt > 0) {
      return {
        id: itemId, revision, kind: 'system', text: '', timestamp: observedAt, sequence, sequenceIndex,
        deliveryState: 'sent', attachments: [], hideFromTranscript: true, asyncQuestionInterruptedAt: completedAt
      };
    }
  }

  return null;
}

function parseCursor(val: Object | undefined): AgentSessionCursor | null {
  const rec = asRecord(val);
  if (!rec) {
    return null;
  }
  const epoch = getStr(rec, 'epoch');
  const seq = getNum(rec, 'sequence', -1);
  if (epoch.length === 0 || seq < 0) {
    return null;
  }
  return { epoch, sequence: seq };
}

function parseHistoryPage(pageRec: Record<string, Object>, overrideFence?: number): AgentSessionSnapshotResult {
  const rawItems = getArr(pageRec, 'items');
  const items: NativeChatItem[] = [];
  let isWorking = false;

  for (let i = 0; i < rawItems.length; i++) {
    const rowRec = asRecord(rawItems[i]);
    if (rowRec) {
      const bodyRec = asRecord(rowRec['body']);
      if (bodyRec && getStr(bodyRec, 'kind') === 'turn') {
        const turnState = getStr(bodyRec, 'state');
        isWorking = turnState === 'running' || turnState === 'working';
      }
    }
    const parsed = parseJournalRenderItem(rawItems[i]);
    if (parsed !== null) {
      items.push(parsed);
    }
  }

  const latestTurn = asRecord(pageRec['latestTurn']);
  if (latestTurn) {
    const turn = asRecord(latestTurn['turn']);
    if (turn) {
      const st = getStr(turn, 'state');
      isWorking = st === 'running' || st === 'working';
    }
  }

  const winRec = asRecord(pageRec['window']);
  const liveCursor = parseCursor(pageRec['liveCursor']) ?? parseCursor(winRec ? winRec['newest'] : undefined);
  const oldestCursor = parseCursor(winRec ? winRec['oldest'] : undefined);
  const fence = overrideFence !== undefined && overrideFence > 0
    ? overrideFence
    : getNum(pageRec, 'fence', 1);

  return {
    fence: fence > 0 ? fence : 1,
    epoch: getStr(pageRec, 'epoch'),
    cursor: liveCursor,
    oldestCursor,
    hasOlder: getBool(pageRec, 'hasOlder', false),
    items,
    isWorking
  };
}

export class OrcaNativeService {
  private static extractDetectedAgentIds(resp: RpcResponse): string[] | null {
    if (!resp.ok || !resp.result) {
      return null;
    }
    let arr: Object[] = [];
    if (Array.isArray(resp.result)) {
      arr = resp.result as Object[];
    } else {
      const rec = asRecord(resp.result);
      arr = getArr(rec, 'agents');
    }
    const ids: string[] = [];
    const seen: Set<string> = new Set();
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i];
      let rawId = '';
      if (typeof item === 'string') {
        rawId = item.trim();
      } else {
        const rec = asRecord(item);
        if (rec) {
          rawId = getStr(rec, 'agent') || getStr(rec, 'id') || getStr(rec, 'name');
        }
      }
      const norm = rawId.toLowerCase();
      if (norm.length === 0 || norm === 'blank' || norm === '__blank__' || seen.has(norm)) {
        continue;
      }
      seen.add(norm);
      ids.push(rawId);
    }
    return ids;
  }

  private static parseHostAgentCatalog(
    agentsResp: RpcResponse,
    settingsResp: RpcResponse,
    installedResp: RpcResponse,
    existingSessions: NativeSessionSummary[]
  ): HostAgentCatalogResult {
    let defaultAgentId = '';
    const disabledIds: Set<string> = new Set();
    const configuredEnvIds: Set<string> = new Set();

    const applySettingsObj = (settingsRec: Record<string, Object> | null): void => {
      if (!settingsRec) {
        return;
      }
      const def = getStr(settingsRec, 'defaultTuiAgent').trim().toLowerCase();
      if (def.length > 0 && def !== 'blank' && def !== '__blank__') {
        defaultAgentId = def;
      }
      const disabledArr = getArr(settingsRec, 'disabledTuiAgents');
      for (let i = 0; i < disabledArr.length; i++) {
        if (typeof disabledArr[i] === 'string') {
          const norm = (disabledArr[i] as string).trim().toLowerCase();
          if (norm.length > 0) {
            disabledIds.add(norm);
          }
        }
      }
      const envRec = asRecord(settingsRec['agentDefaultEnv']);
      if (envRec) {
        const envKeys = Object.keys(envRec);
        for (let i = 0; i < envKeys.length; i++) {
          const norm = envKeys[i].trim().toLowerCase();
          if (norm.length > 0) {
            configuredEnvIds.add(norm);
          }
        }
      }
    };

    if (settingsResp.ok && settingsResp.result) {
      const rootRec = asRecord(settingsResp.result);
      const settingsRec = asRecord(rootRec ? rootRec['settings'] : undefined) ?? rootRec;
      applySettingsObj(settingsRec);
    }
    // `preflight.installedAgents` also embeds authoritative `settings: { disabledTuiAgents, defaultTuiAgent }`
    if (installedResp.ok && installedResp.result && !Array.isArray(installedResp.result)) {
      const instRec = asRecord(installedResp.result);
      const instSettings = asRecord(instRec ? instRec['settings'] : undefined);
      applySettingsObj(instSettings);
    }

    const activeSessionAgents: Set<string> = new Set();
    for (let i = 0; i < existingSessions.length; i++) {
      const s = existingSessions[i];
      if (s.kind === 'agent-chat' && s.agent.trim().length > 0) {
        activeSessionAgents.add(V2WorkspaceHelper.sessionAgentKey(s.agent));
      }
    }

    interface RawHostAgent {
      id: string;
      displayName: string;
      subtitle: string;
      managedRuntime: boolean;
      order: number;
    }

    const registeredList: RawHostAgent[] = [];
    const registeredById: Map<string, RawHostAgent> = new Map();

    if (agentsResp.ok && agentsResp.result) {
      const rootRec = asRecord(agentsResp.result);
      const arr = Array.isArray(agentsResp.result)
        ? (agentsResp.result as Object[])
        : getArr(rootRec, 'agents');
      for (let i = 0; i < arr.length; i++) {
        const item = arr[i];
        let id = '';
        let serverLabel = '';
        let serverDesc = '';
        let managedRuntime = false;
        if (typeof item === 'string') {
          id = item.trim();
        } else {
          const rec = asRecord(item);
          if (rec) {
            id = getStr(rec, 'agent') || getStr(rec, 'id') || getStr(rec, 'name');
            serverLabel = getStr(rec, 'displayName') || getStr(rec, 'label') || getStr(rec, 'title');
            serverDesc = getStr(rec, 'description') || getStr(rec, 'subtitle') || getStr(rec, 'summary');
            managedRuntime = getBool(rec, 'managedRuntime', false);
          }
        }
        const norm = id.trim().toLowerCase();
        if (norm.length === 0 || registeredById.has(norm)) {
          continue;
        }
        const entry: RawHostAgent = {
          id: id.trim(),
          displayName: serverLabel.length > 0 ? serverLabel : V2WorkspaceHelper.formatAgentDisplayName(id),
          subtitle: serverDesc.length > 0 ? serverDesc : V2WorkspaceHelper.agentSubtitle(id, managedRuntime),
          managedRuntime,
          order: i
        };
        registeredById.set(norm, entry);
        registeredList.push(entry);
      }
    }

    const detectedIds = OrcaNativeService.extractDetectedAgentIds(installedResp);
    const candidateList: RawHostAgent[] = [];
    if (detectedIds !== null) {
      // Exact parity with Orca desktop & mobile-web: only agents installed/detected on this host,
      // excluding any disabled in `settings.disabledTuiAgents`.
      for (let i = 0; i < detectedIds.length; i++) {
        const id = detectedIds[i];
        const norm = id.toLowerCase();
        if (disabledIds.has(norm)) {
          continue;
        }
        const reg = registeredById.get(norm);
        if (reg) {
          candidateList.push({
            id: reg.id,
            displayName: reg.displayName,
            subtitle: reg.subtitle,
            managedRuntime: reg.managedRuntime,
            order: i
          });
        } else {
          candidateList.push({
            id,
            displayName: V2WorkspaceHelper.formatAgentDisplayName(id),
            subtitle: V2WorkspaceHelper.agentSubtitle(id, false),
            managedRuntime: false,
            order: i
          });
        }
      }
    } else {
      // Fallback for older Orca hosts that don't support `preflight.detectAgents`
      const fallbackDefaults: RawHostAgent[] = [
        {
          id: 'antigravity',
          displayName: V2WorkspaceHelper.formatAgentDisplayName('antigravity'),
          subtitle: V2WorkspaceHelper.agentSubtitle('antigravity'),
          managedRuntime: false,
          order: 0
        },
        {
          id: 'codex',
          displayName: V2WorkspaceHelper.formatAgentDisplayName('codex'),
          subtitle: V2WorkspaceHelper.agentSubtitle('codex', true),
          managedRuntime: true,
          order: 1
        }
      ];
      const baseList: RawHostAgent[] = registeredList.length > 0 ? registeredList : fallbackDefaults;
      for (let i = 0; i < baseList.length; i++) {
        if (!disabledIds.has(baseList[i].id.toLowerCase())) {
          candidateList.push(baseList[i]);
        }
      }
    }

    const effective = candidateList;
    const resolvedDefault =
      defaultAgentId.length > 0 && effective.some((a: RawHostAgent) => a.id.toLowerCase() === defaultAgentId)
        ? defaultAgentId
        : (effective.length > 0 ? effective[0].id.toLowerCase() : 'antigravity');

    const rankOf = (a: RawHostAgent): number => {
      const k = a.id.toLowerCase();
      if (k === resolvedDefault) {
        return 0;
      }
      if (activeSessionAgents.has(k)) {
        return 1;
      }
      if (configuredEnvIds.has(k)) {
        return 2;
      }
      if (k === 'antigravity' || k === 'codex' || k === 'dsh' || k === 'claude') {
        return 3;
      }
      if (a.managedRuntime) {
        return 4;
      }
      return 5;
    };

    effective.sort((a: RawHostAgent, b: RawHostAgent) => {
      const ra = rankOf(a);
      const rb = rankOf(b);
      if (ra !== rb) {
        return ra - rb;
      }
      return a.order - b.order;
    });

    const agents: HostAgentOption[] = [];
    for (let i = 0; i < effective.length; i++) {
      const item = effective[i];
      agents.push({
        id: item.id,
        displayName: item.displayName,
        subtitle: item.subtitle,
        managedRuntime: item.managedRuntime,
        isDefault: item.id.toLowerCase() === resolvedDefault
      });
    }

    let finalDefaultId = agents.length > 0 ? agents[0].id : 'antigravity';
    for (let i = 0; i < agents.length; i++) {
      if (agents[i].isDefault) {
        finalDefaultId = agents[i].id;
        break;
      }
    }

    hilog.info(
      0xFF00,
      'OrcaNative',
      'hostAgents: detected=%{public}d disabled=%{public}d enabled=%{public}d [%{public}s]',
      detectedIds ? detectedIds.length : -1,
      disabledIds.size,
      agents.length,
      agents.map((a: HostAgentOption) => a.id).join(',')
    );

    return {
      agents,
      defaultAgentId: finalDefaultId
    };
  }

  private static async fetchInstalledAgents(rpc: OrcaRpcClient, forceRefresh: boolean): Promise<RpcResponse> {
    if (forceRefresh) {
      // Refresh server PATH/cache first, then query `preflight.installedAgents` so ACP-only agents (e.g. `dsh`) are included
      await rpc.sendRequest('preflight.refreshAgents', {} as Record<string, Object>, 12000)
        .catch((): RpcResponse => ({ id: '', ok: false }));
    }
    const instResp = await rpc.sendRequest('preflight.installedAgents', {} as Record<string, Object>, 10000)
      .catch((): RpcResponse => ({ id: '', ok: false }));
    if (instResp.ok) {
      return instResp;
    }
    // Fallback for older Orca hosts that only expose `preflight.detectAgents`
    return await rpc.sendRequest('preflight.detectAgents', {} as Record<string, Object>, 10000)
      .catch((): RpcResponse => ({ id: '', ok: false }));
  }

  /**
   * Queries the host's dynamically installed & enabled Agents
   * (`preflight.installedAgents` -> fallback `preflight.detectAgents`, enriched by `agentSession.agents` + `settings.get`).
   */
  static async loadHostAgents(
    rpc: OrcaRpcClient,
    existingSessions: NativeSessionSummary[] = [],
    forceRefresh: boolean = false,
    requireSettings: boolean = false
  ): Promise<HostAgentCatalogResult> {
    if (rpc.getSnapshot().state !== 'connected') {
      if (requireSettings) {
        throw new Error('主机尚未连接');
      }
      return { agents: [], defaultAgentId: 'antigravity' };
    }
    const res = await Promise.all([
      rpc.sendRequest('agentSession.agents', null, 10000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('settings.get', null, 10000).catch((): RpcResponse => ({ id: '', ok: false })),
      OrcaNativeService.fetchInstalledAgents(rpc, forceRefresh)
    ]);
    if (requireSettings && !res[1].ok && res[1].error?.code !== 'method_not_found') {
      throw new Error('暂时无法读取桌面端默认设置。');
    }
    return OrcaNativeService.parseHostAgentCatalog(res[0], res[1], res[2], existingSessions);
  }

  /**
   * Loads repos, worktrees, session tabs, live terminals, and host-installed enabled Agents.
   */
  static async loadWorkspacesAndSessions(rpc: OrcaRpcClient): Promise<WorkspaceDiscoveryResult> {
    if (rpc.getSnapshot().state !== 'connected') {
      throw new Error('主机尚未连接');
    }
    const results = await Promise.all([
      rpc.sendRequest('repo.list', {} as Record<string, Object>, 15000).catch((e: Error): RpcResponse => ({
        id: '',
        ok: false,
        error: { code: 'TRANSPORT_ERROR', message: e.message }
      })),
      rpc.sendRequest('worktree.list', {} as Record<string, Object>, 15000).catch((e: Error): RpcResponse => ({
        id: '',
        ok: false,
        error: { code: 'TRANSPORT_ERROR', message: e.message }
      })),
      rpc.sendRequest('session.tabs.listAll', null, 15000).catch((e: Error): RpcResponse => ({
        id: '',
        ok: false,
        error: { code: 'TRANSPORT_ERROR', message: e.message }
      })),
      rpc.sendRequest('terminal.list', { 'includePreview': true } as Record<string, Object>, 15000)
        .catch((e: Error): RpcResponse => ({
          id: '',
          ok: false,
          error: { code: 'TRANSPORT_ERROR', message: e.message }
        })),
      rpc.sendRequest('agentActivity.marks', null, 10000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('agentSession.agents', null, 10000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('settings.get', null, 10000).catch((): RpcResponse => ({ id: '', ok: false })),
      OrcaNativeService.fetchInstalledAgents(rpc, false)
    ]);

    const repoResp = results[0];
    const wtResp = results[1];
    const tabsResp = results[2];
    const termResp = results[3];
    const marksResp = results[4];
    const agentsResp = results[5];
    const settingsResp = results[6];
    const detectedResp = results[7];

    if (!repoResp.ok && !wtResp.ok && !tabsResp.ok && !termResp.ok) {
      const firstErr =
        repoResp.error?.message ||
        wtResp.error?.message ||
        tabsResp.error?.message ||
        termResp.error?.message ||
        '同步工作区与会话失败';
      throw new Error(firstErr);
    }
    if (rpc.getSnapshot().state !== 'connected' && !repoResp.ok && !wtResp.ok) {
      throw new Error('连接已中断，已保留当前缓存');
    }

    const acknowledgedByPaneKey: Map<string, number> = new Map();
    const manuallyUnreadByPaneKey: Map<string, number> = new Map();
    if (marksResp.ok && marksResp.result) {
      const mRec = asRecord(marksResp.result);
      const ackRec = asRecord(mRec ? mRec['acknowledgedAgentsByPaneKey'] : undefined);
      if (ackRec) {
        const keys = Object.keys(ackRec);
        for (let i = 0; i < keys.length; i++) {
          const v = ackRec[keys[i]];
          if (typeof v === 'number' && Number.isFinite(v) && v > 0) {
            acknowledgedByPaneKey.set(keys[i], v);
          }
        }
      }
      const manualRec = asRecord(mRec ? mRec['manuallyUnreadTurnsByPaneKey'] : undefined);
      if (manualRec) {
        const keys = Object.keys(manualRec);
        for (let i = 0; i < keys.length; i++) {
          const v = manualRec[keys[i]];
          if (typeof v === 'number' && Number.isFinite(v) && v > 0) {
            manuallyUnreadByPaneKey.set(keys[i], v);
          }
        }
      }
    }

    // 1. Parse Repos
    const repos: NativeRepoInfo[] = [];
    const repoNameById: Map<string, string> = new Map();
    if (repoResp.ok && repoResp.result) {
      const rawRepos = Array.isArray(repoResp.result)
        ? (repoResp.result as Object[])
        : getArr(asRecord(repoResp.result), 'repos');
      for (let i = 0; i < rawRepos.length; i++) {
        const r = asRecord(rawRepos[i]);
        if (!r) {
          continue;
        }
        const id = getStr(r, 'id') || getStr(r, 'path');
        const path = getStr(r, 'path');
        const name = getStr(r, 'displayName') || getStr(r, 'name') || sanitizeUploadFileName(path) || id;
        if (id.length > 0) {
          repos.push({ id, name, path, kind: getStr(r, 'kind', 'git') });
          repoNameById.set(id, name);
          if (path.length > 0) {
            repoNameById.set(path, name);
          }
        }
      }
    }

    // 2. Parse Worktrees
    const worktrees: NativeWorktreeInfo[] = [];
    const wtById: Map<string, NativeWorktreeInfo> = new Map();
    const wtByPath: Map<string, NativeWorktreeInfo> = new Map();

    if (wtResp.ok && wtResp.result) {
      const rawWts = Array.isArray(wtResp.result)
        ? (wtResp.result as Object[])
        : getArr(asRecord(wtResp.result), 'worktrees');
      for (let i = 0; i < rawWts.length; i++) {
        const w = asRecord(rawWts[i]);
        if (!w) {
          continue;
        }
        const id = getStr(w, 'id') || getStr(w, 'worktreeId') || getStr(w, 'path');
        const path = getStr(w, 'path');
        const branch = getStr(w, 'branch') || getStr(w, 'headBranch');
        const name = getStr(w, 'displayName') || getStr(w, 'name') || branch || sanitizeUploadFileName(path) || id;
        const repoId = getStr(w, 'repoId') || getStr(w, 'repoPath');
        const repoName = getStr(w, 'repoName') || repoNameById.get(repoId) || sanitizeUploadFileName(path) || '工作区';
        const isArchived = getBool(w, 'isArchived', false);
        const selector = id.startsWith('id:') ? id : (id.length > 0 ? `id:${id}` : path);
        const info: NativeWorktreeInfo = {
          id,
          selector,
          name,
          branch,
          path,
          repoId,
          repoName,
          lastActivityAt: getNum(w, 'lastActivityAt', getNum(w, 'createdAt', 0)),
          isArchived
        };
        if (!isArchived && id.length > 0) {
          worktrees.push(info);
          wtById.set(id, info);
          wtById.set(selector, info);
          if (path.length > 0) {
            wtByPath.set(path, info);
          }
        }
      }
    }

    const sessions: NativeSessionSummary[] = [];
    const seenSessionKeys: Set<string> = new Set();

    const lookupWorktree = (wtKey: string): NativeWorktreeInfo | undefined => {
      if (wtById.has(wtKey)) {
        return wtById.get(wtKey);
      }
      if (wtKey.startsWith('id:') && wtById.has(wtKey.slice(3))) {
        return wtById.get(wtKey.slice(3));
      }
      if (wtByPath.has(wtKey)) {
        return wtByPath.get(wtKey);
      }
      return undefined;
    };

    // 3. Parse session.tabs.listAll (covers BOTH structured agent-chat tabs AND terminal tabs!)
    if (tabsResp.ok && tabsResp.result) {
      const resObj = asRecord(tabsResp.result);
      let frames: Object[] = [];
      if (Array.isArray(tabsResp.result)) {
        frames = tabsResp.result as Object[];
      } else if (resObj) {
        const candidateFrames = getArr(resObj, 'worktrees');
        const candidateItems = getArr(resObj, 'items');
        const candidateSnapshots = getArr(resObj, 'snapshots');
        if (candidateFrames.length > 0) {
          frames = candidateFrames;
        } else if (candidateItems.length > 0) {
          frames = candidateItems;
        } else if (candidateSnapshots.length > 0) {
          frames = candidateSnapshots;
        } else {
          // Sometimes returned as Record<worktreeId, Frame>
          const mapRec = asRecord(resObj['byWorktree']) ?? resObj;
          const keys = Object.keys(mapRec);
          for (let k = 0; k < keys.length; k++) {
            const v = asRecord(mapRec[keys[k]]);
            if (v && (Array.isArray(v['tabs']) || typeof v['worktree'] === 'string')) {
              frames.push(v);
            }
          }
        }
      }

      for (let i = 0; i < frames.length; i++) {
        const frame = asRecord(frames[i]);
        if (!frame) {
          continue;
        }
        const wtKey = getStr(frame, 'worktree') || getStr(frame, 'worktreeId');
        const wt = lookupWorktree(wtKey);
        const tabs = getArr(frame, 'tabs');

        for (let j = 0; j < tabs.length; j++) {
          const tab = asRecord(tabs[j]);
          if (!tab) {
            continue;
          }
          const tabType = getStr(tab, 'type') || getStr(tab, 'kind');
          const tabId = getStr(tab, 'id') || getStr(tab, 'tabId');
          const rawSessionId = getStr(tab, 'sessionId') || getStr(tab, 'agentSessionId');
          const sessionId = rawSessionId.length > 0
            ? rawSessionId
            : (tabId.startsWith('agent-session:') ? tabId.slice('agent-session:'.length) : '');
          const terminalHandle = getStr(tab, 'terminal') || getStr(tab, 'terminalHandle') || getStr(tab, 'ptyId') || getStr(tab, 'handle');

          const isAgentChat =
            tabType === 'agent-chat' ||
            tabType === 'agent-session' ||
            tabType === 'chat' ||
            tabType === 'structured-agent' ||
            (sessionId.length > 0 && terminalHandle.length === 0);
          const isTerminal =
            tabType === 'terminal' ||
            terminalHandle.length > 0;

          if (!isAgentChat && !isTerminal) {
            continue;
          }

          const key = isAgentChat ? `chat:${sessionId || tabId}` : `term:${terminalHandle || tabId}`;
          if (seenSessionKeys.has(key)) {
            continue;
          }
          seenSessionKeys.add(key);

          const agentStatus = asRecord(tab['agentStatus']);
          const rawStatus =
            getStr(agentStatus, 'status') ||
            getStr(tab, 'status') ||
            (getBool(tab, 'isSleeping', false) ? 'sleeping' : 'idle');

          const agentName =
            getStr(tab, 'agent') ||
            getStr(agentStatus, 'agent') ||
            getStr(tab, 'provider') ||
            (isAgentChat ? 'Agent' : 'Terminal');

          const title =
            getStr(tab, 'customTitle') ||
            getStr(tab, 'conversationName') ||
            getStr(tab, 'title') ||
            getStr(tab, 'label') ||
            (isAgentChat ? `${agentName} 对话` : 'Terminal');

          const preview =
            getStr(tab, 'lastAssistantMessage') ||
            getStr(tab, 'latestPrompt') ||
            getStr(agentStatus, 'summary') ||
            getStr(tab, 'preview');

          const wtId = wt ? wt.id : wtKey;
          const wtSel = wt ? wt.selector : (wtKey.length > 0 ? wtKey : '');
          const wtName = wt ? wt.name : (wtKey.length > 0 ? wtKey : '默认工作区');
          const wtPath = wt ? wt.path : '';
          const repoName = wt ? wt.repoName : '主机';

          // Only use session/tab-level activity timestamps here — never fall back to
          // worktree.createdAt (project creation time). Live session timestamps arrive
          // from agentSession.subscribeStatus and are merged in NativeHostPage.
          const tabUpdatedAt = Math.max(
            getNum(tab, 'updatedAt', 0),
            getNum(tab, 'lastActivityAt', 0),
            getNum(agentStatus, 'turnCompletedAt', 0),
            getNum(agentStatus, 'turnEndedAt', 0),
            getNum(agentStatus, 'updatedAt', 0),
            getNum(agentStatus, 'statusStartedAt', 0)
          );

          const paneKey = getStr(tab, 'paneKey') ||
            (isAgentChat && sessionId.length > 0 ? `agent-session:${sessionId}` : (tabId || terminalHandle));
          const manualUnreadTs = manuallyUnreadByPaneKey.get(paneKey) ?? 0;
          const ackTs = acknowledgedByPaneKey.get(paneKey) ?? 0;
          const rawTabUnread = getBool(tab, 'isUnread', false) || getBool(tab, 'unread', false);
          const resolvedUnread = manualUnreadTs > 0 ||
            (rawTabUnread && !(ackTs > 0 && tabUpdatedAt > 0 && ackTs >= tabUpdatedAt)) ||
            (ackTs > 0 && tabUpdatedAt > ackTs);

          sessions.push({
            key,
            kind: isAgentChat ? 'agent-chat' : 'terminal',
            title,
            subtitle: `${repoName} · ${wtName}`,
            worktreeId: wtId,
            worktreeSelector: wtSel,
            worktreeName: wtName,
            worktreePath: wtPath,
            repoName,
            sessionId,
            terminalHandle,
            tabId,
            paneKey,
            agent: agentName,
            status: mapProjectedStatus(rawStatus),
            preview: preview.length > 0 ? TerminalTranscriptParser.extractPreview(preview) : '',
            updatedAt: tabUpdatedAt,
            unread: resolvedUnread
          });
        }
      }
    }

    // 4. Merge terminal.list (catches live CLI agents like Antigravity / Claude Code / Codex running in PTYs)
    if (termResp.ok && termResp.result) {
      const rawTerms = Array.isArray(termResp.result)
        ? (termResp.result as Object[])
        : getArr(asRecord(termResp.result), 'terminals');
      for (let i = 0; i < rawTerms.length; i++) {
        const t = asRecord(rawTerms[i]);
        if (!t) {
          continue;
        }
        const handle = getStr(t, 'handle') || getStr(t, 'terminal') || getStr(t, 'ptyId') || getStr(t, 'id');
        if (handle.length === 0) {
          continue;
        }
        const key = `term:${handle}`;
        const wtKey = getStr(t, 'worktreeId') || getStr(t, 'worktree') || getStr(t, 'cwd');
        const wt = lookupWorktree(wtKey) ?? (getStr(t, 'cwd').length > 0 ? wtByPath.get(getStr(t, 'cwd')) : undefined);

        const rawPreview = getStr(t, 'preview') || getStr(t, 'lastLine');
        const cleanedPreview = rawPreview.length > 0 ? TerminalTranscriptParser.extractPreview(rawPreview) : '';

        const agentStatus = asRecord(t['agentStatus']);
        const termUpdatedAt = Math.max(
          getNum(t, 'lastOutputAt', 0),
          getNum(t, 'lastActivityAt', 0),
          getNum(t, 'updatedAt', 0),
          getNum(agentStatus, 'turnCompletedAt', 0),
          getNum(agentStatus, 'turnEndedAt', 0),
          getNum(agentStatus, 'updatedAt', 0),
          getNum(agentStatus, 'statusStartedAt', 0)
        );

        // If already seen from session.tabs.listAll, enrich preview/status/activity time
        if (seenSessionKeys.has(key)) {
          for (let s = 0; s < sessions.length; s++) {
            if (sessions[s].key === key) {
              if (sessions[s].preview.length === 0 && cleanedPreview.length > 0) {
                sessions[s].preview = cleanedPreview;
              }
              if (sessions[s].worktreePath.length === 0 && getStr(t, 'cwd').length > 0) {
                sessions[s].worktreePath = getStr(t, 'cwd');
              }
              if (termUpdatedAt > sessions[s].updatedAt) {
                sessions[s].updatedAt = termUpdatedAt;
              }
              break;
            }
          }
          continue;
        }
        seenSessionKeys.add(key);

        const rawStatus = getStr(agentStatus, 'status') || getStr(t, 'status', 'idle');
        const agentName = getStr(t, 'agent') || getStr(agentStatus, 'agent') || getStr(t, 'processName') || 'Terminal';
        const fallbackTermTitle = (agentName.length > 0 && agentName.toLowerCase() !== 'terminal')
          ? `终端 · ${agentName}`
          : '终端';
        const title = getStr(t, 'title') || getStr(t, 'paneTitle') || getStr(t, 'name') || fallbackTermTitle;

        const wtId = wt ? wt.id : (wtKey || 'default');
        const wtSel = wt ? wt.selector : (wtKey.length > 0 ? (wtKey.startsWith('id:') ? wtKey : `id:${wtKey}`) : '');
        const rawTermPath = getStr(t, 'worktreePath') || getStr(t, 'cwd');
        const wtName = wt ? wt.name : (getStr(t, 'worktreeName') || sanitizeUploadFileName(rawTermPath) || '终端');
        const wtPath = wt ? wt.path : rawTermPath;
        const repoName = wt ? wt.repoName : '工作区';

        const termTabId = getStr(t, 'tabId');
        const termPaneKey = getStr(t, 'paneKey') || termTabId || handle;
        const termManualUnread = (manuallyUnreadByPaneKey.get(termPaneKey) ?? 0) > 0;

        sessions.push({
          key,
          kind: 'terminal',
          title,
          subtitle: `${repoName} · ${wtName}`,
          worktreeId: wtId,
          worktreeSelector: wtSel,
          worktreeName: wtName,
          worktreePath: wtPath,
          repoName,
          sessionId: '',
          terminalHandle: handle,
          tabId: termTabId,
          paneKey: termPaneKey,
          agent: agentName,
          status: mapProjectedStatus(rawStatus),
          preview: cleanedPreview,
          updatedAt: termUpdatedAt,
          unread: termManualUnread
        });
      }
    }

    // 5. Group sessions under worktrees (and include any newly added repos without a worktree yet)
    const groupMap: Map<string, NativeWorkspaceGroup> = new Map();
    const coveredRepoIds: Set<string> = new Set();
    const coveredPaths: Set<string> = new Set();
    for (let i = 0; i < worktrees.length; i++) {
      const w = worktrees[i];
      if (w.repoId.length > 0) {
        coveredRepoIds.add(w.repoId);
      }
      if (w.path.length > 0) {
        coveredPaths.add(w.path);
      }
      groupMap.set(w.id, {
        worktreeId: w.id,
        worktreeSelector: w.selector,
        repoName: w.repoName,
        worktreeName: w.name,
        branch: w.branch,
        worktreePath: w.path,
        sessions: [],
        expanded: true
      });
    }

    for (let i = 0; i < repos.length; i++) {
      const r = repos[i];
      if (coveredRepoIds.has(r.id) || (r.path.length > 0 && coveredPaths.has(r.path))) {
        continue;
      }
      const key = `repo:${r.id}`;
      if (!groupMap.has(key)) {
        groupMap.set(key, {
          worktreeId: key,
          worktreeSelector: r.path.length > 0 ? r.path : `id:${r.id}`,
          repoName: r.name,
          worktreeName: r.name,
          branch: '',
          worktreePath: r.path,
          sessions: [],
          expanded: true
        });
      }
    }

    for (let i = 0; i < sessions.length; i++) {
      const sess = sessions[i];
      let grp = groupMap.get(sess.worktreeId);
      if (!grp) {
        grp = {
          worktreeId: sess.worktreeId || 'default',
          worktreeSelector: sess.worktreeSelector || sess.worktreeId,
          repoName: sess.repoName || '工作区',
          worktreeName: sess.worktreeName || '默认',
          branch: '',
          worktreePath: sess.worktreePath,
          sessions: [],
          expanded: true
        };
        groupMap.set(grp.worktreeId, grp);
      }
      grp.sessions.push(sess);
    }

    const groups: NativeWorkspaceGroup[] = [];
    groupMap.forEach((g: NativeWorkspaceGroup) => {
      g.sessions.sort((a: NativeSessionSummary, b: NativeSessionSummary) => b.updatedAt - a.updatedAt);
      groups.push(g);
    });
    // Sort groups: those with sessions first, then by latest activity
    groups.sort((a: NativeWorkspaceGroup, b: NativeWorkspaceGroup) => {
      if (a.sessions.length > 0 && b.sessions.length === 0) {
        return -1;
      }
      if (a.sessions.length === 0 && b.sessions.length > 0) {
        return 1;
      }
      const aTs = a.sessions.length > 0 ? a.sessions[0].updatedAt : 0;
      const bTs = b.sessions.length > 0 ? b.sessions[0].updatedAt : 0;
      return bTs - aTs;
    });

    sessions.sort((a: NativeSessionSummary, b: NativeSessionSummary) => b.updatedAt - a.updatedAt);

    const agentCatalog = OrcaNativeService.parseHostAgentCatalog(agentsResp, settingsResp, detectedResp, sessions);

    return {
      repos,
      worktrees,
      groups,
      sessions,
      hostAgents: agentCatalog.agents,
      defaultAgentId: agentCatalog.defaultAgentId
    };
  }

  /**
   * Subscribes to live structured agent session status summaries.
   */
  static subscribeAgentSessionStatus(rpc: OrcaRpcClient, callbacks: AgentStatusCallbacks): string {
    const subId = `hm_status_${Date.now().toString(36)}`;
    const parseSummary = (obj: Object): AgentStatusUpdate | null => {
      const r = asRecord(obj);
      if (!r) {
        return null;
      }
      const sid = getStr(r, 'sessionId');
      if (sid.length === 0) {
        return null;
      }
      const preview = getStr(r, 'lastAssistantMessage') || getStr(r, 'latestPrompt');
      const title = getStr(r, 'conversationName') || getStr(r, 'latestPrompt');
      const activityTs = Math.max(
        getNum(r, 'updatedAt', 0),
        getNum(r, 'turnCompletedAt', 0),
        getNum(r, 'turnEndedAt', 0),
        getNum(r, 'statusStartedAt', 0)
      );
      const awaitsApproval = asRecord(r['awaitsApproval']);
      const awaitsQuestion = asRecord(r['awaitsQuestion']);
      const awaitsBlockingQ = asRecord(r['awaitsBlockingQuestion']);
      let attentionReason = '';
      let attentionKey = '';
      if (awaitsApproval) {
        const tool = getStr(awaitsApproval, 'tool') || getStr(awaitsApproval, 'toolName');
        const inp = getStr(awaitsApproval, 'input');
        attentionReason = tool.length > 0 ? `等待审批：${tool}` : '等待你的操作审批';
        attentionKey = `approval:${tool}:${inp.slice(0, 64)}`;
      } else if (awaitsQuestion) {
        const qText = getStr(awaitsQuestion, 'text');
        const qItemId = getStr(awaitsQuestion, 'itemId');
        attentionReason = qText.length > 0 ? `提问：${qText}` : 'Agent 正在等待你的回答';
        attentionKey = `question:${qItemId || qText.slice(0, 64)}`;
      } else if (awaitsBlockingQ) {
        const bText = getStr(awaitsBlockingQ, 'text');
        attentionReason = bText.length > 0 ? `需要确认：${bText}` : 'Agent 正在等待你的确认';
        attentionKey = `blocking:${bText.slice(0, 64)}`;
      }
      return {
        sessionId: sid,
        workspaceId: getStr(r, 'workspaceId'),
        agent: getStr(r, 'agent', 'Agent'),
        status: mapProjectedStatus(getStr(r, 'status', 'idle')),
        title,
        preview,
        updatedAt: activityTs,
        attentionReason,
        attentionKey,
        turnOutcome: getStr(r, 'turnOutcome')
      };
    };

    rpc.subscribe(subId, 'agentSession.subscribeStatus', undefined, {
      onEvent: (payload: Object) => {
        const rec = asRecord(payload);
        if (!rec) {
          return;
        }
        const type = getStr(rec, 'type');
        if (type === 'snapshot') {
          const rawList = getArr(rec, 'sessions');
          const out: AgentStatusUpdate[] = [];
          for (let i = 0; i < rawList.length; i++) {
            const u = parseSummary(rawList[i]);
            if (u) {
              out.push(u);
            }
          }
          callbacks.onSnapshot(out);
          if (callbacks.onConversationNames) {
            const rawNames = getArr(rec, 'conversationNames');
            if (rawNames.length > 0) {
              const nameMap: Map<string, string> = new Map();
              for (let i = 0; i < rawNames.length; i++) {
                const nRec = asRecord(rawNames[i]);
                if (nRec) {
                  const sid = getStr(nRec, 'sessionId');
                  const nm = getStr(nRec, 'name') || getStr(nRec, 'conversationName');
                  if (sid.length > 0 && nm.length > 0) {
                    nameMap.set(sid, nm);
                  }
                }
              }
              if (nameMap.size > 0) {
                callbacks.onConversationNames(nameMap);
              }
            }
          }
        } else if (type === 'status' && rec['session']) {
          const u = parseSummary(rec['session']);
          if (u) {
            callbacks.onStatus(u);
          }
        } else if ((type === 'conversation-name' || type === 'conversationName') && callbacks.onConversationNames) {
          const sid = getStr(rec, 'sessionId');
          const nm = getStr(rec, 'name') || getStr(rec, 'conversationName');
          if (sid.length > 0 && nm.length > 0) {
            const nameMap: Map<string, string> = new Map();
            nameMap.set(sid, nm);
            callbacks.onConversationNames(nameMap);
          }
        } else if (type === 'removed') {
          const ids = getArr(rec, 'sessionIds');
          const strIds: string[] = [];
          for (let i = 0; i < ids.length; i++) {
            if (typeof ids[i] === 'string') {
              strIds.push(ids[i] as string);
            }
          }
          if (strIds.length > 0) {
            callbacks.onRemoved(strIds);
          }
        }
      },
      onEnd: () => {},
      onError: (err: RpcErrorPayload) => {
        hilog.warn(0xFF00, 'OrcaNative', 'subscribeStatus error: %{public}s', err.message);
      }
    });
    return subId;
  }

  /**
   * Subscribes to live workspace session tab additions, renames, and closures (`session.tabs.subscribeAll`).
   */
  static subscribeAllSessionTabs(rpc: OrcaRpcClient, onTabsChanged: () => void): string {
    const subId = `hm_tabs_${Date.now().toString(36)}`;
    rpc.subscribe(subId, 'session.tabs.subscribeAll', undefined, {
      onEvent: (_payload: Object) => {
        onTabsChanged();
      },
      onEnd: () => {},
      onError: (err: RpcErrorPayload) => {
        hilog.warn(0xFF00, 'OrcaNative', 'session.tabs.subscribeAll error: %{public}s', err.message);
      }
    });
    return subId;
  }

  /**
   * Subscribes to Orca's mobile notification stream (`notifications.subscribe`).
   */
  static subscribeNotifications(
    rpc: OrcaRpcClient,
    onNotification: (evt: OrcaRemoteNotificationEvent) => void
  ): string {
    const subId = `hm_notify_${Date.now().toString(36)}`;
    const params: Record<string, Object> = {
      'includeDesktopSuppressed': true
    };
    rpc.subscribe(subId, 'notifications.subscribe', params, {
      onEvent: (payload: Object) => {
        const rec = asRecord(payload);
        if (!rec) {
          return;
        }
        const evtType = getStr(rec, 'type');
        if (evtType === 'ready' || evtType === 'end') {
          return;
        }
        const nRec = asRecord(rec['notification']) ?? rec;
        const title = getStr(nRec, 'title');
        const body = getStr(nRec, 'body');
        if (title.length === 0 && body.length === 0) {
          return;
        }
        const notifId = getStr(nRec, 'notificationId') || getStr(nRec, 'id') ||
          `${getStr(nRec, 'notificationEpoch')}_${getNum(nRec, 'notificationSeq', 0)}`;
        const targetRec = asRecord(nRec['target']) ?? asRecord(nRec['route']) ?? asRecord(nRec['context']) ?? asRecord(nRec['data']);
        const structuredOrigin = asRecord(nRec['structuredOrigin']);
        const rawPaneKey = getStr(nRec, 'paneKey') || getStr(targetRec, 'paneKey');
        const rawTabId = getStr(nRec, 'tabId') || getStr(targetRec, 'tabId');
        let resolvedSessionId =
          getStr(nRec, 'sessionId') ||
          getStr(nRec, 'agentSessionId') ||
          getStr(targetRec, 'sessionId') ||
          getStr(targetRec, 'agentSessionId') ||
          getStr(structuredOrigin, 'sessionId');
        if (resolvedSessionId.length === 0 && rawPaneKey.startsWith('agent-session:')) {
          resolvedSessionId = rawPaneKey.slice('agent-session:'.length);
        }
        if (resolvedSessionId.length === 0 && rawTabId.startsWith('agent-session:')) {
          resolvedSessionId = rawTabId.slice('agent-session:'.length);
        }
        const resolvedTerminalHandle =
          getStr(nRec, 'terminalHandle') ||
          getStr(nRec, 'terminalId') ||
          getStr(targetRec, 'terminalHandle') ||
          getStr(targetRec, 'terminalId');
        const resolvedWorktreeId =
          getStr(nRec, 'worktreeId') ||
          getStr(nRec, 'workspaceId') ||
          getStr(targetRec, 'worktreeId') ||
          getStr(targetRec, 'workspaceId');
        hilog.info(
          0xFF00,
          'OrcaNotify',
          'Remote notification event: source=%{public}s state=%{public}s session=%{public}s term=%{public}s pane=%{public}s wt=%{public}s title=%{public}s',
          getStr(nRec, 'source'),
          getStr(nRec, 'agentState'),
          resolvedSessionId,
          resolvedTerminalHandle,
          rawPaneKey,
          resolvedWorktreeId,
          title
        );
        onNotification({
          notificationId: notifId,
          source: getStr(nRec, 'source'),
          agentState: getStr(nRec, 'agentState'),
          title,
          body,
          sessionId: resolvedSessionId,
          terminalHandle: resolvedTerminalHandle,
          tabId: rawTabId,
          paneKey: rawPaneKey,
          worktreeId: resolvedWorktreeId
        });
      },
      onEnd: () => {},
      onError: (err: RpcErrorPayload) => {
        hilog.warn(0xFF00, 'OrcaNative', 'notifications.subscribe error: %{public}s', err.message);
      }
    });
    return subId;
  }

  /**
   * Renames an agent-chat session (`agentSession.rename`) or terminal session (`terminal.rename`).
   */
  static async renameSession(rpc: OrcaRpcClient, session: NativeSessionSummary, newName: string): Promise<void> {
    const trimmed = newName.trim();
    if (trimmed.length === 0) {
      throw new Error('会话名称不能为空');
    }
    if (session.kind === 'agent-chat' && session.sessionId.length > 0) {
      const resp = await rpc.sendRequest('agentSession.rename', {
        'sessionId': session.sessionId,
        'name': trimmed
      } as Record<string, Object>, 15000);
      if (!resp.ok) {
        throw new Error(resp.error ? resp.error.message : '重命名对话失败');
      }
      return;
    }
    if (session.terminalHandle.length > 0) {
      const resp = await rpc.sendRequest('terminal.rename', {
        'terminal': session.terminalHandle,
        'title': trimmed
      } as Record<string, Object>, 15000);
      if (!resp.ok) {
        throw new Error(resp.error ? resp.error.message : '重命名终端失败');
      }
      return;
    }
    throw new Error('该会话缺少有效的标识，无法重命名');
  }

  /**
   * Closes a session tab (`session.tabs.close`) or terminal (`terminal.close`).
   */
  static async closeSessionTab(rpc: OrcaRpcClient, session: NativeSessionSummary): Promise<void> {
    if (session.worktreeSelector.length > 0 && session.tabId.length > 0) {
      const params: Record<string, Object> = {
        'worktree': session.worktreeSelector,
        'tabId': session.tabId,
        'reason': 'user'
      };
      if (session.terminalHandle.length > 0) {
        params['terminal'] = session.terminalHandle;
      }
      const resp = await rpc.sendRequest('session.tabs.close', params, 15000);
      if (resp.ok) {
        return;
      }
      // If tab close failed on a terminal, fall back to terminal.close
      if (session.terminalHandle.length === 0) {
        throw new Error(resp.error ? resp.error.message : '关闭会话标签失败');
      }
    }
    if (session.terminalHandle.length > 0) {
      const resp = await rpc.sendRequest('terminal.close', {
        'terminal': session.terminalHandle
      } as Record<string, Object>, 15000);
      if (!resp.ok) {
        throw new Error(resp.error ? resp.error.message : '关闭终端失败');
      }
      return;
    }
    throw new Error('该会话缺少标签页标识，无法关闭');
  }

  /**
   * Permanently deletes a structured agent-chat session (`agentSession.delete`),
   * closing its open tab first when applicable.
   */
  static async deleteAgentSession(rpc: OrcaRpcClient, session: NativeSessionSummary): Promise<void> {
    if (session.sessionId.length === 0) {
      throw new Error('仅原生对话支持删除会话记录');
    }
    if (session.worktreeSelector.length > 0 && session.tabId.length > 0) {
      await rpc.sendRequest('session.tabs.close', {
        'worktree': session.worktreeSelector,
        'tabId': session.tabId,
        'reason': 'user'
      } as Record<string, Object>, 10000).catch((): RpcResponse => ({ id: '', ok: false }));
    }
    const resp = await rpc.sendRequest('agentSession.delete', {
      'sessionId': session.sessionId
    } as Record<string, Object>, 15000);
    if (!resp.ok) {
      throw new Error(resp.error ? resp.error.message : '删除会话失败');
    }
  }

  /**
   * Marks one or more sessions as read or unread (`agentActivity.setRead`).
   */
  static async setSessionsRead(
    rpc: OrcaRpcClient,
    paneKeys: string[],
    read: boolean,
    upToTimestamp?: number
  ): Promise<boolean> {
    const validKeys: string[] = [];
    for (let i = 0; i < paneKeys.length; i++) {
      const k = paneKeys[i].trim();
      if (k.length > 0 && !validKeys.includes(k)) {
        validKeys.push(k);
      }
    }
    if (validKeys.length === 0) {
      return true;
    }
    const params: Record<string, Object> = {
      'paneKeys': validKeys as Object,
      'read': read
    };
    if (read && upToTimestamp !== undefined && upToTimestamp > 0) {
      params['upToTimestamp'] = upToTimestamp;
    }
    const resp = await rpc.sendRequest('agentActivity.setRead', params, 10000);
    return resp.ok;
  }

  /**
   * Queries the host's default parent directory for creating/cloning projects (`repo.defaultCreateParent`).
   */
  static async getDefaultCreateParent(rpc: OrcaRpcClient): Promise<string> {
    const resp = await rpc.sendRequest('repo.defaultCreateParent', null, 10000);
    if (!resp.ok || !resp.result) {
      return '';
    }
    const rec = asRecord(resp.result);
    return getStr(rec, 'parentPath');
  }

  /**
   * Browses a directory on the remote host (`files.browseServerDir`) for project selection.
   */
  static async browseServerDir(rpc: OrcaRpcClient, path: string): Promise<ServerDirBrowseResult> {
    const params: Record<string, Object> = {
      'path': path,
      'markGitRepos': true
    };
    const resp = await rpc.sendRequest('files.browseServerDir', params, 15000);
    if (!resp.ok || !resp.result) {
      throw new Error(resp.error ? resp.error.message : '读取主机目录失败');
    }
    const rec = asRecord(resp.result);
    const resolvedPath = getStr(rec, 'resolvedPath', path);
    const pathFlavor = getStr(rec, 'pathFlavor', 'posix');
    const isGitRepo = getBool(rec, 'isGitRepo', false);
    const rawEntries = getArr(rec, 'entries');
    const entries: ServerDirEntry[] = [];
    for (let i = 0; i < rawEntries.length; i++) {
      const item = asRecord(rawEntries[i]);
      if (!item) {
        continue;
      }
      const name = getStr(item, 'name');
      const isDir = getBool(item, 'isDirectory', false);
      if (name.length === 0 || !isDir) {
        continue;
      }
      entries.push({
        name,
        isDirectory: isDir,
        isSymlink: getBool(item, 'isSymlink', false),
        isGitRepo: getBool(item, 'isGitRepo', false)
      });
    }
    return {
      resolvedPath,
      entries,
      isGitRepo,
      pathFlavor
    };
  }

  private static parseAddedRepoResult(result: Object | undefined, fallbackPath: string): AddedProjectResult {
    const rec = asRecord(result);
    const repoRec = asRecord(rec ? rec['repo'] : undefined) ?? rec;
    const p = getStr(repoRec, 'path', fallbackPath);
    const name =
      getStr(repoRec, 'displayName') ||
      getStr(repoRec, 'name') ||
      sanitizeUploadFileName(p) ||
      '新项目';
    return {
      id: getStr(repoRec, 'id', p),
      name,
      path: p,
      kind: getStr(repoRec, 'kind', 'git')
    };
  }

  /**
   * Adds an existing folder or Git repository on the host (`repo.add`).
   */
  static async addExistingProject(
    rpc: OrcaRpcClient,
    path: string,
    displayName?: string
  ): Promise<AddedProjectResult> {
    const trimmedPath = path.trim();
    if (trimmedPath.length === 0) {
      throw new Error('请填写或选择主机目录路径');
    }
    const params: Record<string, Object> = {
      'path': trimmedPath
    };
    const trimmedName = displayName ? displayName.trim() : '';
    if (trimmedName.length > 0) {
      params['displayName'] = trimmedName;
    }
    const resp = await rpc.sendRequest('repo.add', params, 25000);
    if (!resp.ok) {
      throw new Error(resp.error ? resp.error.message : '添加项目失败');
    }
    return OrcaNativeService.parseAddedRepoResult(resp.result, trimmedPath);
  }

  /**
   * Creates a new project folder or Git repository on the host (`repo.create`).
   */
  static async createNewProject(
    rpc: OrcaRpcClient,
    parentPath: string,
    name: string,
    kind: 'git' | 'folder'
  ): Promise<AddedProjectResult> {
    const trimmedParent = parentPath.trim();
    const trimmedName = name.trim();
    if (trimmedParent.length === 0) {
      throw new Error('请填写或选择父目录路径');
    }
    if (trimmedName.length === 0) {
      throw new Error('请输入项目名称');
    }
    const params: Record<string, Object> = {
      'parentPath': trimmedParent,
      'name': trimmedName,
      'kind': kind
    };
    const resp = await rpc.sendRequest('repo.create', params, 25000);
    if (!resp.ok) {
      throw new Error(resp.error ? resp.error.message : '创建项目失败');
    }
    return OrcaNativeService.parseAddedRepoResult(resp.result, `${trimmedParent}/${trimmedName}`);
  }

  /**
   * Clones a Git repository onto the host and adds it to Orca (`repo.clone`).
   */
  static async cloneGitProject(
    rpc: OrcaRpcClient,
    url: string,
    destination: string,
    folderName?: string
  ): Promise<AddedProjectResult> {
    const trimmedUrl = url.trim();
    const trimmedDest = destination.trim();
    if (trimmedUrl.length === 0) {
      throw new Error('请输入 Git 仓库地址');
    }
    if (trimmedDest.length === 0) {
      throw new Error('请填写或选择保存目录');
    }
    const params: Record<string, Object> = {
      'url': trimmedUrl,
      'destination': trimmedDest
    };
    const trimmedFolder = folderName ? folderName.trim() : '';
    if (trimmedFolder.length > 0) {
      params['folderName'] = trimmedFolder;
    }
    const resp = await rpc.sendRequest('repo.clone', params, 120000);
    if (!resp.ok) {
      throw new Error(resp.error ? resp.error.message : '克隆仓库失败');
    }
    return OrcaNativeService.parseAddedRepoResult(resp.result, trimmedDest);
  }

  /**
   * Creates a new structured agent chat session (`agentSession.create`).
   */
  static async createNewSession(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    agent: string
  ): Promise<CreatedSessionResult> {
    const sessionId = createClientUuid();
    const opId = createClientOperationId();
    const fields: Record<string, Object> = {
      'worktree': worktreeSelector,
      'agent': agent
    };
    const fp = computeAgentSessionFingerprint('agentSession.create', sessionId, fields);
    const envelope: Record<string, Object | null> = {
      'sessionId': sessionId,
      'clientOperationId': opId,
      'expectedRuntimeFence': null,
      'payloadFingerprint': fp
    };
    const resp = await rpc.sendRequest('agentSession.create', {
      'envelope': envelope as Object,
      'worktree': worktreeSelector,
      'agent': agent
    } as Record<string, Object>, 20000);

    if (!resp.ok) {
      throw new Error(resp.error ? resp.error.message : '创建对话失败');
    }

    const resRec = asRecord(resp.result);
    if (resRec && resRec['ok'] === false) {
      const refusal = asRecord(resRec['refusal']);
      const msg = getStr(refusal, 'message') || getStr(refusal, 'code') || '主机拒绝创建对话';
      throw new Error(msg);
    }

    const valRec = asRecord(resRec ? resRec['value'] : undefined) ?? resRec;
    const returnedId = getStr(valRec, 'sessionId') || sessionId;
    const tabId = getStr(valRec, 'tabId') || `agent-session:${returnedId}`;
    return {
      sessionId: returnedId,
      terminalHandle: '',
      tabId,
      kind: 'agent-chat'
    };
  }

  /**
   * Subscribes to a structured agent session stream (`agentSession.subscribe`).
   * Intentionally omits `textAppend`/`toolOutputAppend` delta capabilities so the host always
   * delivers complete reduced item states on every live batch.
   */
  static subscribeAgentSession(
    rpc: OrcaRpcClient,
    sessionId: string,
    callbacks: AgentSessionStreamCallbacks
  ): string {
    const subId = `hm_chat_${Date.now().toString(36)}`;
    const params: Record<string, Object> = {
      'sessionId': sessionId
    };

    rpc.subscribe(subId, 'agentSession.subscribe', params, {
      onEvent: (payload: Object) => {
        const rec = asRecord(payload);
        if (!rec) {
          return;
        }
        const convName = getStr(rec, 'conversationName');
        if (convName.length > 0 && callbacks.onConversationName) {
          callbacks.onConversationName(convName);
        }
        const type = getStr(rec, 'type');
        if (type === 'snapshot' || type === 'reset') {
          const pageRec = asRecord(rec['page']);
          if (pageRec) {
            const fence = getNum(rec, 'fence', 0);
            callbacks.onSnapshot(parseHistoryPage(pageRec, fence > 0 ? fence : undefined));
            publishSendReceipts(callbacks, pageRec);
            publishQueuedAnswers(callbacks, rec['queuedMessages'] === undefined ? pageRec : rec);
          }
        } else if (type === 'batch') {
          const batchRec = asRecord(rec['batch']);
          const rawItems = getArr(batchRec, 'items');
          const items: NativeChatItem[] = [];
          let isWorking: boolean | null = null;
          for (let i = 0; i < rawItems.length; i++) {
            const rowRec = asRecord(rawItems[i]);
            if (rowRec) {
              const bodyRec = asRecord(rowRec['body']);
              if (bodyRec && getStr(bodyRec, 'kind') === 'turn') {
                const st = getStr(bodyRec, 'state');
                isWorking = st === 'running' || st === 'working';
              }
            }
            const parsed = parseJournalRenderItem(rawItems[i]);
            if (parsed !== null) {
              items.push(parsed);
            }
          }
          const latestTurn = asRecord(rec['latestTurn']);
          if (latestTurn) {
            const turn = asRecord(latestTurn['turn']);
            if (turn) {
              const st = getStr(turn, 'state');
              isWorking = st === 'running' || st === 'working';
            }
          }
          const removedRaw = getArr(batchRec, 'removedItemIds');
          const removedIds: string[] = [];
          for (let i = 0; i < removedRaw.length; i++) {
            if (typeof removedRaw[i] === 'string') {
              removedIds.push(removedRaw[i] as string);
            }
          }
          const fenceVal = getNum(rec, 'fence', 0);
          const cursor = parseCursor(batchRec ? batchRec['cursor'] : undefined);
          callbacks.onBatch(items, removedIds, fenceVal > 0 ? fenceVal : null, cursor, isWorking);
          publishSendReceipts(callbacks, batchRec);
          publishQueuedAnswers(callbacks, rec);
        } else if (type === 'end') {
          callbacks.onEnd('ended');
        }
      },
      onEnd: (reason: string) => {
        callbacks.onEnd(reason);
      },
      onError: (err: RpcErrorPayload) => {
        callbacks.onError(err.message);
      }
    });
    return subId;
  }

  /**
   * Loads an older page of structured agent session history.
   */
  static async loadOlderAgentHistory(
    rpc: OrcaRpcClient,
    sessionId: string,
    beforeCursor: AgentSessionCursor,
    limit: number = 40
  ): Promise<AgentSessionSnapshotResult | null> {
    const resp = await rpc.sendRequest('agentSession.history', {
      'sessionId': sessionId,
      'direction': 'before',
      'cursor': {
        'epoch': beforeCursor.epoch,
        'sequence': beforeCursor.sequence
      } as Record<string, Object>,
      'limit': limit
    } as Record<string, Object>, 20000);

    if (!resp.ok || !resp.result) {
      return null;
    }
    const resRec = asRecord(resp.result);
    const pageRec = asRecord(resRec ? resRec['page'] : undefined);
    if (!pageRec) {
      return null;
    }
    return parseHistoryPage(pageRec);
  }

  /**
   * Sends a user message (text + uploaded images + uploaded file references) to a structured agent session.
   * Optionally supplies `targetSelection` for Orca's native mid-conversation Agent switching (`harness-switched`).
   */
  static async sendAgentMessage(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    text: string,
    uploadedFiles: UploadedFileResult[],
    targetSelection?: AgentTargetSelection,
    operationId?: string
  ): Promise<SendAgentResult> {
    const blocks: Array<Record<string, Object>> = [];
    const fileLines: string[] = [];
    const imageRefs: Array<Record<string, Object>> = [];

    for (let i = 0; i < uploadedFiles.length; i++) {
      const f = uploadedFiles[i];
      if (f.isImage || isImageFileName(f.name)) {
        imageRefs.push({
          'type': 'image-ref',
          'path': f.hostPath
        });
      } else {
        fileLines.push(`[附件: ${f.name}] ${f.hostPath}`);
      }
    }

    let finalText = text.trimEnd();
    if (fileLines.length > 0) {
      finalText = finalText.length > 0
        ? `${finalText}\n\n${fileLines.join('\n')}`
        : fileLines.join('\n');
    }

    if (finalText.length > 0) {
      blocks.push({
        'type': 'text',
        'text': finalText
      });
    }
    for (let i = 0; i < imageRefs.length; i++) {
      blocks.push(imageRefs[i]);
    }
    if (blocks.length === 0) {
      return { ok: false, fence: null, queued: false, errorMessage: '消息不能为空' };
    }

    const body: Record<string, Object> = {
      'kind': 'message',
      'role': 'user',
      'blocks': blocks as Object
    };

    const opId = operationId ?? createClientOperationId();
    const fields: Record<string, Object> = { 'body': body };
    let targetSelPayload: Record<string, Object> | null = null;
    if (targetSelection && targetSelection.agent.trim().length > 0) {
      targetSelPayload = {
        'agent': targetSelection.agent.trim()
      };
      const selOptions: Record<string, Object> = {};
      let hasSelOptions = false;
      if (targetSelection.modelId && targetSelection.modelId.trim().length > 0) {
        selOptions['model'] = targetSelection.modelId.trim();
        hasSelOptions = true;
      }
      if (targetSelection.effort && targetSelection.effort.trim().length > 0) {
        const effortKey = targetSelection.effortOptionKey && targetSelection.effortOptionKey.trim().length > 0
          ? targetSelection.effortOptionKey.trim()
          : 'effort';
        selOptions[effortKey] = targetSelection.effort.trim();
        hasSelOptions = true;
      }
      if (hasSelOptions) {
        targetSelPayload['options'] = selOptions as Object;
      }
      fields['targetSelection'] = targetSelPayload;
      if (targetSelection.queueIfActive) {
        fields['delivery'] = 'queue-if-active';
      }
    }
    const fp = computeAgentSessionFingerprint('agentSession.send', sessionId, fields);

    const payload: Record<string, Object> = {
      'envelope': {
        'sessionId': sessionId,
        'clientOperationId': opId,
        'expectedRuntimeFence': fence > 0 ? fence : 1,
        'payloadFingerprint': fp
      } as Record<string, Object>,
      'body': body
    };
    if (targetSelPayload !== null) {
      payload['targetSelection'] = targetSelPayload;
      if (targetSelection && targetSelection.queueIfActive) {
        payload['delivery'] = 'queue-if-active';
      }
    }

    const resp = await rpc.sendRequest('agentSession.send', payload, 30000);
    if (!resp.ok) {
      return {
        ok: false,
        fence: null,
        queued: false,
        errorMessage: resp.error ? resp.error.message : '发送失败'
      };
    }

    const resRec = asRecord(resp.result);
    if (resRec && resRec['ok'] === false) {
      const refusal = asRecord(resRec['refusal']);
      const refusalFence = getNum(refusal, 'currentFence', getNum(refusal, 'fence', 0));
      const msg = getStr(refusal, 'message') || getStr(refusal, 'code', '请求被主机拒绝');
      return {
        ok: false,
        fence: refusalFence > 0 ? refusalFence : null,
        queued: false,
        errorMessage: msg
      };
    }

    const newFence = getNum(resRec, 'fence', 0);
    const valRec = asRecord(resRec ? resRec['value'] : undefined);
    const isQueued = valRec !== null && valRec['queued'] !== undefined;
    const queue = asRecord(valRec ? valRec['queued'] : undefined);
    const queueState = getStr(queue, 'state');
    const receipt = isQueued
      ? { operationId: opId, state: queueState === 'withdrawn' || queueState === 'returned' ? 'rejected' : 'pending' } as AgentSendReceipt
      : parseSendReceipt(asRecord(valRec ? valRec['submission'] : undefined));
    return {
      ok: true,
      fence: newFence > 0 ? newFence : null,
      queued: isQueued,
      errorMessage: '',
      receipt
    };
  }

  /**
   * Cancels the currently running turn in a structured agent session.
   */
  static async cancelAgentTurn(rpc: OrcaRpcClient, sessionId: string, fence: number): Promise<boolean> {
    const opId = createClientOperationId();
    const fp = computeAgentSessionFingerprint('agentSession.cancel', sessionId, {});
    const resp = await rpc.sendRequest('agentSession.cancel', {
      'envelope': {
        'sessionId': sessionId,
        'clientOperationId': opId,
        'expectedRuntimeFence': fence > 0 ? fence : 1,
        'payloadFingerprint': fp
      } as Record<string, Object>
    } as Record<string, Object>, 15000);
    return resp.ok;
  }

  private static parsePromptMutationResult(resp: RpcResponse): PromptResponseResult {
    if (!resp.ok) {
      return {
        ok: false,
        fence: null,
        errorMessage: resp.error ? resp.error.message : '请求失败'
      };
    }
    const resRec = asRecord(resp.result);
    if (resRec && resRec['ok'] === false) {
      const refusal = asRecord(resRec['refusal']);
      const refusalFence = getNum(refusal, 'currentFence', getNum(refusal, 'fence', 0));
      const msg = getStr(refusal, 'message') || getStr(refusal, 'code', '请求被主机拒绝');
      return {
        ok: false,
        fence: refusalFence > 0 ? refusalFence : null,
        errorMessage: msg
      };
    }
    const newFence = getNum(resRec, 'fence', 0);
    return {
      ok: true,
      fence: newFence > 0 ? newFence : null,
      errorMessage: ''
    };
  }

  private static encodeQuestionAnswersAsOptionId(
    answers: ChatQuestionAnswerInput[],
    hasQuestionsGroup: boolean
  ): string | null {
    if (hasQuestionsGroup) {
      const serialized = JSON.stringify(answers).replace(/%/g, '%25');
      return `question-group:${serialized}`;
    }
    if (answers.length !== 1) {
      return null;
    }
    const first = answers[0];
    if (first.optionIds.length > 0) {
      return first.optionIds[0];
    }
    if (first.other !== undefined) {
      return `${encodeURIComponent(first.questionId)}:${encodeURIComponent(first.other)}`;
    }
    return null;
  }

  /**
   * Responds to an approval prompt inside a structured agent session.
   * Uses Orca's exact fingerprint method `agentSession.respondTo:approval`.
   */
  static async respondToApproval(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    itemId: string,
    expectedRevision: number,
    optionId: string
  ): Promise<PromptResponseResult> {
    const opId = createClientOperationId();
    const fields: Record<string, Object> = {
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'optionId': optionId
    };
    const fp = computeAgentSessionFingerprint('agentSession.respondTo:approval', sessionId, fields);
    const resp = await rpc.sendRequest('agentSession.respondToApproval', {
      'envelope': {
        'sessionId': sessionId,
        'clientOperationId': opId,
        'expectedRuntimeFence': fence > 0 ? fence : 1,
        'payloadFingerprint': fp
      } as Record<string, Object>,
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'optionId': optionId
    } as Record<string, Object>, 15000);
    return OrcaNativeService.parsePromptMutationResult(resp);
  }

  /**
   * Responds to a single-question or multi-question prompt inside a structured agent session.
   * Uses Orca's exact fingerprint method `agentSession.respondTo:question` and structured `answers`,
   * with automatic fallback to legacy `optionId` encoding for older Orca hosts.
   */
  static async respondToQuestion(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    itemId: string,
    expectedRevision: number,
    answers: ChatQuestionAnswerInput[],
    hasQuestionsGroup: boolean
  ): Promise<PromptResponseResult> {
    const normalizedAnswers: Record<string, Object>[] = [];
    for (let i = 0; i < answers.length; i++) {
      const a = answers[i];
      const rec: Record<string, Object> = {
        'questionId': a.questionId,
        'optionIds': a.optionIds as Object
      };
      if (a.other !== undefined) {
        rec['other'] = a.other;
      }
      normalizedAnswers.push(rec);
    }

    const opId = createClientOperationId();
    const fields: Record<string, Object> = {
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'answers': normalizedAnswers as Object
    };
    const fp = computeAgentSessionFingerprint('agentSession.respondTo:question', sessionId, fields);
    const resp = await rpc.sendRequest('agentSession.respondToQuestion', {
      'envelope': {
        'sessionId': sessionId,
        'clientOperationId': opId,
        'expectedRuntimeFence': fence > 0 ? fence : 1,
        'payloadFingerprint': fp
      } as Record<string, Object>,
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'answers': normalizedAnswers as Object
    } as Record<string, Object>, 15000);

    // Fallback for older hosts that only accept `optionId` instead of `answers`
    if (
      !resp.ok &&
      resp.error &&
      (resp.error.code === '-32602' || resp.error.code === 'INVALID_PARAMS' || resp.error.message.includes('optionId'))
    ) {
      const encodedOpt = OrcaNativeService.encodeQuestionAnswersAsOptionId(answers, hasQuestionsGroup);
      if (encodedOpt !== null) {
        const legacyOpId = createClientOperationId();
        const legacyFields: Record<string, Object> = {
          'itemId': itemId,
          'expectedRevision': expectedRevision,
          'optionId': encodedOpt
        };
        const legacyFp = computeAgentSessionFingerprint('agentSession.respondTo:question', sessionId, legacyFields);
        const legacyResp = await rpc.sendRequest('agentSession.respondToQuestion', {
          'envelope': {
            'sessionId': sessionId,
            'clientOperationId': legacyOpId,
            'expectedRuntimeFence': fence > 0 ? fence : 1,
            'payloadFingerprint': legacyFp
          } as Record<string, Object>,
          'itemId': itemId,
          'expectedRevision': expectedRevision,
          'optionId': encodedOpt
        } as Record<string, Object>, 15000);
        return OrcaNativeService.parsePromptMutationResult(legacyResp);
      }
    }

    return OrcaNativeService.parsePromptMutationResult(resp);
  }

  static formatEffortShortLabel(value: string, fallbackLabel: string = ''): string {
    const cleanFallback = fallbackLabel.trim();
    if (cleanFallback.length > 0) {
      return cleanFallback;
    }
    const trimmed = value.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const lower = trimmed.toLowerCase();
    if (lower === 'minimal' || lower === 'min') {
      return 'Minimal';
    }
    if (lower === 'low') {
      return 'Low';
    }
    if (lower === 'medium' || lower === 'med') {
      return 'Medium';
    }
    if (lower === 'high') {
      return 'High';
    }
    if (lower === 'xhigh' || lower === 'extra_high' || lower === 'extra-high' || lower === 'very_high') {
      return 'XHigh';
    }
    if (lower === 'max' || lower === 'maximum') {
      return 'Max';
    }
    if (lower === 'ultra') {
      return 'Ultra';
    }
    if (lower === 'default') {
      return 'Default';
    }
    if (lower === 'auto') {
      return 'Auto';
    }
    if (lower === 'off') {
      return 'Off';
    }
    if (lower === 'none') {
      return 'None';
    }
    return trimmed;
  }

  private static isEffortDescriptorKey(rawKey: string): boolean {
    const norm = rawKey.trim().toLowerCase();
    return norm === 'effort' ||
      norm === 'reasoning' ||
      norm === 'reasoningeffort' ||
      norm === 'reasoning_effort' ||
      norm === 'thought_level' ||
      norm === 'thoughtlevel' ||
      norm === 'thinking' ||
      norm === 'thinkinglevel' ||
      norm === 'thinking_level' ||
      norm === 'model_reasoning_effort';
  }

  private static parseEffortChoices(rawChoices: Object[]): AgentEffortOption[] {
    const out: AgentEffortOption[] = [];
    const seen: Set<string> = new Set();
    for (let i = 0; i < rawChoices.length; i++) {
      const item = rawChoices[i];
      if (typeof item === 'string') {
        const val = (item as string).trim();
        if (val.length === 0 || seen.has(val)) {
          continue;
        }
        seen.add(val);
        out.push({
          value: val,
          label: OrcaNativeService.formatEffortShortLabel(val),
          detail: '',
          isDefault: false
        });
        continue;
      }
      const rec = asRecord(item);
      if (!rec) {
        continue;
      }
      const val = getStr(rec, 'value') || getStr(rec, 'id') || getStr(rec, 'effort') || getStr(rec, 'level');
      if (val.length === 0 || seen.has(val)) {
        continue;
      }
      seen.add(val);
      const rawLabel = getStr(rec, 'label') || getStr(rec, 'name') || getStr(rec, 'displayName');
      const detail = getStr(rec, 'description') || getStr(rec, 'detail');
      const isDefault = getBool(rec, 'isDefault', getBool(rec, 'default', false));
      out.push({
        value: val,
        label: OrcaNativeService.formatEffortShortLabel(val, rawLabel),
        detail,
        isDefault
      });
    }
    return out;
  }

  private static extractEffortFromDescriptorList(descriptors: Object[]): ParsedEffortCatalog | null {
    for (let i = 0; i < descriptors.length; i++) {
      const dRec = asRecord(descriptors[i]);
      if (!dRec) {
        continue;
      }
      const key = getStr(dRec, 'key') || getStr(dRec, 'id') || getStr(dRec, 'name');
      const category = getStr(dRec, 'category');
      if (!OrcaNativeService.isEffortDescriptorKey(key) && !OrcaNativeService.isEffortDescriptorKey(category)) {
        continue;
      }
      const kindRec = asRecord(dRec['kind']);
      let rawChoices = getArr(kindRec, 'choices');
      if (rawChoices.length === 0) {
        rawChoices = getArr(dRec, 'choices');
      }
      if (rawChoices.length === 0) {
        rawChoices = getArr(dRec, 'options');
      }
      if (rawChoices.length === 0) {
        rawChoices = getArr(dRec, 'values');
      }
      if (rawChoices.length === 0) {
        rawChoices = getArr(dRec, 'allowedValues');
      }
      const efforts = OrcaNativeService.parseEffortChoices(rawChoices);
      const defaultEffort = getStr(dRec, 'defaultValue') || getStr(dRec, 'default') || getStr(kindRec, 'defaultValue');
      const currentEffort = getStr(dRec, 'currentValue') || getStr(dRec, 'value');
      const byModel: Map<string, AgentEffortOption[]> = new Map();
      const mapRec = asRecord(dRec['choicesByModel']) ?? asRecord(dRec['byModel']) ?? asRecord(kindRec ? kindRec['choicesByModel'] : undefined);
      if (mapRec) {
        const modelKeys = Object.keys(mapRec);
        for (let j = 0; j < modelKeys.length; j++) {
          const mk = modelKeys[j];
          const valObj = mapRec[mk];
          if (Array.isArray(valObj)) {
            byModel.set(mk, OrcaNativeService.parseEffortChoices(valObj as Object[]));
          }
        }
      }
      return {
        optionKey: key.length > 0 ? key : 'effort',
        efforts,
        currentEffort,
        defaultEffort,
        byModel
      };
    }
    return null;
  }

  private static extractEffortCatalog(rec: Record<string, Object> | null): ParsedEffortCatalog {
    const empty: ParsedEffortCatalog = {
      optionKey: 'effort',
      efforts: [],
      currentEffort: '',
      defaultEffort: '',
      byModel: new Map()
    };
    if (!rec) {
      return empty;
    }

    const descriptorKeys = ['options', 'descriptors', 'configOptions', 'availableOptions'];
    for (let i = 0; i < descriptorKeys.length; i++) {
      const arr = getArr(rec, descriptorKeys[i]);
      if (arr.length > 0) {
        const parsed = OrcaNativeService.extractEffortFromDescriptorList(arr);
        if (parsed !== null) {
          return parsed;
        }
      }
    }
    const schemaRec = asRecord(rec['schema']);
    if (schemaRec) {
      const schemaOpts = getArr(schemaRec, 'options');
      if (schemaOpts.length > 0) {
        const parsed = OrcaNativeService.extractEffortFromDescriptorList(schemaOpts);
        if (parsed !== null) {
          return parsed;
        }
      }
    }

    const directArrayKeys = [
      'efforts',
      'supportedReasoningEfforts',
      'reasoningEfforts',
      'thinkingLevels',
      'reasoningLevels',
      'thoughtLevels'
    ];
    let efforts: AgentEffortOption[] = [];
    for (let i = 0; i < directArrayKeys.length; i++) {
      const arr = getArr(rec, directArrayKeys[i]);
      if (arr.length > 0) {
        efforts = OrcaNativeService.parseEffortChoices(arr);
        break;
      }
    }
    const optionKey = getStr(rec, 'effortOptionKey') || 'effort';
    const defaultEffort = getStr(rec, 'defaultEffort') ||
      getStr(rec, 'defaultReasoningEffort') ||
      getStr(rec, 'defaultThinkingLevel');
    const currentEffort = getStr(rec, 'effort') ||
      getStr(rec, 'reasoningEffort') ||
      getStr(rec, 'reasoning_effort') ||
      getStr(rec, 'thought_level') ||
      getStr(rec, 'thinking');

    return {
      optionKey,
      efforts,
      currentEffort,
      defaultEffort,
      byModel: new Map()
    };
  }

  private static parseModelsArray(rawModels: Object[]): AgentModelOption[] {
    const out: AgentModelOption[] = [];
    const seen: Set<string> = new Set();
    const effortFieldKeys = [
      'efforts',
      'supportedReasoningEfforts',
      'reasoningEfforts',
      'thinkingLevels',
      'reasoningLevels',
      'thoughtLevels'
    ];
    for (let i = 0; i < rawModels.length; i++) {
      const mRec = asRecord(rawModels[i]);
      if (!mRec) {
        continue;
      }
      const id = getStr(mRec, 'id') || getStr(mRec, 'value') || getStr(mRec, 'model');
      if (id.length === 0 || seen.has(id)) {
        continue;
      }
      seen.add(id);
      const label = getStr(mRec, 'label') || getStr(mRec, 'name') || getStr(mRec, 'displayName') || id;
      const detail = getStr(mRec, 'description') || getStr(mRec, 'detail') || (label !== id ? id : '');
      const isDefault = getBool(mRec, 'isDefault', false);

      let hasEffortsMetadata = false;
      let modelEfforts: AgentEffortOption[] = [];
      let defaultEffort = getStr(mRec, 'defaultEffort') ||
        getStr(mRec, 'defaultReasoningEffort') ||
        getStr(mRec, 'defaultThinkingLevel');

      for (let k = 0; k < effortFieldKeys.length; k++) {
        const rawField = mRec[effortFieldKeys[k]];
        if (Array.isArray(rawField)) {
          hasEffortsMetadata = true;
          modelEfforts = OrcaNativeService.parseEffortChoices(rawField as Object[]);
          break;
        }
      }
      if (!hasEffortsMetadata) {
        const nestedDesc = OrcaNativeService.extractEffortFromDescriptorList(getArr(mRec, 'options')) ??
          OrcaNativeService.extractEffortFromDescriptorList(getArr(mRec, 'configOptions'));
        if (nestedDesc !== null) {
          hasEffortsMetadata = true;
          modelEfforts = nestedDesc.efforts;
          if (defaultEffort.length === 0) {
            defaultEffort = nestedDesc.defaultEffort;
          }
        }
      }

      out.push({
        id,
        label,
        detail,
        isDefault,
        hasEffortsMetadata,
        efforts: hasEffortsMetadata ? modelEfforts : undefined,
        defaultEffort: defaultEffort.length > 0 ? defaultEffort : undefined
      });
    }
    return out;
  }

  static resolveEffortsForModel(
    modelId: string,
    models: AgentModelOption[],
    sessionEfforts: AgentEffortOption[],
    snapshotModelId: string = ''
  ): AgentEffortOption[] {
    const model = models.find((m: AgentModelOption) => m.id === modelId);
    if (model && model.hasEffortsMetadata === true) {
      return model.efforts ?? [];
    }
    if (sessionEfforts.length === 0) {
      return [];
    }
    const anyModelHasMetadata = models.some((m: AgentModelOption) => m.hasEffortsMetadata === true);
    if (!anyModelHasMetadata || snapshotModelId.length === 0 || modelId === snapshotModelId) {
      return sessionEfforts;
    }
    return [];
  }

  static resolveEffectiveEffort(
    model: AgentModelOption | undefined,
    efforts: AgentEffortOption[],
    preferredEffort: string
  ): string {
    if (efforts.length === 0) {
      return '';
    }
    const pref = preferredEffort.trim();
    if (pref.length > 0 && efforts.some((e: AgentEffortOption) => e.value === pref)) {
      return pref;
    }
    const modelDef = model?.defaultEffort?.trim() ?? '';
    if (modelDef.length > 0 && efforts.some((e: AgentEffortOption) => e.value === modelDef)) {
      return modelDef;
    }
    const markedDefault = efforts.find((e: AgentEffortOption) => e.isDefault);
    if (markedDefault) {
      return markedDefault.value;
    }
    return efforts[0].value;
  }

  /**
   * Loads the current model, available model list, and supported reasoning effort options
   * for a structured agent session via `agentSession.options` (with fallback to `agentSession.modelCatalog`).
   */
  static async loadSessionOptions(
    rpc: OrcaRpcClient,
    sessionId: string,
    worktreeSelector: string = '',
    agent: string = '',
    requireCatalog: boolean = false
  ): Promise<AgentSessionOptionsSnapshot> {
    let currentModelId = '';
    let models: AgentModelOption[] = [];
    let effortOptionKey = 'effort';
    let currentEffort = '';
    let defaultEffort = '';
    let sessionEfforts: AgentEffortOption[] = [];
    let effortsByModel: Map<string, AgentEffortOption[]> = new Map();
    let debugKeys = '';

    if (sessionId.length > 0) {
      try {
        const resp = await rpc.sendRequest('agentSession.options', {
          'sessionId': sessionId
        } as Record<string, Object>, 12000);
        if (resp.ok && resp.result) {
          const rec = asRecord(resp.result);
          if (rec) {
            debugKeys = Object.keys(rec).join(',');
          }
          const curRec = asRecord(rec ? rec['current'] : undefined);
          currentModelId = getStr(curRec, 'model') || getStr(rec, 'model');
          models = OrcaNativeService.parseModelsArray(getArr(rec, 'models'));

          const parsedEffort = OrcaNativeService.extractEffortCatalog(rec);
          effortOptionKey = parsedEffort.optionKey || 'effort';
          sessionEfforts = parsedEffort.efforts;
          defaultEffort = parsedEffort.defaultEffort;
          effortsByModel = parsedEffort.byModel;

          currentEffort = getStr(curRec, effortOptionKey) ||
            getStr(curRec, 'effort') ||
            getStr(curRec, 'reasoningEffort') ||
            getStr(curRec, 'reasoning_effort') ||
            getStr(curRec, 'thought_level') ||
            getStr(curRec, 'thinking') ||
            parsedEffort.currentEffort;
        }
      } catch (e) {
        hilog.warn(0xFF00, 'OrcaNative', 'agentSession.options failed: %{public}s', (e as Error).message);
      }
    }

    // Fallback to modelCatalog if options did not return models
    if (models.length === 0 && agent.length > 0 && (worktreeSelector.length > 0 || requireCatalog)) {
      try {
        const catParams: Record<string, Object> = { 'agent': agent };
        if (worktreeSelector.length > 0) {
          catParams['worktree'] = worktreeSelector;
        }
        if (requireCatalog) {
          catParams['waitForListing'] = true;
        }
        if (sessionId.length > 0) {
          catParams['sessionId'] = sessionId;
        }
        const catResp = await rpc.sendRequest('agentSession.modelCatalog', catParams, requireCatalog ? 30000 : 12000);
        if (catResp.ok && catResp.result) {
          const rec = asRecord(catResp.result);
          if (requireCatalog && (getBool(rec, 'waitExpired', false) || getBool(rec, 'listingInProgress', false))) {
            throw new Error('桌面端尚未返回模型列表。');
          }
          models = OrcaNativeService.parseModelsArray(getArr(rec, 'models'));
          if (currentModelId.length === 0) {
            currentModelId = getStr(rec, 'defaultModelId') || getStr(rec, 'currentModel');
          }
          const catEffort = OrcaNativeService.extractEffortCatalog(rec);
          if (catEffort.optionKey.length > 0 && effortOptionKey === 'effort') {
            effortOptionKey = catEffort.optionKey;
          }
          if (sessionEfforts.length === 0 && catEffort.efforts.length > 0) {
            sessionEfforts = catEffort.efforts;
          }
          if (defaultEffort.length === 0 && catEffort.defaultEffort.length > 0) {
            defaultEffort = catEffort.defaultEffort;
          }
          if (currentEffort.length === 0 && catEffort.currentEffort.length > 0) {
            currentEffort = catEffort.currentEffort;
          }
          if (effortsByModel.size === 0 && catEffort.byModel.size > 0) {
            effortsByModel = catEffort.byModel;
          }
        } else if (requireCatalog && catResp.error?.code !== 'method_not_found' &&
          catResp.error?.code !== 'capability_unsupported') {
          throw new Error('暂时无法读取桌面端模型。');
        }
      } catch (e) {
        hilog.warn(0xFF00, 'OrcaNative', 'agentSession.modelCatalog failed: %{public}s', (e as Error).message);
        if (requireCatalog) {
          throw e as Error;
        }
      }
    }

    if (effortsByModel.size > 0) {
      for (let i = 0; i < models.length; i++) {
        const mapped = effortsByModel.get(models[i].id);
        if (mapped !== undefined && !models[i].hasEffortsMetadata) {
          models[i].hasEffortsMetadata = true;
          models[i].efforts = mapped;
        }
      }
    }

    let currentModelLabel = '';
    for (let i = 0; i < models.length; i++) {
      if (models[i].id === currentModelId) {
        currentModelLabel = models[i].label;
        break;
      }
    }
    if (currentModelLabel.length === 0 && currentModelId.length > 0) {
      let cleaned = currentModelId;
      if (cleaned.startsWith('[') && cleaned.endsWith(']')) {
        try {
          const parsed = JSON.parse(cleaned) as Object;
          if (Array.isArray(parsed) && (parsed as Object[]).length >= 2) {
            const lastPart = (parsed as Object[])[(parsed as Object[]).length - 1];
            if (typeof lastPart === 'string' && (lastPart as string).trim().length > 0) {
              cleaned = (lastPart as string).trim();
            }
          }
        } catch {
          // keep raw id
        }
      }
      currentModelLabel = cleaned;
    }
    if (currentModelLabel.length === 0) {
      for (let i = 0; i < models.length; i++) {
        if (models[i].isDefault) {
          currentModelId = models[i].id;
          currentModelLabel = models[i].label;
          break;
        }
      }
    }

    const activeModel = models.find((m: AgentModelOption) => m.id === currentModelId);
    const resolvedEfforts = OrcaNativeService.resolveEffortsForModel(
      currentModelId,
      models,
      sessionEfforts,
      currentModelId
    );
    const resolvedEffort = OrcaNativeService.resolveEffectiveEffort(
      activeModel,
      resolvedEfforts,
      currentEffort.length > 0 ? currentEffort : defaultEffort
    );

    hilog.info(
      0xFF00,
      'OrcaNative',
      'sessionOptions: models=%{public}d curModel=%{public}s effortKey=%{public}s curEffort=%{public}s efforts=%{public}d keys=[%{public}s]',
      models.length,
      currentModelId,
      effortOptionKey,
      resolvedEffort,
      resolvedEfforts.length,
      debugKeys
    );

    return {
      currentModelId,
      currentModelLabel,
      models,
      effortOptionKey,
      currentEffort: resolvedEffort,
      efforts: resolvedEfforts
    };
  }

  /**
   * Updates a session option (`model`, `effort`, etc.) on a structured agent session (`agentSession.setOption`).
   */
  static async setSessionOption(
    rpc: OrcaRpcClient,
    sessionId: string,
    key: string,
    value: string,
    expectedFence: number
  ): Promise<PromptResponseResult> {
    const opId = createClientOperationId();
    const optionKey = key.trim().length > 0 ? key.trim() : 'model';
    const fields: Record<string, Object> = {
      'key': optionKey,
      'value': value
    };
    const fp = computeAgentSessionFingerprint('agentSession.setOption', sessionId, fields);
    const resp = await rpc.sendRequest('agentSession.setOption', {
      'envelope': {
        'sessionId': sessionId,
        'clientOperationId': opId,
        'expectedRuntimeFence': expectedFence > 0 ? expectedFence : 1,
        'payloadFingerprint': fp
      } as Record<string, Object>,
      'key': optionKey,
      'value': value
    } as Record<string, Object>, 15000);
    return OrcaNativeService.parsePromptMutationResult(resp);
  }

  /**
   * Updates the active model of a structured agent session (`agentSession.setOption`).
   */
  static async setSessionModel(
    rpc: OrcaRpcClient,
    sessionId: string,
    modelId: string,
    expectedFence: number
  ): Promise<PromptResponseResult> {
    return OrcaNativeService.setSessionOption(rpc, sessionId, 'model', modelId, expectedFence);
  }

  private static extractLinesArray(arr: Object[]): string {
    if (arr.length === 0) {
      return '';
    }
    const parts: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i];
      if (typeof item === 'string') {
        parts.push(item);
      } else {
        const itemRec = asRecord(item);
        if (itemRec) {
          parts.push(getStr(itemRec, 'text') || getStr(itemRec, 'content') || getStr(itemRec, 'line'));
        }
      }
    }
    const joined = parts.join('\n');
    return joined.trim().length > 0 ? joined : '';
  }

  private static extractTerminalText(rec: Record<string, Object> | null): string {
    if (!rec) {
      return '';
    }
    const direct =
      getStr(rec, 'serialized') ||
      getStr(rec, 'output') ||
      getStr(rec, 'screen') ||
      getStr(rec, 'snapshot') ||
      getStr(rec, 'text') ||
      getStr(rec, 'content') ||
      getStr(rec, 'chunk') ||
      getStr(rec, 'data');
    if (direct.length > 0) {
      return direct;
    }
    const arrayKeys = ['tail', 'lines', 'rows', 'chunks', 'buffer'];
    for (let k = 0; k < arrayKeys.length; k++) {
      const extracted = OrcaNativeService.extractLinesArray(getArr(rec, arrayKeys[k]));
      if (extracted.length > 0) {
        return extracted;
      }
    }
    const nestedScreen = asRecord(rec['screen']);
    if (nestedScreen) {
      const fromScreen = OrcaNativeService.extractTerminalText(nestedScreen);
      if (fromScreen.length > 0) {
        return fromScreen;
      }
    }
    const nestedTerminal = asRecord(rec['terminal']);
    if (nestedTerminal) {
      const fromTerminal = OrcaNativeService.extractTerminalText(nestedTerminal);
      if (fromTerminal.length > 0) {
        return fromTerminal;
      }
    }
    const nestedSnapshot = asRecord(rec['snapshot']);
    if (nestedSnapshot) {
      const fromSnapshot = OrcaNativeService.extractTerminalText(nestedSnapshot);
      if (fromSnapshot.length > 0) {
        return fromSnapshot;
      }
    }
    return '';
  }

  /**
   * Subscribes to a PTY terminal stream (`terminal.subscribe`) for mobile terminal viewing.
   */
  static subscribeTerminal(
    rpc: OrcaRpcClient,
    terminalHandle: string,
    clientId: string,
    callbacks: TerminalStreamCallbacks
  ): string {
    const subId = `hm_term_${Date.now().toString(36)}`;
    const params: Record<string, Object> = {
      'terminal': terminalHandle,
      'client': {
        'id': clientId.length > 0 ? clientId : 'harmonyos-native',
        'type': 'mobile'
      } as Record<string, Object>,
      'capabilities': {
        'terminalBinaryStream': 1,
        'mobileInputLeaseOnly': 1
      } as Record<string, Object>,
      'intent': 'user'
    };

    hilog.info(0xFF00, 'OrcaTerm', 'subscribeTerminal start subId=%{public}s handle=%{public}s', subId, terminalHandle);

    rpc.subscribe(subId, 'terminal.subscribe', params, {
      onEvent: (payload: Object) => {
        const rec = asRecord(payload);
        if (!rec) {
          return;
        }
        const type = getStr(rec, 'type');
        if (type === 'scrollback' || type === 'resized' || type === 'snapshot' || type === 'screen' || type === 'subscribed') {
          const serialized = OrcaNativeService.extractTerminalText(rec);
          if (serialized.length > 0) {
            callbacks.onSnapshot(serialized);
          }
        } else if (type === 'data' || type === 'output' || type === 'delta' || type === 'append' || type === 'lines') {
          const chunk = OrcaNativeService.extractTerminalText(rec);
          if (chunk.length > 0) {
            callbacks.onOutput(chunk);
          }
        } else if (type === 'error') {
          const errMsg = getStr(rec, 'message', '终端流异常');
          hilog.warn(0xFF00, 'OrcaTerm', 'subscribeTerminal error event: %{public}s', errMsg);
          callbacks.onError(errMsg);
        } else {
          // Handle any unexpected event shape that directly carries serialized/output/lines
          const fallbackText = OrcaNativeService.extractTerminalText(rec);
          if (fallbackText.length > 0) {
            hilog.info(0xFF00, 'OrcaTerm', 'subscribeTerminal fallback event type=%{public}s len=%{public}d', type, fallbackText.length);
            callbacks.onSnapshot(fallbackText);
          }
        }
      },
      onEnd: (reason: string) => {
        hilog.info(0xFF00, 'OrcaTerm', 'subscribeTerminal ended reason=%{public}s', reason);
        callbacks.onEnd(reason);
      },
      onError: (err: RpcErrorPayload) => {
        hilog.warn(0xFF00, 'OrcaTerm', 'subscribeTerminal rpc error code=%{public}s msg=%{public}s', err.code, err.message);
        callbacks.onError(err.message);
      }
    });
    return subId;
  }

  /**
   * Reads the current rendered screen snapshot of a terminal (`terminal.read`).
   */
  static async readTerminalScreen(rpc: OrcaRpcClient, terminalHandle: string): Promise<string> {
    const resp = await rpc.sendRequest('terminal.read', {
      'terminal': terminalHandle,
      'screen': true
    } as Record<string, Object>, 15000);
    if (resp.ok && resp.result) {
      const resRec = asRecord(resp.result);
      const extracted = typeof resp.result === 'string'
        ? (resp.result as string)
        : OrcaNativeService.extractTerminalText(resRec);
      hilog.info(
        0xFF00,
        'OrcaTerm',
        'readTerminalScreen(screen=true) handle=%{public}s len=%{public}d',
        terminalHandle,
        extracted.length
      );
      if (extracted.length > 0) {
        return extracted;
      }
    } else {
      hilog.warn(
        0xFF00,
        'OrcaTerm',
        'readTerminalScreen(screen=true) failed handle=%{public}s err=%{public}s',
        terminalHandle,
        resp.error ? `${resp.error.code}:${resp.error.message}` : 'empty'
      );
    }

    // Fallback: retry without `screen: true` in case host expects default terminal.read payload
    const fallbackResp = await rpc.sendRequest('terminal.read', {
      'terminal': terminalHandle
    } as Record<string, Object>, 15000);
    if (!fallbackResp.ok || !fallbackResp.result) {
      hilog.warn(
        0xFF00,
        'OrcaTerm',
        'readTerminalScreen(fallback) failed handle=%{public}s err=%{public}s',
        terminalHandle,
        fallbackResp.error ? `${fallbackResp.error.code}:${fallbackResp.error.message}` : 'empty'
      );
      return '';
    }
    const fbRec = asRecord(fallbackResp.result);
    const fbExtracted = typeof fallbackResp.result === 'string'
      ? (fallbackResp.result as string)
      : OrcaNativeService.extractTerminalText(fbRec);
    hilog.info(
      0xFF00,
      'OrcaTerm',
      'readTerminalScreen(fallback) handle=%{public}s keys=%{public}s len=%{public}d',
      terminalHandle,
      fbRec ? Object.keys(fbRec).join(',') : typeof fallbackResp.result,
      fbExtracted.length
    );
    return fbExtracted;
  }

  /**
   * Sends a text message or raw control sequence into a terminal (`terminal.send`).
   */
  static async sendTerminalInput(
    rpc: OrcaRpcClient,
    terminalHandle: string,
    clientId: string,
    text: string,
    pressEnter: boolean,
    isAgentPrompt: boolean = false
  ): Promise<boolean> {
    const params: Record<string, Object> = {
      'terminal': terminalHandle,
      'client': {
        'id': clientId.length > 0 ? clientId : 'harmonyos-native',
        'type': 'mobile'
      } as Record<string, Object>
    };
    if (text.length > 0) {
      params['text'] = text;
    }
    if (pressEnter) {
      params['enter'] = true;
    }
    if (isAgentPrompt) {
      params['agentPrompt'] = true;
    }
    const resp = await rpc.sendRequest('terminal.send', params, 15000);
    if (!resp.ok) {
      hilog.warn(
        0xFF00,
        'OrcaTerm',
        'sendTerminalInput failed handle=%{public}s err=%{public}s',
        terminalHandle,
        resp.error ? `${resp.error.code}:${resp.error.message}` : 'unknown'
      );
    }
    return resp.ok;
  }

  /**
   * Sends SIGINT (Ctrl+C) to a terminal session.
   */
  static async interruptTerminal(rpc: OrcaRpcClient, terminalHandle: string, clientId: string): Promise<boolean> {
    const resp = await rpc.sendRequest('terminal.send', {
      'terminal': terminalHandle,
      'interrupt': true,
      'client': {
        'id': clientId.length > 0 ? clientId : 'harmonyos-native',
        'type': 'mobile'
      } as Record<string, Object>
    } as Record<string, Object>, 15000);
    return resp.ok;
  }
}
