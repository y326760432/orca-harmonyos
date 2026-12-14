import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { fromBase64, utf8Decode } from '../transport/crypto/CryptoPrimitives';
import { FilePreviewService } from './FilePreviewService';
import { ImagePreviewCache } from './ImagePreviewCache';

export type InlineVisualLoadState = 'idle' | 'loading' | 'ready' | 'empty' | 'error';

export interface CachedInlineVisual {
  key: string;
  kind: 'svg' | 'visual';
  state: InlineVisualLoadState;
  content: string;
  resolvedPath: string;
  aspectRatio: number;
  errorMessage: string;
}

function asRecord(val: Object | undefined | null): Record<string, Object> | null {
  if (val !== undefined && val !== null && typeof val === 'object' && !Array.isArray(val)) {
    return val as Record<string, Object>;
  }
  return null;
}

function getStr(rec: Record<string, Object> | null, key: string): string {
  if (!rec) {
    return '';
  }
  const v = rec[key];
  return typeof v === 'string' ? v : '';
}

function safeDecodeUriComponent(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

/**
 * In-memory cache & multi-strategy loader for inline `.svg` graphics and `::orca-visual`
 * interactive HTML canvases rendered inside native chat messages.
 */
export class InlineVisualCache {
  private static cache: Map<string, CachedInlineVisual> = new Map();
  private static inFlight: Map<string, Promise<CachedInlineVisual>> = new Map();

  static isSvgUrlOrPath(rawUrl: string): boolean {
    let trimmed = (rawUrl || '').trim();
    if (trimmed.length === 0) {
      return false;
    }
    if (trimmed.startsWith('<') && trimmed.endsWith('>') && trimmed.length > 2) {
      trimmed = trimmed.slice(1, trimmed.length - 1).trim();
    }
    const lower = trimmed.toLowerCase();
    if (lower.startsWith('data:image/svg+xml')) {
      return true;
    }
    const clean = lower.split('#')[0].split('?')[0];
    return clean.endsWith('.svg');
  }

  static svgCacheKey(rawUrl: string, worktreePath: string = ''): string {
    const norm = ImagePreviewCache.normalizeImageTarget(rawUrl, worktreePath);
    return norm.length > 0 ? `svg::${norm}` : '';
  }

  static visualCacheKey(sessionId: string, file: string): string {
    const cleanFile = (file || '').trim();
    if (cleanFile.length === 0) {
      return '';
    }
    return `visual::${sessionId || '_'}::${cleanFile}`;
  }

  static getSvg(rawUrl: string, worktreePath: string = ''): CachedInlineVisual | undefined {
    const key = InlineVisualCache.svgCacheKey(rawUrl, worktreePath);
    if (key.length === 0) {
      return undefined;
    }
    return InlineVisualCache.cache.get(key);
  }

  static getVisual(sessionId: string, file: string): CachedInlineVisual | undefined {
    const key = InlineVisualCache.visualCacheKey(sessionId, file);
    if (key.length === 0) {
      return undefined;
    }
    return InlineVisualCache.cache.get(key);
  }

  static clearEntry(key: string): void {
    if (key.length > 0) {
      InlineVisualCache.cache.delete(key);
    }
  }

  static hasRenderableSvg(raw: string): boolean {
    const trimmed = (raw || '').trim();
    return trimmed.length > 0 && /<svg[\s>]/i.test(trimmed);
  }

  static parseSvgAspectRatio(svgSource: string): number {
    const openMatch = /<svg\b[^>]*>/i.exec(svgSource);
    if (!openMatch) {
      return 16 / 9;
    }
    const tag = openMatch[0];
    const vbMatch = /\bviewBox\s*=\s*["']\s*([+-]?[\d.]+)[,\s]+([+-]?[\d.]+)[,\s]+([+-]?[\d.]+)[,\s]+([+-]?[\d.]+)\s*["']/i.exec(tag);
    if (vbMatch) {
      const w = parseFloat(vbMatch[3]);
      const h = parseFloat(vbMatch[4]);
      if (Number.isFinite(w) && Number.isFinite(h) && w > 0 && h > 0) {
        return Math.max(0.6, Math.min(2.6, w / h));
      }
    }
    const wMatch = /\bwidth\s*=\s*["']\s*([\d.]+)(?:px)?\s*["']/i.exec(tag);
    const hMatch = /\bheight\s*=\s*["']\s*([\d.]+)(?:px)?\s*["']/i.exec(tag);
    if (wMatch && hMatch) {
      const w = parseFloat(wMatch[1]);
      const h = parseFloat(hMatch[1]);
      if (Number.isFinite(w) && Number.isFinite(h) && w > 0 && h > 0) {
        return Math.max(0.6, Math.min(2.6, w / h));
      }
    }
    return 16 / 9;
  }

  static wrapSvgForInlineWeb(svgSource: string, isDark: boolean): string {
    const bg = isDark ? '#141A24' : '#FFFFFF';
    return `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><style>*{box-sizing:border-box}html,body{margin:0;padding:8px;width:100%;height:100%;overflow:hidden;background:${bg};display:flex;align-items:center;justify-content:center;}svg{display:block;width:100%;height:auto;max-width:100%;max-height:100%;}</style></head><body>${svgSource}</body></html>`;
  }

  static prepareVisualHtmlForInlineWeb(rawHtml: string, isDark: boolean): string {
    const trimmed = rawHtml.trim();
    const lower = trimmed.toLowerCase();
    const viewportTag = '<meta name="viewport" content="width=device-width,initial-scale=1.0">';
    const mobileStyle = '<style data-orca-inline>html,body{margin:0;max-width:100%;overflow-x:hidden;}svg{max-width:100%;height:auto;}</style>';
    if (lower.includes('<html') || lower.includes('<!doctype')) {
      let out = rawHtml;
      if (!lower.includes('viewport')) {
        const headMatch = /<head\b[^>]*>/i.exec(out);
        if (headMatch && headMatch.index !== undefined) {
          const pos = headMatch.index + headMatch[0].length;
          out = `${out.slice(0, pos)}${viewportTag}${mobileStyle}${out.slice(pos)}`;
        } else {
          const htmlMatch = /<html\b[^>]*>/i.exec(out);
          if (htmlMatch && htmlMatch.index !== undefined) {
            const pos = htmlMatch.index + htmlMatch[0].length;
            out = `${out.slice(0, pos)}<head><meta charset="utf-8">${viewportTag}${mobileStyle}</head>${out.slice(pos)}`;
          }
        }
      } else {
        const headClose = /<\/head>/i.exec(out);
        if (headClose && headClose.index !== undefined) {
          out = `${out.slice(0, headClose.index)}${mobileStyle}${out.slice(headClose.index)}`;
        }
      }
      return out;
    }
    const bg = isDark ? '#0D1117' : '#FFFFFF';
    const fg = isDark ? '#E6EDF3' : '#111827';
    return `<!doctype html><html><head><meta charset="utf-8">${viewportTag}<style>html,body{margin:0;padding:8px;background:${bg};color:${fg};font-family:-apple-system,BlinkMacSystemFont,sans-serif;overflow-x:hidden;}svg{max-width:100%;height:auto;display:block;}</style></head><body>${rawHtml}</body></html>`;
  }

  private static decodeInlineDataSvg(rawUrl: string): string {
    const commaIdx = rawUrl.indexOf(',');
    if (commaIdx < 0) {
      return '';
    }
    const header = rawUrl.slice(0, commaIdx).toLowerCase();
    const body = rawUrl.slice(commaIdx + 1);
    if (header.includes(';base64')) {
      try {
        return utf8Decode(fromBase64(body.replace(/\s+/g, '')));
      } catch {
        return '';
      }
    }
    return safeDecodeUriComponent(body);
  }

  static async fetchSvg(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    sessionId: string,
    rawUrl: string,
    forceRetry: boolean = false
  ): Promise<CachedInlineVisual> {
    const key = InlineVisualCache.svgCacheKey(rawUrl, worktreePath);
    if (key.length === 0) {
      return {
        key: '',
        kind: 'svg',
        state: 'error',
        content: '',
        resolvedPath: rawUrl,
        aspectRatio: 16 / 9,
        errorMessage: '无效的 SVG 路径'
      };
    }

    const existing = InlineVisualCache.cache.get(key);
    if (!forceRetry && existing && (existing.state === 'ready' || existing.state === 'empty' || existing.state === 'error')) {
      return existing;
    }

    const running = InlineVisualCache.inFlight.get(key);
    if (running) {
      return running;
    }

    const trimmed = rawUrl.trim();
    if (trimmed.toLowerCase().startsWith('data:image/svg+xml')) {
      const svgText = InlineVisualCache.decodeInlineDataSvg(trimmed);
      const entry: CachedInlineVisual = InlineVisualCache.hasRenderableSvg(svgText)
        ? {
            key,
            kind: 'svg',
            state: 'ready',
            content: svgText,
            resolvedPath: 'inline.svg',
            aspectRatio: InlineVisualCache.parseSvgAspectRatio(svgText),
            errorMessage: ''
          }
        : {
            key,
            kind: 'svg',
            state: 'empty',
            content: svgText,
            resolvedPath: 'inline.svg',
            aspectRatio: 16 / 9,
            errorMessage: 'SVG 内容为空或无法渲染'
          };
      InlineVisualCache.cache.set(key, entry);
      return entry;
    }

    InlineVisualCache.cache.set(key, {
      key,
      kind: 'svg',
      state: 'loading',
      content: '',
      resolvedPath: rawUrl,
      aspectRatio: 16 / 9,
      errorMessage: ''
    });

    const task = InlineVisualCache.fetchSvgInternal(
      key,
      rpc,
      worktreeSelector,
      worktreePath,
      sessionId,
      rawUrl
    )
      .then((res: CachedInlineVisual) => {
        InlineVisualCache.cache.set(key, res);
        return res;
      })
      .finally(() => {
        InlineVisualCache.inFlight.delete(key);
      });

    InlineVisualCache.inFlight.set(key, task);
    return task;
  }

  private static async fetchSvgInternal(
    key: string,
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    sessionId: string,
    rawUrl: string
  ): Promise<CachedInlineVisual> {
    const parsed = FilePreviewService.parseLink(rawUrl, '', worktreePath);
    let textContent = '';
    let resolvedPath = parsed.hostPath || rawUrl;
    let errorMessage = '';

    try {
      const res = await FilePreviewService.loadRemoteFileContent(
        rpc,
        worktreeSelector,
        worktreePath,
        parsed,
        sessionId
      );
      if (res.ok) {
        textContent = res.content;
        if (res.resolvedPath.length > 0) {
          resolvedPath = res.resolvedPath;
        }
      } else {
        errorMessage = res.errorMessage;
      }
    } catch (e) {
      errorMessage = (e as Error).message;
    }

    // Fallback: try agentSessionAttachment.read (returns base64/dataUrl for uploaded SVG attachments)
    if (textContent.length === 0 && parsed.hostPath.length > 0) {
      try {
        const resp = await rpc.sendRequest('agentSessionAttachment.read', {
          'path': parsed.hostPath
        } as Record<string, Object>, 15000);
        if (resp.ok) {
          const rec = asRecord(resp.result);
          const raw =
            getStr(rec, 'content') ||
            getStr(rec, 'dataUrl') ||
            getStr(rec, 'base64') ||
            getStr(rec, 'data');
          if (raw.trim().startsWith('<svg') || raw.trim().startsWith('<?xml')) {
            textContent = raw;
          } else if (raw.startsWith('data:image/svg+xml')) {
            textContent = InlineVisualCache.decodeInlineDataSvg(raw);
          } else if (raw.length > 0) {
            try {
              textContent = utf8Decode(fromBase64(raw.replace(/\s+/g, '')));
            } catch {
              // ignore
            }
          }
        }
      } catch {
        // ignore
      }
    }

    if (textContent.length === 0 && errorMessage.length > 0) {
      hilog.warn(0xFF00, 'OrcaVisual', 'Failed loading inline SVG %{public}s: %{public}s', rawUrl, errorMessage);
      return {
        key,
        kind: 'svg',
        state: 'error',
        content: '',
        resolvedPath,
        aspectRatio: 16 / 9,
        errorMessage
      };
    }

    if (!InlineVisualCache.hasRenderableSvg(textContent)) {
      return {
        key,
        kind: 'svg',
        state: 'empty',
        content: textContent,
        resolvedPath,
        aspectRatio: 16 / 9,
        errorMessage: 'SVG 内容为空或无法渲染'
      };
    }

    return {
      key,
      kind: 'svg',
      state: 'ready',
      content: textContent,
      resolvedPath,
      aspectRatio: InlineVisualCache.parseSvgAspectRatio(textContent),
      errorMessage: ''
    };
  }

  static async fetchVisual(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    sessionId: string,
    file: string,
    forceRetry: boolean = false
  ): Promise<CachedInlineVisual> {
    const cleanFile = (file || '').trim();
    const key = InlineVisualCache.visualCacheKey(sessionId, cleanFile);
    if (key.length === 0) {
      return {
        key: '',
        kind: 'visual',
        state: 'error',
        content: '',
        resolvedPath: cleanFile,
        aspectRatio: 16 / 9,
        errorMessage: '无效的画布文件'
      };
    }

    const existing = InlineVisualCache.cache.get(key);
    if (!forceRetry && existing && (existing.state === 'ready' || existing.state === 'empty' || existing.state === 'error')) {
      return existing;
    }

    const running = InlineVisualCache.inFlight.get(key);
    if (running) {
      return running;
    }

    InlineVisualCache.cache.set(key, {
      key,
      kind: 'visual',
      state: 'loading',
      content: '',
      resolvedPath: cleanFile,
      aspectRatio: 16 / 9,
      errorMessage: ''
    });

    const task = InlineVisualCache.fetchVisualInternal(
      key,
      rpc,
      worktreeSelector,
      worktreePath,
      sessionId,
      cleanFile
    )
      .then((res: CachedInlineVisual) => {
        InlineVisualCache.cache.set(key, res);
        return res;
      })
      .finally(() => {
        InlineVisualCache.inFlight.delete(key);
      });

    InlineVisualCache.inFlight.set(key, task);
    return task;
  }

  private static async fetchVisualInternal(
    key: string,
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    sessionId: string,
    file: string
  ): Promise<CachedInlineVisual> {
    let htmlContent = '';
    let errorMessage = '';

    // 1. Primary: agentSession.readVisual (Orca desktop inline visual store)
    if (sessionId.length > 0) {
      try {
        const resp = await rpc.sendRequest('agentSession.readVisual', {
          'sessionId': sessionId,
          'file': file
        } as Record<string, Object>, 20000);
        if (resp.ok) {
          const rec = asRecord(resp.result);
          const candidate = getStr(rec, 'html') || getStr(rec, 'content');
          if (candidate.length > 0) {
            htmlContent = candidate;
          }
        } else if (resp.error) {
          errorMessage = resp.error.message;
        }
      } catch (e) {
        errorMessage = (e as Error).message;
        hilog.warn(0xFF00, 'OrcaVisual', 'agentSession.readVisual(%{public}s) failed: %{public}s', file, errorMessage);
      }
    }

    // 2. Fallback: load via workspace/remote file reader
    if (htmlContent.length === 0) {
      try {
        const parsed = FilePreviewService.parseLink(file, file, worktreePath);
        const res = await FilePreviewService.loadRemoteFileContent(
          rpc,
          worktreeSelector,
          worktreePath,
          parsed,
          sessionId
        );
        if (res.ok && res.content.length > 0) {
          htmlContent = res.content;
        } else if (errorMessage.length === 0 && res.errorMessage.length > 0) {
          errorMessage = res.errorMessage;
        }
      } catch (e) {
        if (errorMessage.length === 0) {
          errorMessage = (e as Error).message;
        }
      }
    }

    if (htmlContent.trim().length === 0) {
      if (errorMessage.length > 0) {
        return {
          key,
          kind: 'visual',
          state: 'error',
          content: '',
          resolvedPath: file,
          aspectRatio: 16 / 9,
          errorMessage
        };
      }
      return {
        key,
        kind: 'visual',
        state: 'empty',
        content: '',
        resolvedPath: file,
        aspectRatio: 16 / 9,
        errorMessage: '画布内容为空'
      };
    }

    return {
      key,
      kind: 'visual',
      state: 'ready',
      content: htmlContent,
      resolvedPath: file,
      aspectRatio: 16 / 9,
      errorMessage: ''
    };
  }
}
