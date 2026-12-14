import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { fromBase64, sha256, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';

interface ExtractedImagePayload {
  rawContent: string;
  mimeType: string;
}

const IMAGE_EXTS: string[] = [
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.heic', '.heif', '.avif', '.ico', '.tiff', '.tif'
];

function safeDecodeUri(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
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

function getBool(rec: Record<string, Object> | null, key: string): boolean {
  if (!rec) {
    return false;
  }
  const v = rec[key];
  return typeof v === 'boolean' ? v : false;
}

/**
 * Disk + memory cache for chat image previews fetched from the paired Orca desktop host
 * (via `files.readChatImage`, `agentSessionAttachment.read`, `files.resolveTerminalPath`,
 * `files.readPreview`) or decoded from inline `data:image/...` / cached on upload.
 */
export class ImagePreviewCache {
  private static memCache: Map<string, string> = new Map();
  private static inFlight: Map<string, Promise<string>> = new Map();
  private static failedKeys: Set<string> = new Set();

  static isImageUrlOrPath(rawUrl: string): boolean {
    let trimmed = (rawUrl || '').trim();
    if (trimmed.length === 0) {
      return false;
    }
    if (trimmed.startsWith('<') && trimmed.endsWith('>') && trimmed.length > 2) {
      trimmed = trimmed.slice(1, trimmed.length - 1).trim();
    }
    const lower = trimmed.toLowerCase();
    if (lower.startsWith('data:image/')) {
      return true;
    }
    const clean = lower.split('#')[0].split('?')[0];
    for (let i = 0; i < IMAGE_EXTS.length; i++) {
      if (clean.endsWith(IMAGE_EXTS[i])) {
        return true;
      }
    }
    return false;
  }

  /**
   * Normalizes an image URL / `file://` URI / Windows or POSIX path / relative path
   * into a clean canonical key & host path.
   */
  static normalizeImageTarget(rawUrl: string, worktreePath: string = ''): string {
    let target = (rawUrl || '').trim();
    if (target.length === 0) {
      return '';
    }
    if (target.startsWith('<') && target.endsWith('>') && target.length > 2) {
      target = target.slice(1, target.length - 1).trim();
    }
    if (
      (target.startsWith('"') && target.endsWith('"')) ||
      (target.startsWith('\'') && target.endsWith('\''))
    ) {
      target = target.slice(1, target.length - 1).trim();
    }
    const lower = target.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://') || lower.startsWith('data:image/')) {
      return target;
    }

    // Strip fragment/query from local file paths
    const hashIdx = target.indexOf('#');
    if (hashIdx >= 0) {
      target = target.slice(0, hashIdx);
    }
    const qIdx = target.indexOf('?');
    if (qIdx >= 0) {
      target = target.slice(0, qIdx);
    }

    // Strip file:// scheme
    if (target.toLowerCase().startsWith('file://')) {
      target = target.slice(7);
      if (target.toLowerCase().startsWith('localhost/')) {
        target = target.slice(9);
      }
      // file:///C:/Users/... -> C:/Users/...
      if (/^\/[A-Za-z]:[\/\\]/.test(target)) {
        target = target.slice(1);
      }
    }

    target = safeDecodeUri(target).replace(/\\/g, '/').trim();

    // Join relative path with worktreePath when available
    const isWinAbs = /^[A-Za-z]:\//.test(target);
    const isPosixAbs = target.startsWith('/');
    if (!isWinAbs && !isPosixAbs && !target.startsWith('~/') && worktreePath.length > 0) {
      const normWt = worktreePath.replace(/\\/g, '/').trim().replace(/\/+$/, '');
      if (normWt.length > 0) {
        const cleanRel = target.replace(/^\.\//, '');
        return `${normWt}/${cleanRel}`;
      }
    }

    return target;
  }

  private static computeRelativeToWorktree(normalizedPath: string, worktreePath: string): string {
    if (normalizedPath.length === 0) {
      return '';
    }
    const isWinAbs = /^[A-Za-z]:\//.test(normalizedPath);
    const isPosixAbs = normalizedPath.startsWith('/');
    if (!isWinAbs && !isPosixAbs && !normalizedPath.startsWith('~/')) {
      return normalizedPath.replace(/^\.\//, '');
    }
    const normWt = worktreePath.replace(/\\/g, '/').trim().replace(/\/+$/, '');
    if (normWt.length === 0) {
      return '';
    }
    const prefix = `${normWt}/`;
    if (isWinAbs || /^[A-Za-z]:\//.test(normWt)) {
      if (normalizedPath.toLowerCase().startsWith(prefix.toLowerCase())) {
        return normalizedPath.slice(prefix.length);
      }
    } else if (normalizedPath.startsWith(prefix)) {
      return normalizedPath.slice(prefix.length);
    }
    return '';
  }

  private static ensureCacheDir(context: common.Context): string {
    const dir = `${context.cacheDir}/orca-chat-images`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch {
      // ignore if exists
    }
    return dir;
  }

  private static extensionFromPathOrMime(hostPath: string, mimeType: string): string {
    const m = mimeType.toLowerCase();
    if (m.includes('png')) {
      return '.png';
    }
    if (m.includes('webp')) {
      return '.webp';
    }
    if (m.includes('gif')) {
      return '.gif';
    }
    if (m.includes('bmp')) {
      return '.bmp';
    }
    if (m.includes('heic')) {
      return '.heic';
    }
    if (m.includes('avif')) {
      return '.avif';
    }
    if (m.includes('jpeg') || m.includes('jpg')) {
      return '.jpg';
    }
    const lower = hostPath.toLowerCase().split('#')[0].split('?')[0];
    for (let i = 0; i < IMAGE_EXTS.length; i++) {
      if (lower.endsWith(IMAGE_EXTS[i])) {
        return IMAGE_EXTS[i];
      }
    }
    return '.jpg';
  }

  private static cacheFilePath(context: common.Context, cacheKey: string, mimeType: string = ''): string {
    const dir = ImagePreviewCache.ensureCacheDir(context);
    const key = toHex(sha256(utf8Encode(cacheKey))).slice(0, 32);
    const ext = ImagePreviewCache.extensionFromPathOrMime(cacheKey, mimeType);
    return `${dir}/${key}${ext}`;
  }

  private static decodeAndWriteBase64(
    context: common.Context,
    cacheKey: string,
    rawContent: string,
    mimeTypeHint: string = ''
  ): string {
    let mimeType = mimeTypeHint;
    let b64 = rawContent.trim();
    if (b64.startsWith('data:')) {
      const commaIdx = b64.indexOf(',');
      if (commaIdx > 0) {
        const header = b64.slice(5, commaIdx);
        const semiIdx = header.indexOf(';');
        if (semiIdx > 0 && mimeType.length === 0) {
          mimeType = header.slice(0, semiIdx);
        }
        b64 = b64.slice(commaIdx + 1);
      }
    }
    b64 = b64.replace(/\s+/g, '');
    if (b64.length === 0) {
      return '';
    }
    try {
      const bytes = fromBase64(b64);
      if (bytes.byteLength === 0) {
        return '';
      }
      const dstPath = ImagePreviewCache.cacheFilePath(context, cacheKey, mimeType);
      const file = fs.openSync(
        dstPath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY
      );
      try {
        const buf = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        fs.writeSync(file.fd, buf);
      } finally {
        fs.closeSync(file.fd);
      }
      const uri = `file://${dstPath}`;
      ImagePreviewCache.memCache.set(cacheKey, uri);
      ImagePreviewCache.failedKeys.delete(cacheKey);
      hilog.info(0xFF00, 'OrcaImg', 'Cached preview (%{public}d bytes) -> %{public}s', bytes.byteLength, dstPath);
      return uri;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'Failed decoding/caching preview: %{public}s', (e as Error).message);
      return '';
    }
  }

  private static extractPayload(result: Object | undefined | null): ExtractedImagePayload | null {
    if (typeof result === 'string' && result.trim().length > 0) {
      return { rawContent: result.trim(), mimeType: '' };
    }
    const rec = asRecord(result);
    if (!rec) {
      return null;
    }
    const rawContent =
      getStr(rec, 'content') ||
      getStr(rec, 'dataUrl') ||
      getStr(rec, 'base64') ||
      getStr(rec, 'data') ||
      getStr(rec, 'image');
    if (rawContent.length === 0) {
      return null;
    }
    const mimeType =
      getStr(rec, 'mimeType') ||
      getStr(rec, 'mime') ||
      getStr(rec, 'mediaType') ||
      getStr(rec, 'contentType');
    return { rawContent, mimeType };
  }

  static hasFailed(rawUrl: string, worktreePath: string = ''): boolean {
    const key = ImagePreviewCache.normalizeImageTarget(rawUrl, worktreePath);
    return key.length > 0 && ImagePreviewCache.failedKeys.has(key);
  }

  static clearFailure(rawUrl: string, worktreePath: string = ''): void {
    const key = ImagePreviewCache.normalizeImageTarget(rawUrl, worktreePath);
    if (key.length > 0) {
      ImagePreviewCache.failedKeys.delete(key);
    }
  }

  /**
   * Synchronous lookup of an already cached image preview (`file://...` or `https://...` URI, or empty string).
   */
  static getCachedUri(context: common.Context, rawUrl: string, worktreePath: string = ''): string {
    if (!rawUrl || rawUrl.length === 0) {
      return '';
    }
    const directMem = ImagePreviewCache.memCache.get(rawUrl);
    if (directMem && directMem.length > 0) {
      return directMem;
    }
    const normalized = ImagePreviewCache.normalizeImageTarget(rawUrl, worktreePath);
    if (normalized.length === 0) {
      return '';
    }
    const lower = normalized.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return normalized;
    }
    const mem = ImagePreviewCache.memCache.get(normalized);
    if (mem && mem.length > 0) {
      ImagePreviewCache.memCache.set(rawUrl, mem);
      return mem;
    }
    if (lower.startsWith('data:image/')) {
      const uri = ImagePreviewCache.decodeAndWriteBase64(context, normalized, normalized, '');
      if (uri.length > 0) {
        ImagePreviewCache.memCache.set(rawUrl, uri);
        return uri;
      }
      return normalized;
    }

    const candidate = ImagePreviewCache.cacheFilePath(context, normalized);
    try {
      if (fs.accessSync(candidate)) {
        const uri = `file://${candidate}`;
        ImagePreviewCache.memCache.set(normalized, uri);
        ImagePreviewCache.memCache.set(rawUrl, uri);
        return uri;
      }
    } catch {
      // ignore
    }

    // Also check rawUrl hash for backwards-compatible cache hits
    if (rawUrl !== normalized) {
      const legacyCandidate = ImagePreviewCache.cacheFilePath(context, rawUrl);
      try {
        if (fs.accessSync(legacyCandidate)) {
          const uri = `file://${legacyCandidate}`;
          ImagePreviewCache.memCache.set(normalized, uri);
          ImagePreviewCache.memCache.set(rawUrl, uri);
          return uri;
        }
      } catch {
        // ignore
      }
    }
    return '';
  }

  /**
   * Copies a just-uploaded local sandbox image into the preview cache keyed by its host path.
   */
  static cacheUploadedLocalFile(context: common.Context, hostPath: string, localFilePath: string): string {
    if (!hostPath || !localFilePath) {
      return '';
    }
    const normalized = ImagePreviewCache.normalizeImageTarget(hostPath);
    const cacheKey = normalized.length > 0 ? normalized : hostPath;
    try {
      const dstPath = ImagePreviewCache.cacheFilePath(context, cacheKey);
      const src = fs.openSync(localFilePath, fs.OpenMode.READ_ONLY);
      try {
        const dst = fs.openSync(
          dstPath,
          fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY
        );
        try {
          const buf = new ArrayBuffer(64 * 1024);
          let offset = 0;
          while (true) {
            const n = fs.readSync(src.fd, buf, { offset, length: 64 * 1024 });
            if (n <= 0) {
              break;
            }
            fs.writeSync(dst.fd, buf, { length: n });
            offset += n;
          }
        } finally {
          fs.closeSync(dst.fd);
        }
      } finally {
        fs.closeSync(src.fd);
      }
      const uri = `file://${dstPath}`;
      ImagePreviewCache.memCache.set(cacheKey, uri);
      ImagePreviewCache.memCache.set(hostPath, uri);
      ImagePreviewCache.failedKeys.delete(cacheKey);
      return uri;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'cacheUploadedLocalFile failed: %{public}s', (e as Error).message);
      return localFilePath.startsWith('/') ? `file://${localFilePath}` : localFilePath;
    }
  }

  /**
   * Fetches an image preview from the paired Orca desktop host via multi-strategy RPC
   * (`files.readChatImage`, `agentSessionAttachment.read`, `files.resolveTerminalPath`, `files.readPreview`)
   * and persists it to local disk cache.
   */
  static async fetchPreviewUri(
    context: common.Context,
    rpc: OrcaRpcClient,
    rawUrl: string,
    worktreeSelector: string,
    worktreePath: string = '',
    forceRetry: boolean = false
  ): Promise<string> {
    if (!rawUrl || rawUrl.length === 0) {
      return '';
    }
    const normalized = ImagePreviewCache.normalizeImageTarget(rawUrl, worktreePath);
    if (normalized.length === 0) {
      return '';
    }

    if (forceRetry) {
      ImagePreviewCache.failedKeys.delete(normalized);
    } else if (ImagePreviewCache.failedKeys.has(normalized)) {
      return '';
    }

    const cached = ImagePreviewCache.getCachedUri(context, rawUrl, worktreePath);
    if (cached.length > 0) {
      return cached;
    }

    const existing = ImagePreviewCache.inFlight.get(normalized);
    if (existing) {
      return existing;
    }

    const task = ImagePreviewCache.fetchInternal(context, rpc, rawUrl, normalized, worktreeSelector, worktreePath)
      .then((uri: string) => {
        if (uri.length > 0) {
          ImagePreviewCache.memCache.set(normalized, uri);
          ImagePreviewCache.memCache.set(rawUrl, uri);
          ImagePreviewCache.failedKeys.delete(normalized);
        } else {
          ImagePreviewCache.failedKeys.add(normalized);
        }
        return uri;
      })
      .finally(() => {
        ImagePreviewCache.inFlight.delete(normalized);
      });
    ImagePreviewCache.inFlight.set(normalized, task);
    return task;
  }

  private static async tryReadChatImage(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    pathCandidate: string
  ): Promise<ExtractedImagePayload | null> {
    if (pathCandidate.length === 0) {
      return null;
    }
    try {
      const params: Record<string, Object> = { 'path': pathCandidate };
      if (worktreeSelector.length > 0) {
        params['worktree'] = worktreeSelector;
      }
      const resp = await rpc.sendRequest('files.readChatImage', params, 20000);
      if (resp.ok) {
        return ImagePreviewCache.extractPayload(resp.result);
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'files.readChatImage(%{public}s) failed: %{public}s', pathCandidate, (e as Error).message);
    }
    return null;
  }

  private static async tryAttachmentRead(
    rpc: OrcaRpcClient,
    pathCandidate: string
  ): Promise<ExtractedImagePayload | null> {
    if (pathCandidate.length === 0) {
      return null;
    }
    try {
      const resp = await rpc.sendRequest('agentSessionAttachment.read', {
        'path': pathCandidate
      } as Record<string, Object>, 20000);
      if (resp.ok) {
        return ImagePreviewCache.extractPayload(resp.result);
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'agentSessionAttachment.read(%{public}s) failed: %{public}s', pathCandidate, (e as Error).message);
    }
    return null;
  }

  private static async fetchInternal(
    context: common.Context,
    rpc: OrcaRpcClient,
    rawUrl: string,
    normalizedPath: string,
    worktreeSelector: string,
    worktreePath: string
  ): Promise<string> {
    const candidates: string[] = [normalizedPath];
    const relPath = ImagePreviewCache.computeRelativeToWorktree(normalizedPath, worktreePath);
    if (relPath.length > 0 && !candidates.includes(relPath)) {
      candidates.push(relPath);
    }
    // Windows backslash variant (some host handlers expect native win32 separators)
    if (/^[A-Za-z]:\//.test(normalizedPath)) {
      const winPath = normalizedPath.replace(/\//g, '\\');
      if (!candidates.includes(winPath)) {
        candidates.push(winPath);
      }
    }
    if (rawUrl !== normalizedPath && !rawUrl.toLowerCase().startsWith('file://') && !candidates.includes(rawUrl)) {
      candidates.push(rawUrl);
    }

    let payload: ExtractedImagePayload | null = null;

    // 1. Primary: agentSessionAttachment.read (fast path for session attachments & brain/artifact images)
    for (let i = 0; i < candidates.length && !payload; i++) {
      payload = await ImagePreviewCache.tryAttachmentRead(rpc, candidates[i]);
    }

    // 2. Secondary: files.readChatImage (PC chat inline image reader — handles worktree + absolute host images)
    if (!payload) {
      for (let i = 0; i < candidates.length && !payload; i++) {
        payload = await ImagePreviewCache.tryReadChatImage(rpc, worktreeSelector, candidates[i]);
      }
    }

    // 3. Tertiary: files.resolveTerminalPath (cross-workspace & absolute host files outside current worktree)
    if (!payload && worktreeSelector.length > 0) {
      try {
        const resolveParams: Record<string, Object> = {
          'worktree': worktreeSelector,
          'pathText': normalizedPath,
          'crossWorkspace': true
        };
        if (worktreePath.length > 0) {
          resolveParams['cwd'] = worktreePath;
        }
        const res = await rpc.sendRequest('files.resolveTerminalPath', resolveParams, 15000);
        if (res.ok) {
          const rec = asRecord(res.result);
          if (rec && getBool(rec, 'exists') && !getBool(rec, 'isDirectory')) {
            const resolvedWtRaw = getStr(rec, 'worktree');
            const resolvedWt = resolvedWtRaw.length > 0
              ? (resolvedWtRaw.startsWith('id:') ? resolvedWtRaw : `id:${resolvedWtRaw}`)
              : worktreeSelector;
            const resolvedRel = getStr(rec, 'relativePath');
            const openTarget = asRecord(rec['openTarget']);
            const absPath = getStr(openTarget, 'absolutePath') || getStr(rec, 'absolutePath') || normalizedPath;

            if (resolvedRel.length > 0) {
              payload = await ImagePreviewCache.tryReadChatImage(rpc, resolvedWt, resolvedRel);
            }
            if (!payload && absPath.length > 0) {
              payload = await ImagePreviewCache.tryReadChatImage(rpc, resolvedWt, absPath);
            }
            if (!payload && absPath.length > 0) {
              payload = await ImagePreviewCache.tryAttachmentRead(rpc, absPath);
            }
          }
        }
      } catch (e) {
        hilog.warn(0xFF00, 'OrcaImg', 'files.resolveTerminalPath failed: %{public}s', (e as Error).message);
      }
    }

    // 4. Quaternary: files.readPreview (some hosts return image dataUrl/base64 via readPreview)
    if (!payload && worktreeSelector.length > 0 && relPath.length > 0) {
      try {
        const resp = await rpc.sendRequest('files.readPreview', {
          'worktree': worktreeSelector,
          'relativePath': relPath
        } as Record<string, Object>, 15000);
        if (resp.ok) {
          const rec = asRecord(resp.result);
          const candidatePayload = ImagePreviewCache.extractPayload(rec);
          if (candidatePayload && (candidatePayload.rawContent.startsWith('data:image/') || candidatePayload.mimeType.startsWith('image/'))) {
            payload = candidatePayload;
          }
        }
      } catch {
        // ignore
      }
    }

    if (!payload || payload.rawContent.length === 0) {
      hilog.warn(0xFF00, 'OrcaImg', 'All image read strategies failed for %{public}s', normalizedPath);
      return '';
    }

    return ImagePreviewCache.decodeAndWriteBase64(context, normalizedPath, payload.rawContent, payload.mimeType);
  }
}
