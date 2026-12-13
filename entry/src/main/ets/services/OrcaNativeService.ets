import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient, RpcErrorPayload, RpcResponse } from '../transport/rpc/OrcaRpcClient';
import { randomBytes, sha256, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';
import {
  AgentSessionCursor,
  AgentSessionSnapshotResult,
  ChatApprovalPayload,
  ChatAttachmentChip,
  ChatMessageKind,
  ChatPromptOption,
  ChatQuestionPayload,
  NativeChatItem,
  NativeRepoInfo,
  NativeSessionStatus,
  NativeSessionSummary,
  NativeWorkspaceGroup,
  NativeWorktreeInfo
} from './OrcaModels';
import { TerminalTranscriptParser } from './TerminalTranscriptParser';
import { UploadedFileResult, isImageFileName, sanitizeUploadFileName } from './FileTransferService';

export interface WorkspaceDiscoveryResult {
  repos: NativeRepoInfo[];
  worktrees: NativeWorktreeInfo[];
  groups: NativeWorkspaceGroup[];
  sessions: NativeSessionSummary[];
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
}

export interface AgentStatusCallbacks {
  onSnapshot: (updates: AgentStatusUpdate[]) => void;
  onStatus: (update: AgentStatusUpdate) => void;
  onRemoved: (sessionIds: string[]) => void;
}

export interface SendAgentResult {
  ok: boolean;
  fence: number | null;
  queued: boolean;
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
      } else if (bType === 'image-ref') {
        const p = getStr(blk, 'path') || getStr(blk, 'url');
        const alt = getStr(blk, 'alt');
        const name = alt.length > 0 ? alt : sanitizeUploadFileName(p || 'image.png');
        attachments.push({
          name,
          path: p,
          isImage: true,
          localUri: '',
          byteLength: 0
        });
      } else if (bType === 'tool-call') {
        const name = getStr(blk, 'name', 'tool');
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
    if (joined.length === 0 && attachments.length === 0) {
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
      attachments
    };
  }

  if (kind === 'tool-call') {
    const name = getStr(body, 'name', '工具调用');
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
    let qText = getStr(body, 'question', 'Agent 提问');
    let qOptions = parsePromptOptions(getArr(body, 'options'));
    let questionId = getStr(body, 'freeTextQuestionId');
    let allowFreeText = questionId.length > 0 || body['freeTextInput'] !== undefined;

    const subQuestions = getArr(body, 'questions');
    if (subQuestions.length > 0) {
      const firstQ = asRecord(subQuestions[0]);
      if (firstQ) {
        if (getStr(firstQ, 'question').length > 0) {
          qText = getStr(firstQ, 'question');
        }
        if (qOptions.length === 0) {
          qOptions = parsePromptOptions(getArr(firstQ, 'options'));
        }
        if (questionId.length === 0) {
          questionId = getStr(firstQ, 'id');
        }
        if (firstQ['freeTextInput'] !== undefined || getStr(firstQ, 'freeTextQuestionId').length > 0) {
          allowFreeText = true;
        }
      }
    }

    const resRec = asRecord(body['resolution']);
    const resStateRaw = getStr(resRec, 'state', 'pending');
    const resState: 'pending' | 'resolved' | 'cancelled' =
      resStateRaw === 'resolved' ? 'resolved' : (resStateRaw === 'cancelled' ? 'cancelled' : 'pending');

    const question: ChatQuestionPayload = {
      itemId,
      revision,
      question: qText,
      questionId,
      options: qOptions,
      resolutionState: resState,
      selectedOptionId: getStr(resRec, 'selectedOptionId'),
      allowFreeText
    };
    return {
      id: itemId,
      revision,
      kind: 'question',
      text: qText,
      timestamp: observedAt,
      sequence,
      sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      question
    };
  }

  if (kind === 'status') {
    const text = getStr(body, 'text');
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
      attachments: []
    };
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
  /**
   * Loads repos, worktrees, session tabs, and live terminals from the paired Orca host.
   */
  static async loadWorkspacesAndSessions(rpc: OrcaRpcClient): Promise<WorkspaceDiscoveryResult> {
    const results = await Promise.all([
      rpc.sendRequest('repo.list', {} as Record<string, Object>, 15000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('worktree.list', {} as Record<string, Object>, 15000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('session.tabs.listAll', null, 15000).catch((): RpcResponse => ({ id: '', ok: false })),
      rpc.sendRequest('terminal.list', { 'includePreview': true } as Record<string, Object>, 15000)
        .catch((): RpcResponse => ({ id: '', ok: false }))
    ]);

    const repoResp = results[0];
    const wtResp = results[1];
    const tabsResp = results[2];
    const termResp = results[3];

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
          const sessionId = getStr(tab, 'sessionId') || getStr(tab, 'agentSessionId');
          const terminalHandle = getStr(tab, 'terminal') || getStr(tab, 'terminalHandle') || getStr(tab, 'ptyId') || getStr(tab, 'handle');

          const isAgentChat =
            tabType === 'agent-chat' ||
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
            agent: agentName,
            status: mapProjectedStatus(rawStatus),
            preview: preview.length > 0 ? TerminalTranscriptParser.extractPreview(preview) : '',
            updatedAt: getNum(tab, 'updatedAt', getNum(tab, 'lastActivityAt', wt ? wt.lastActivityAt : Date.now())),
            unread: getBool(tab, 'isUnread', false) || getBool(tab, 'unread', false)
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

        // If already seen from session.tabs.listAll, enrich preview/status
        if (seenSessionKeys.has(key)) {
          for (let s = 0; s < sessions.length; s++) {
            if (sessions[s].key === key) {
              if (sessions[s].preview.length === 0 && cleanedPreview.length > 0) {
                sessions[s].preview = cleanedPreview;
              }
              if (sessions[s].worktreePath.length === 0 && getStr(t, 'cwd').length > 0) {
                sessions[s].worktreePath = getStr(t, 'cwd');
              }
              break;
            }
          }
          continue;
        }
        seenSessionKeys.add(key);

        const agentStatus = asRecord(t['agentStatus']);
        const rawStatus = getStr(agentStatus, 'status') || getStr(t, 'status', 'idle');
        const agentName = getStr(t, 'agent') || getStr(agentStatus, 'agent') || getStr(t, 'processName') || 'Terminal';
        const title = getStr(t, 'title') || getStr(t, 'paneTitle') || getStr(t, 'name') || `Terminal (${agentName})`;

        const wtId = wt ? wt.id : (wtKey || 'default');
        const wtSel = wt ? wt.selector : wtKey;
        const wtName = wt ? wt.name : (getStr(t, 'worktreeName') || sanitizeUploadFileName(getStr(t, 'cwd')) || '终端');
        const wtPath = wt ? wt.path : getStr(t, 'cwd');
        const repoName = wt ? wt.repoName : '工作区';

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
          tabId: getStr(t, 'tabId'),
          agent: agentName,
          status: mapProjectedStatus(rawStatus),
          preview: cleanedPreview,
          updatedAt: getNum(t, 'lastActivityAt', getNum(t, 'updatedAt', Date.now())),
          unread: false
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

    return { repos, worktrees, groups, sessions };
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
      return {
        sessionId: sid,
        workspaceId: getStr(r, 'workspaceId'),
        agent: getStr(r, 'agent', 'Agent'),
        status: mapProjectedStatus(getStr(r, 'status', 'idle')),
        title,
        preview,
        updatedAt: getNum(r, 'updatedAt', Date.now())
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
        } else if (type === 'status' && rec['session']) {
          const u = parseSummary(rec['session']);
          if (u) {
            callbacks.onStatus(u);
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
   */
  static async sendAgentMessage(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    text: string,
    uploadedFiles: UploadedFileResult[]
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

    const opId = createClientOperationId();
    const fields: Record<string, Object> = { 'body': body };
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
    return {
      ok: true,
      fence: newFence > 0 ? newFence : null,
      queued: isQueued,
      errorMessage: ''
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

  /**
   * Responds to an approval prompt inside a structured agent session.
   */
  static async respondToApproval(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    itemId: string,
    expectedRevision: number,
    optionId: string
  ): Promise<boolean> {
    const opId = createClientOperationId();
    const fields: Record<string, Object> = {
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'optionId': optionId
    };
    const fp = computeAgentSessionFingerprint('agentSession.respondToApproval', sessionId, fields);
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
    return resp.ok;
  }

  /**
   * Responds to a question prompt inside a structured agent session.
   */
  static async respondToQuestion(
    rpc: OrcaRpcClient,
    sessionId: string,
    fence: number,
    itemId: string,
    expectedRevision: number,
    optionId: string
  ): Promise<boolean> {
    const opId = createClientOperationId();
    const fields: Record<string, Object> = {
      'itemId': itemId,
      'expectedRevision': expectedRevision,
      'optionId': optionId
    };
    const fp = computeAgentSessionFingerprint('agentSession.respondToQuestion', sessionId, fields);
    const resp = await rpc.sendRequest('agentSession.respondToQuestion', {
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
    return resp.ok;
  }

  /**
   * Subscribes to a PTY terminal stream (`terminal.subscribe`) for conversational mobile viewing.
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

    rpc.subscribe(subId, 'terminal.subscribe', params, {
      onEvent: (payload: Object) => {
        const rec = asRecord(payload);
        if (!rec) {
          return;
        }
        const type = getStr(rec, 'type');
        if (type === 'scrollback' || type === 'resized') {
          const serialized = getStr(rec, 'serialized');
          if (serialized.length > 0) {
            callbacks.onSnapshot(serialized);
          }
        } else if (type === 'data') {
          const chunk = getStr(rec, 'chunk') || getStr(rec, 'data');
          if (chunk.length > 0) {
            callbacks.onOutput(chunk);
          }
        } else if (type === 'error') {
          callbacks.onError(getStr(rec, 'message', '终端流异常'));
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
   * Reads the current rendered screen snapshot of a terminal (`terminal.read`).
   */
  static async readTerminalScreen(rpc: OrcaRpcClient, terminalHandle: string): Promise<string> {
    const resp = await rpc.sendRequest('terminal.read', {
      'terminal': terminalHandle,
      'screen': true
    } as Record<string, Object>, 15000);
    if (!resp.ok || !resp.result) {
      return '';
    }
    const resRec = asRecord(resp.result);
    const termRec = asRecord(resRec ? resRec['terminal'] : undefined) ?? resRec;
    return (
      getStr(termRec, 'output') ||
      getStr(termRec, 'screen') ||
      getStr(termRec, 'text') ||
      getStr(termRec, 'content')
    );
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
