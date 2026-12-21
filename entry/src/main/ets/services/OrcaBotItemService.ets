import { BotItemRouteParams } from './OrcaModels';
import { OrcaBot, OrcaBotsService } from './OrcaBotsService';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';

export interface BotItemDetails {
  botName: string;
  title: string;
  status: string;
  description: string;
}

function record(value: Object | undefined): Record<string, Object> | null {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, Object> : null;
}

function text(value: Object | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

export class OrcaBotItemService {
  static readonly offline: string = '主机未连接，请连接后重试。';
  static readonly failed: string = '读取任务失败，请重试。';
  static readonly unsupported: string = '此主机版本不支持手机查看任务。请在桌面 Orca 中打开原链接。';
  static readonly disabled: string = '此主机未启用 Bots。请在桌面 Orca 中打开原链接。';
  static readonly unavailable: string = '当前 Bot 无法查看此任务。请在桌面 Orca 中打开原链接。';
  static readonly noChatScope: string = '当前会话无法确定任务所属的 Bot。请在桌面 Orca 中打开原链接。';

  static parseLink(url: string): string {
    const match = /^item:([1-9][0-9]{0,9})$/.exec(url);
    return match && match[0] === url ? match[1] : '';
  }

  private static isUnsupported(code: string, message: string): boolean {
    return code === 'method_not_found' || code === 'unknown_method' ||
      /^(?:unknown|unsupported) (?:rpc )?method/i.test(message);
  }

  private static statusLabel(status: Object | undefined): string {
    switch (status) {
      case 'planned': return '待开始';
      case 'working': return '进行中';
      case 'waiting': return '等待中';
      case 'needs_you': return '待你处理';
      case 'done': return '已完成';
      case 'canceled': return '已取消';
      default: return '状态未知';
    }
  }

  private static async sourceBot(rpc: OrcaRpcClient, source: BotItemRouteParams): Promise<OrcaBot> {
    const catalog = await OrcaBotsService.list(rpc);
    if (!catalog.enabled) {
      throw new Error(OrcaBotItemService.disabled);
    }
    const home = catalog.bots.filter((bot: OrcaBot) => bot.homeSessionId === source.sessionId);
    if (home.length === 1) {
      return home[0];
    }
    if (home.length === 0) {
      const candidates = catalog.bots.filter((bot: OrcaBot) => {
        const key = OrcaBotsService.workspaceKey(bot);
        return key.length > 0 && (key === source.worktreeId || key === source.worktreeSelector);
      });
      if (candidates.length === 1 &&
        (await OrcaBotsService.readChatTitle(rpc, candidates[0].id, source.sessionId, true)) !== null) {
        return candidates[0];
      }
    }
    throw new Error(OrcaBotItemService.noChatScope);
  }

  static async read(rpc: OrcaRpcClient, capabilities: string[], source: BotItemRouteParams): Promise<BotItemDetails> {
    const generation = rpc.getSnapshot().generation;
    if (capabilities.length > 0 && !capabilities.includes('bots.items.v1')) {
      throw new Error(OrcaBotItemService.unsupported);
    }
    let bot: OrcaBot;
    try {
      bot = await OrcaBotItemService.sourceBot(rpc, source);
    } catch (err) {
      const message = (err as Error).message;
      if (OrcaBotItemService.isUnsupported('', message)) {
        throw new Error(OrcaBotItemService.unsupported);
      }
      throw new Error(message === OrcaBotItemService.noChatScope || message === OrcaBotItemService.disabled
        ? message : OrcaBotItemService.failed);
    }
    if (rpc.getSnapshot().generation !== generation) {
      throw new Error(OrcaBotItemService.offline);
    }
    const response = await rpc.sendRequest('bots.items.owner.show', {
      'botId': bot.id,
      'item': source.itemNumber,
      'newest': true
    } as Record<string, Object>);
    if (rpc.getSnapshot().generation !== generation) {
      throw new Error(OrcaBotItemService.offline);
    }
    if (!response.ok) {
      const code = response.error?.code || '';
      if (OrcaBotItemService.isUnsupported(code, response.error?.message || '')) {
        throw new Error(OrcaBotItemService.unsupported);
      }
      if (['not_found', 'item_not_found', 'permission_denied', 'forbidden', 'unauthorized', 'not_owner'].includes(code)) {
        throw new Error(OrcaBotItemService.unavailable);
      }
      throw new Error(OrcaBotItemService.failed);
    }
    const item = record(record(response.result)?.['item']);
    if (!item || item['number'] !== Number(source.itemNumber) || !text(item['uid']) ||
      record(item['owner'])?.['botId'] !== bot.id || !text(item['title'])) {
      throw new Error(OrcaBotItemService.unavailable);
    }
    return {
      botName: bot.name,
      title: text(item['title']),
      status: OrcaBotItemService.statusLabel(item['status']),
      description: text(item['description'])
    };
  }
}
