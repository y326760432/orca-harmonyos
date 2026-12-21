import { NativeChatRouteParams } from './OrcaModels';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';

export interface OrcaBot {
  id: string;
  name: string;
  agent: string;
  homeAgent: string;
  homeSessionId: string;
  folderWorkspaceId: string;
}

export interface OrcaBotsCatalog {
  enabled: boolean;
  bots: OrcaBot[];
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
    const enabled = result?.['botsEnabled'] !== false;
    const rows = result?.['bots'];
    if (!Array.isArray(rows)) {
      if (!enabled) {
        return { enabled: false, bots: [] };
      }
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
        folderWorkspaceId: readText(bot['folderWorkspaceId'])
      });
    }
    return { enabled, bots };
  }

  static homeChatRoute(hostId: string, bot: OrcaBot): NativeChatRouteParams {
    const worktreeId = OrcaBotsService.workspaceKey(bot);
    return {
      hostId,
      kind: 'agent-chat',
      title: bot.name,
      worktreeId,
      worktreeSelector: worktreeId,
      worktreeName: bot.name,
      worktreePath: '',
      repoName: '',
      sessionId: bot.homeSessionId,
      terminalHandle: '',
      tabId: `agent-session:${bot.homeSessionId}`,
      agent: bot.homeAgent || bot.agent,
      botHomeSession: true,
      botId: bot.id,
      botName: bot.name
    };
  }

  static workspaceKey(bot: OrcaBot): string {
    const folderId = bot.folderWorkspaceId;
    return !folderId || folderId.startsWith('folder:') ? folderId : `folder:${folderId}`;
  }

  static async readChatTitle(rpc: OrcaRpcClient, botId: string, sessionId: string,
    requireResponse: boolean = false): Promise<string | null> {
    const response = await rpc.sendRequest('bots.chats', {
      'botId': botId,
      'all': true
    } as Record<string, Object>);
    if (!response.ok && requireResponse) {
      throw new Error(response.error?.message || '无法读取 Bot 会话');
    }
    const rows = response.ok ? asRecord(response.result)?.['chats'] : undefined;
    if (!Array.isArray(rows) && requireResponse) {
      throw new Error('主机返回的 Bot 会话列表无效');
    }
    if (Array.isArray(rows)) {
      for (const row of rows as Object[]) {
        const chat = asRecord(row);
        if (chat && (chat['id'] === `chat:${sessionId}` || chat['id'] === sessionId)) {
          return readText(chat['title']);
        }
      }
    }
    return null;
  }
}
