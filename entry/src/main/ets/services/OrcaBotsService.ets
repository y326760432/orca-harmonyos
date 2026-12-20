import { NativeChatRouteParams } from './OrcaModels';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';

export interface OrcaBot {
  id: string;
  name: string;
  agent: string;
  homeAgent: string;
  homeSessionId: string;
  folderWorkspaceId: string;
  paused: boolean;
}

export interface OrcaBotsCatalog {
  enabled: boolean;
  bots: OrcaBot[];
}

export interface OrcaBotChat {
  sessionId: string;
  title: string;
  lastActivityAt: number;
}

function asRecord(value: Object | undefined): Record<string, Object> | null {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, Object> : null;
}

function readText(value: Object | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

export class OrcaBotsService {
  static async list(rpc: OrcaRpcClient): Promise<OrcaBotsCatalog> {
    const response = await rpc.sendRequest('bots.list', null);
    if (!response.ok) {
      throw new Error(response.error?.message || '无法读取 Bots');
    }
    const result = asRecord(response.result);
    if (result?.['botsEnabled'] === false) {
      return { enabled: false, bots: [] };
    }
    const rows = result?.['bots'];
    if (!Array.isArray(rows)) {
      throw new Error('主机返回的 Bots 列表无效');
    }
    const bots: OrcaBot[] = [];
    const seen = new Set<string>();
    for (const row of rows as Object[]) {
      const bot = asRecord(row);
      if (!bot) {
        continue;
      }
      const id = readText(bot['id']);
      const name = readText(bot['name']);
      if (!id || !name || seen.has(id)) {
        continue;
      }
      seen.add(id);
      bots.push({
        id,
        name,
        agent: readText(bot['agent']),
        homeAgent: readText(bot['chatAgent']),
        homeSessionId: readText(bot['chatSessionId']),
        folderWorkspaceId: readText(bot['folderWorkspaceId']),
        paused: bot['paused'] === true
      });
    }
    return { enabled: true, bots };
  }

  static async listChats(rpc: OrcaRpcClient, botId: string): Promise<OrcaBotChat[]> {
    const response = await rpc.sendRequest('bots.chats', { 'botId': botId } as Record<string, Object>);
    if (!response.ok) {
      throw new Error(response.error?.message || '无法读取 Bot 会话');
    }
    const rows = asRecord(response.result)?.['chats'];
    if (!Array.isArray(rows)) {
      throw new Error('主机返回的 Bot 会话列表无效');
    }
    const chats: OrcaBotChat[] = [];
    const seen = new Set<string>();
    for (const row of rows as Object[]) {
      const chat = asRecord(row);
      if (!chat || chat['closed'] === true) {
        continue;
      }
      const rawId = readText(chat['id']);
      const sessionId = rawId.startsWith('chat:') ? rawId.slice('chat:'.length) : rawId;
      if (!sessionId || seen.has(sessionId)) {
        continue;
      }
      seen.add(sessionId);
      const lastActivityAt = chat['lastActivityAt'];
      chats.push({
        sessionId,
        title: readText(chat['title']) || 'Bot 会话',
        lastActivityAt: typeof lastActivityAt === 'number' && Number.isFinite(lastActivityAt) ? lastActivityAt : 0
      });
    }
    return chats.sort((a: OrcaBotChat, b: OrcaBotChat) => b.lastActivityAt - a.lastActivityAt);
  }

  static chatRoute(hostId: string, bot: OrcaBot, chat: OrcaBotChat): NativeChatRouteParams {
    const folderId = bot.folderWorkspaceId;
    const worktreeId = !folderId || folderId.startsWith('folder:') ? folderId : `folder:${folderId}`;
    const isHome = chat.sessionId === bot.homeSessionId;
    return {
      hostId,
      kind: 'agent-chat',
      title: chat.title,
      worktreeId,
      worktreeSelector: worktreeId,
      worktreeName: bot.name,
      worktreePath: '',
      repoName: '',
      sessionId: chat.sessionId,
      terminalHandle: '',
      tabId: `agent-session:${chat.sessionId}`,
      agent: isHome && bot.homeAgent ? bot.homeAgent : bot.agent
    };
  }
}
