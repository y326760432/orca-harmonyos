import { OrcaRpcClient, RpcResponse } from '../transport/rpc/OrcaRpcClient';

export interface BotReviewAttachment {
  path: string;
  name: string;
}

export interface BotReviewCard {
  uid: string;
  questionId: string;
  title: string;
  description: string;
  question: string;
  replies: string[];
  attachments: BotReviewAttachment[];
  singleAnswer: boolean;
}

export interface BotReviewCatalog {
  cards: BotReviewCard[];
  canAnswer: boolean;
}

function record(value: Object | undefined): Record<string, Object> | null {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, Object> : null;
}

function text(value: Object | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

export class OrcaBotReviewService {
  static readonly unsupported: string = '此主机版本不支持移动端安全提交审核';
  static readonly expired: string = '这条审核问题已变更，请刷新后查看';

  private static result(response: RpcResponse): Record<string, Object> {
    if (!response.ok) {
      const code = response.error?.code || '';
      if (code === 'method_not_found' || code === 'unknown_method' ||
        /^(unknown|unsupported) (rpc )?method/i.test(response.error?.message || '')) {
        throw new Error(OrcaBotReviewService.unsupported);
      }
      if (code === 'item_changed' || code === 'item_not_found' || code === 'not_found') {
        throw new Error(OrcaBotReviewService.expired);
      }
      if (code === 'permission_denied' || code === 'forbidden') {
        throw new Error('当前配对无权操作此 Bot 的审核');
      }
      throw new Error('主机未确认此操作，请重试');
    }
    const result = record(response.result);
    if (!result) {
      throw new Error('主机返回的审核数据无效');
    }
    return result;
  }

  static async list(rpc: OrcaRpcClient, botId: string, homeSessionId: string,
    confirmPending: boolean = false): Promise<BotReviewCatalog> {
    const response = await rpc.sendRequest('bots.items.owner.list', {
      'botId': botId,
      'chatId': homeSessionId,
      'closedLimit': 1
    } as Record<string, Object>);
    const rows = OrcaBotReviewService.result(response)['items'];
    if (!Array.isArray(rows)) {
      throw new Error('主机返回的审核列表无效');
    }
    const cards: BotReviewCard[] = [];
    const seen = new Set<string>();
    for (const row of rows as Object[]) {
      const card = OrcaBotReviewService.parseCard(row, botId, homeSessionId);
      if (card && !seen.has(card.uid)) {
        seen.add(card.uid);
        cards.push(card);
      }
    }
    let canAnswer = false;
    if (cards.length > 0 || confirmPending) {
      const status = await rpc.sendRequest('status.get', null).catch(() => null);
      const capabilities = status?.ok ? record(status.result)?.['capabilities'] : undefined;
      canAnswer = Array.isArray(capabilities) &&
        capabilities.includes('bots.item-comment-request-id.v1') &&
        capabilities.includes('bots.item-comment-question-id.v1');
    }
    return { cards, canAnswer };
  }

  private static parseCard(row: Object, botId: string, homeSessionId: string): BotReviewCard | null {
    const item = record(row);
    if (!item || item['status'] !== 'needs_you' || record(item['owner'])?.['botId'] !== botId) {
      return null;
    }
    const chat = record(item['chat']);
    if (chat?.['kind'] !== 'home' || chat['gone'] === true || chat['id'] !== homeSessionId) {
      return null;
    }
    const ask = record(item['question']);
    const uid = text(item['uid']);
    const questionId = text(ask?.['eventId']);
    if (!uid || !/^e[1-9]\d*$/.test(questionId)) {
      return null;
    }
    const decisions = ask?.['decisions'];
    const replies: string[] = [];
    let singleAnswer = !Array.isArray(decisions) || decisions.length === 0;
    let question = text(ask?.['text']);
    if (Array.isArray(decisions) && decisions.length === 1) {
      const decision = record((decisions as Object[])[0]);
      singleAnswer = decision !== null && decision['multi'] !== true;
      const options = decision?.['replies'];
      if (singleAnswer && Array.isArray(options)) {
        for (const row of options as Object[]) {
          const label = text(record(row)?.['label']);
          if (label && !replies.includes(label)) {
            replies.push(label);
          }
        }
      }
    }
    let description = text(item['description']);
    const attachments: BotReviewAttachment[] = [];
    question = OrcaBotReviewService.extractHtml(question, attachments);
    description = OrcaBotReviewService.extractHtml(description, attachments);
    return {
      uid, questionId, title: text(item['title']) || '待审核',
      description, question, replies, attachments, singleAnswer
    };
  }

  private static extractHtml(value: string, attachments: BotReviewAttachment[]): string {
    const tokens = /@"([^"\r\n]+)"|@'([^'\r\n]+)'|@([^\s`<>]+)|\[([^\]\r\n]+)\]\(([^)\r\n]+)\)/g;
    return value.replace(tokens, (token: string, quoted: string, single: string, plain: string,
      label: string, linked: string): string => {
      const path = (quoted || single || plain || linked || '').trim();
      if (!OrcaBotReviewService.isPreviewPath(path)) {
        return token;
      }
      if (!attachments.some((file: BotReviewAttachment) => file.path === path) && attachments.length < 10) {
        const name = path.split(/[\\/]/).pop() || label || '原型';
        attachments.push({ path, name });
      }
      return '';
    }).trim();
  }

  static isStoredAttachment(path: string): boolean {
    return /^(?:\/|[a-z]:[\\/])/i.test(path) &&
      /[\\/]agent-session-attachments[\\/][\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}[\\/][^\\/]+$/i.test(path);
  }

  static isPreviewPath(path: string): boolean {
    if (!/\.html?$/i.test(path) || /[%?#\x00-\x1f]/.test(path) || path.split(/[\\/]/).includes('..')) {
      return false;
    }
    return OrcaBotReviewService.isStoredAttachment(path) ||
      (!/^[\\/~]/.test(path) && !path.includes(':'));
  }

  static async answer(rpc: OrcaRpcClient, botId: string, card: BotReviewCard,
    answer: string, requestId: string): Promise<string> {
    const response = await rpc.sendRequest('bots.items.owner.comment', {
      'botId': botId,
      'item': card.uid,
      'questionId': card.questionId,
      'text': answer,
      'requestId': requestId
    } as Record<string, Object>);
    const eventId = text(OrcaBotReviewService.result(response)['eventId']);
    if (!/^e[1-9]\d*$/.test(eventId)) {
      throw new Error('主机尚未确认审核结果，请刷新或重试');
    }
    return eventId;
  }
}
