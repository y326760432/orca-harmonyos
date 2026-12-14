import {
  ChatActivityGroupPayload,
  ChatActivityStep,
  ChatActivityStepCategory,
  NativeChatItem
} from './OrcaModels';

const GENERIC_FILENAMES: string[] = [
  'index.ets',
  'index.ts',
  'index.tsx',
  'index.js',
  'index.jsx',
  'main.ts',
  'main.ets',
  'build-profile.json5',
  'oh-package.json5',
  'module.json5',
  'string.json',
  'color.json',
  'float.json',
  'package.json',
  'skill.md',
  'readme.md'
];

export class ChatActivityGrouper {
  /**
   * Filters routine turn lifecycle status pills (e.g. "Antigravity turn completed")
   * that add clutter between user prompts and assistant replies, while preserving
   * any warning, error, cancellation, or informational system messages.
   */
  static isRoutineLifecycleStatus(text: string): boolean {
    const trimmed = text.trim();
    if (trimmed.length === 0) {
      return true;
    }
    const lower = trimmed.toLowerCase();
    if (
      lower.includes('error') ||
      lower.includes('fail') ||
      lower.includes('cancel') ||
      lower.includes('abort') ||
      lower.includes('timeout') ||
      lower.includes('warn') ||
      lower.includes('disconnect') ||
      trimmed.includes('错误') ||
      trimmed.includes('失败') ||
      trimmed.includes('取消') ||
      trimmed.includes('中止') ||
      trimmed.includes('异常') ||
      trimmed.includes('断开')
    ) {
      return false;
    }
    return (
      lower === 'turn completed' ||
      lower.endsWith(' turn completed') ||
      lower === 'turn finished' ||
      lower.endsWith(' turn finished') ||
      lower === 'turn started' ||
      lower.endsWith(' turn started') ||
      lower === 'completed' ||
      lower === 'working...' ||
      lower.endsWith(' is working...') ||
      lower.endsWith(' is working') ||
      lower.endsWith(' is thinking...') ||
      lower.endsWith(' is thinking')
    );
  }

  static categorizeTool(rawName: string): ChatActivityStepCategory {
    const name = rawName.trim().toLowerCase();
    if (
      name === 'read_file' ||
      name === 'read' ||
      name === 'view_file' ||
      name === 'view_file_outline' ||
      name === 'view_code_item' ||
      name === 'list_dir' ||
      name === 'find_by_name' ||
      name === 'glob' ||
      name === 'ls' ||
      name === 'cat' ||
      name.includes('read_file') ||
      name.includes('view_file') ||
      name.includes('list_dir') ||
      name.includes('list_resource') ||
      name.includes('read_resource')
    ) {
      return 'read';
    }
    if (
      name === 'edit_file' ||
      name === 'write_file' ||
      name === 'write_to_file' ||
      name === 'edit' ||
      name === 'write' ||
      name === 'apply_patch' ||
      name === 'notebookedit' ||
      name === 'replace_file_content' ||
      name === 'multi_replace_file_content' ||
      name.includes('edit_file') ||
      name.includes('write_file') ||
      name.includes('replace_file') ||
      name.includes('patch')
    ) {
      return 'edit';
    }
    if (
      name === 'execute' ||
      name === 'run_command' ||
      name === 'bash' ||
      name === 'shell' ||
      name === 'terminal' ||
      name === 'exec' ||
      name === 'powershell' ||
      name === 'command_status' ||
      name === 'send_command_input' ||
      name.includes('run_command') ||
      name.includes('execute')
    ) {
      return 'execute';
    }
    if (
      name === 'grep' ||
      name === 'grep_search' ||
      name === 'search_web' ||
      name === 'web_search' ||
      name === 'ripgrep' ||
      name === 'search' ||
      name === 'find_in_files' ||
      name === 'read_url_content' ||
      name === 'web_fetch' ||
      name.includes('search') ||
      name.includes('grep')
    ) {
      return 'search';
    }
    return 'other';
  }

  static actionLabelForTool(rawName: string, category: ChatActivityStepCategory): string {
    const lower = rawName.trim().toLowerCase();
    if (category === 'read') {
      if (lower.includes('list') || lower === 'ls' || lower === 'glob' || lower === 'find_by_name') {
        return '浏览';
      }
      return '读取';
    }
    if (category === 'edit') {
      if (lower.includes('write') || lower.includes('create')) {
        return '写入';
      }
      return '修改';
    }
    if (category === 'execute') {
      return '执行';
    }
    if (category === 'search') {
      return '搜索';
    }
    const clean = rawName.trim();
    return clean.length > 0 ? clean : '工具';
  }

  static collapseWhitespace(raw: string): string {
    return raw.replace(/\r\n/g, ' ').replace(/[\r\n\t]+/g, ' ').replace(/\s{2,}/g, ' ').trim();
  }

  static truncateText(raw: string, maxLen: number): string {
    if (raw.length <= maxLen) {
      return raw;
    }
    return `${raw.slice(0, maxLen)}…`;
  }

  static shortenPathDisplay(rawPath: string): string {
    const cleaned = rawPath.trim().replace(/^["']|["']$/g, '');
    if (cleaned.length === 0) {
      return '';
    }
    const normalized = cleaned.replace(/\\/g, '/');
    const rawParts = normalized.split('/');
    const parts: string[] = [];
    for (let i = 0; i < rawParts.length; i++) {
      if (rawParts[i].length > 0) {
        parts.push(rawParts[i]);
      }
    }
    if (parts.length === 0) {
      return ChatActivityGrouper.truncateText(cleaned, 44);
    }
    const base = parts[parts.length - 1];
    if (parts.length >= 2 && GENERIC_FILENAMES.includes(base.toLowerCase())) {
      const parent = parts[parts.length - 2];
      return ChatActivityGrouper.truncateText(`${parent}/${base}`, 44);
    }
    return ChatActivityGrouper.truncateText(base, 44);
  }

  static formatTargetPreview(category: ChatActivityStepCategory, rawInput: string): string {
    const singleLine = ChatActivityGrouper.collapseWhitespace(rawInput);
    if (singleLine.length === 0) {
      return '';
    }
    if ((category === 'read' || category === 'edit') && (singleLine.includes('/') || singleLine.includes('\\'))) {
      // Only treat as path if it does not look like a JSON blob
      if (!singleLine.startsWith('{') && !singleLine.startsWith('[')) {
        return ChatActivityGrouper.shortenPathDisplay(singleLine);
      }
    }
    return ChatActivityGrouper.truncateText(singleLine, 48);
  }

  static formatDurationHint(startedAt: number, endedAt: number): string {
    if (startedAt <= 0 || endedAt <= startedAt) {
      return '';
    }
    const seconds = Math.round((endedAt - startedAt) / 1000);
    if (seconds < 2 || seconds > 86400) {
      return '';
    }
    if (seconds < 60) {
      return `${seconds}s`;
    }
    if (seconds < 3600) {
      const mins = Math.floor(seconds / 60);
      const rem = seconds % 60;
      return rem > 0 ? `${mins}m ${rem}s` : `${mins}m`;
    }
    const hours = Math.floor(seconds / 3600);
    const mins = Math.floor((seconds % 3600) / 60);
    return mins > 0 ? `${hours}h ${mins}m` : `${hours}h`;
  }

  private static toActivityStep(item: NativeChatItem): ChatActivityStep {
    if (item.kind === 'reasoning') {
      const text = item.text.trim();
      return {
        id: item.id,
        kind: 'reasoning',
        state: 'completed',
        category: 'think',
        actionLabel: '思考',
        targetPreview: ChatActivityGrouper.truncateText(ChatActivityGrouper.collapseWhitespace(text), 46),
        fullInput: '',
        fullOutput: '',
        reasoningText: text,
        timestamp: item.timestamp
      };
    }

    if (item.kind === 'diff') {
      const diffPath = item.diff ? item.diff.path : item.text;
      const patchHead = item.diff ? item.diff.patchHead : '';
      return {
        id: item.id,
        kind: 'diff',
        state: 'completed',
        category: 'edit',
        actionLabel: '变更',
        targetPreview: ChatActivityGrouper.shortenPathDisplay(diffPath),
        fullInput: diffPath,
        fullOutput: patchHead,
        reasoningText: '',
        timestamp: item.timestamp
      };
    }

    const tc = item.toolCall;
    const rawName = tc ? tc.name : (item.text || '工具');
    const rawInput = tc ? tc.inputSummary : '';
    const rawOutput = tc ? tc.outputSummary : '';
    const state: 'running' | 'completed' | 'failed' = tc ? tc.state : 'completed';
    const category = ChatActivityGrouper.categorizeTool(rawName);
    const actionLabel = ChatActivityGrouper.actionLabelForTool(rawName, category);
    const targetPreview = ChatActivityGrouper.formatTargetPreview(category, rawInput);

    return {
      id: item.id,
      kind: 'tool',
      state,
      category,
      actionLabel,
      targetPreview,
      fullInput: rawInput,
      fullOutput: rawOutput,
      reasoningText: '',
      timestamp: item.timestamp
    };
  }

  private static buildCollapsedTitle(
    steps: ChatActivityStep[],
    toolCount: number,
    reasoningCount: number,
    diffCount: number,
    readCount: number,
    editCount: number,
    executeCount: number,
    searchCount: number,
    otherToolCount: number,
    startedAt: number,
    endedAt: number
  ): string {
    const dur = ChatActivityGrouper.formatDurationHint(startedAt, endedAt);
    if (dur.length > 0) {
      return `工作了 ${dur}`;
    }

    if (steps.length === 1) {
      const only = steps[0];
      if (only.kind === 'reasoning') {
        return '已思考';
      }
      if (only.kind === 'diff') {
        return only.targetPreview.length > 0 ? `变更 ${only.targetPreview}` : '已变更文件';
      }
      if (only.targetPreview.length > 0) {
        return `${only.actionLabel} ${only.targetPreview}`;
      }
      return `已${only.actionLabel}`;
    }

    if (toolCount === 0 && diffCount === 0 && reasoningCount > 0) {
      return `已思考 ${reasoningCount} 次`;
    }

    const totalActions = toolCount + diffCount;
    if (totalActions > 0 || steps.length > 1) {
      return `已完成 · ${steps.length} 步`;
    }

    const clauses: string[] = [];
    if (readCount > 0) {
      clauses.push(`读取 ${readCount} 个文件`);
    }
    if (searchCount > 0) {
      clauses.push(`搜索 ${searchCount} 次`);
    }
    if (editCount > 0 || diffCount > 0) {
      clauses.push(`修改 ${Math.max(editCount, diffCount)} 个文件`);
    }
    if (executeCount > 0) {
      clauses.push(`执行 ${executeCount} 条命令`);
    }
    if (otherToolCount > 0) {
      clauses.push(`调用 ${otherToolCount} 次工具`);
    }

    return clauses.length > 0 ? clauses.join(' · ') : `已完成 ${steps.length} 项操作`;
  }

  private static buildRunningTitle(steps: ChatActivityStep[], toolCount: number): string {
    // Prefer the latest actively running tool step
    for (let i = steps.length - 1; i >= 0; i--) {
      const s = steps[i];
      if (s.state === 'running') {
        if (s.targetPreview.length > 0) {
          return `正在${s.actionLabel} · ${s.targetPreview}`;
        }
        return `正在${s.actionLabel}...`;
      }
    }
    // Otherwise reflect the latest step while the overall turn is still working
    if (steps.length > 0) {
      const last = steps[steps.length - 1];
      if (last.kind === 'reasoning') {
        return toolCount > 0 ? `思考中 · 已执行 ${toolCount} 项操作` : 'Agent 正在思考...';
      }
      if (last.targetPreview.length > 0) {
        return `已${last.actionLabel} ${last.targetPreview} · 处理中...`;
      }
    }
    return toolCount > 0 ? `处理中 · 已执行 ${toolCount} 项操作` : 'Agent 正在处理...';
  }

  private static buildGroupItem(rawBuffer: NativeChatItem[], turnEndTimestampHint: number = 0): NativeChatItem {
    const first = rawBuffer[0];
    const last = rawBuffer[rawBuffer.length - 1];
    const steps: ChatActivityStep[] = [];

    let toolCount = 0;
    let reasoningCount = 0;
    let diffCount = 0;
    let runningCount = 0;
    let failedCount = 0;
    let readCount = 0;
    let editCount = 0;
    let executeCount = 0;
    let searchCount = 0;
    let otherToolCount = 0;
    let revisionSum = 0;
    let contentFootprint = 0;
    let startedAt = first.timestamp;
    let endedAt = last.timestamp;

    for (let i = 0; i < rawBuffer.length; i++) {
      const item = rawBuffer[i];
      revisionSum += item.revision ?? 0;
      if (item.timestamp > 0 && (startedAt <= 0 || item.timestamp < startedAt)) {
        startedAt = item.timestamp;
      }
      if (item.timestamp > endedAt) {
        endedAt = item.timestamp;
      }

      const step = ChatActivityGrouper.toActivityStep(item);
      steps.push(step);
      contentFootprint += step.fullInput.length + step.fullOutput.length + step.reasoningText.length;

      if (step.kind === 'reasoning') {
        reasoningCount += 1;
      } else if (step.kind === 'diff') {
        diffCount += 1;
      } else {
        toolCount += 1;
        if (step.state === 'running') {
          runningCount += 1;
        } else if (step.state === 'failed') {
          failedCount += 1;
        }
        if (step.category === 'read') {
          readCount += 1;
        } else if (step.category === 'edit') {
          editCount += 1;
        } else if (step.category === 'execute') {
          executeCount += 1;
        } else if (step.category === 'search') {
          searchCount += 1;
        } else {
          otherToolCount += 1;
        }
      }
    }

    if (
      turnEndTimestampHint > endedAt &&
      startedAt > 0 &&
      turnEndTimestampHint - startedAt < 86400 * 1000
    ) {
      endedAt = turnEndTimestampHint;
    }

    const collapsedTitle = ChatActivityGrouper.buildCollapsedTitle(
      steps,
      toolCount,
      reasoningCount,
      diffCount,
      readCount,
      editCount,
      executeCount,
      searchCount,
      otherToolCount,
      startedAt,
      endedAt
    );
    const runningTitle = ChatActivityGrouper.buildRunningTitle(steps, toolCount);

    const payload: ChatActivityGroupPayload = {
      steps,
      toolCount,
      reasoningCount,
      diffCount,
      runningCount,
      failedCount,
      readCount,
      editCount,
      executeCount,
      searchCount,
      otherToolCount,
      collapsedTitle,
      runningTitle,
      startedAt,
      endedAt,
      revisionSum,
      contentFootprint
    };

    const groupedItem: NativeChatItem = {
      id: `activity_group_${first.id}`,
      revision: revisionSum,
      kind: 'activity-group',
      text: collapsedTitle,
      timestamp: last.timestamp,
      sequence: last.sequence,
      sequenceIndex: last.sequenceIndex,
      deliveryState: 'sent',
      attachments: [],
      activityGroup: payload
    };
    return groupedItem;
  }

  /**
   * Groups consecutive tool, reasoning, and file diff items into a single compact PC-style
   * collapsible activity row ("工作了 Xm Ys ›"), while keeping user/assistant/approval/question
   * items directly visible in exact chronological order.
   */
  static groupActivityItems(items: NativeChatItem[]): NativeChatItem[] {
    const out: NativeChatItem[] = [];
    let buffer: NativeChatItem[] = [];

    const flushBuffer = (endTimestampHint: number = 0): void => {
      if (buffer.length > 0) {
        out.push(ChatActivityGrouper.buildGroupItem(buffer, endTimestampHint));
        buffer = [];
      }
    };

    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.kind === 'system' && ChatActivityGrouper.isRoutineLifecycleStatus(item.text)) {
        continue;
      }
      if (item.kind === 'tool' || item.kind === 'reasoning' || item.kind === 'diff') {
        buffer.push(item);
        continue;
      }
      const endHint = item.kind === 'assistant' ? item.timestamp : 0;
      flushBuffer(endHint);
      out.push(item);
    }
    flushBuffer(0);
    return out;
  }
}
