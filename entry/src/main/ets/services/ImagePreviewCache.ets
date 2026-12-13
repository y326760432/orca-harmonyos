import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { fromBase64, sha256, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';

/**
 * Disk + memory cache for chat image previews fetched via
 * `agentSessionAttachment.read` / `files.readChatImage` (or cached directly on upload).
 */
export class ImagePreviewCache {
  private static memCache: Map<string, string> = new Map();
  private static inFlight: Map<string, Promise<string>> = new Map();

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
    if (m.includes('jpeg') || m.includes('jpg')) {
      return '.jpg';
    }
    const lower = hostPath.toLowerCase();
    const exts: string[] = ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.heic'];
    for (let i = 0; i < exts.length; i++) {
      if (lower.endsWith(exts[i])) {
        return exts[i];
      }
    }
    return '.jpg';
  }

  private static cacheFilePath(context: common.Context, hostPath: string, mimeType: string = ''): string {
    const dir = ImagePreviewCache.ensureCacheDir(context);
    const key = toHex(sha256(utf8Encode(hostPath))).slice(0, 32);
    const ext = ImagePreviewCache.extensionFromPathOrMime(hostPath, mimeType);
    return `${dir}/${key}${ext}`;
  }

  /**
   * Synchronous lookup of an already cached image preview (`file://...` URI or empty string).
   */
  static getCachedUri(context: common.Context, hostPath: string): string {
    if (!hostPath || hostPath.length === 0) {
      return '';
    }
    const mem = ImagePreviewCache.memCache.get(hostPath);
    if (mem && mem.length > 0) {
      return mem;
    }
    const candidate = ImagePreviewCache.cacheFilePath(context, hostPath);
    try {
      if (fs.accessSync(candidate)) {
        const uri = `file://${candidate}`;
        ImagePreviewCache.memCache.set(hostPath, uri);
        return uri;
      }
    } catch {
      // ignore
    }
    return '';
  }

  /**
   * Copies a just-uploaded local sandbox image into the preview cache keyed by its Mac host path.
   */
  static cacheUploadedLocalFile(context: common.Context, hostPath: string, localFilePath: string): string {
    if (!hostPath || !localFilePath) {
      return '';
    }
    try {
      const dstPath = ImagePreviewCache.cacheFilePath(context, hostPath);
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
      ImagePreviewCache.memCache.set(hostPath, uri);
      return uri;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'cacheUploadedLocalFile failed: %{public}s', (e as Error).message);
      return localFilePath.startsWith('/') ? `file://${localFilePath}` : localFilePath;
    }
  }

  /**
   * Fetches an image preview from the paired Orca desktop host via `agentSessionAttachment.read`
   * (falling back to `files.readChatImage`) and persists it to local disk cache.
   */
  static async fetchPreviewUri(
    context: common.Context,
    rpc: OrcaRpcClient,
    hostPath: string,
    worktreeSelector: string
  ): Promise<string> {
    if (!hostPath || hostPath.length === 0) {
      return '';
    }
    if (hostPath.startsWith('http://') || hostPath.startsWith('https://') || hostPath.startsWith('data:image/')) {
      return hostPath;
    }

    const cached = ImagePreviewCache.getCachedUri(context, hostPath);
    if (cached.length > 0) {
      return cached;
    }

    const existing = ImagePreviewCache.inFlight.get(hostPath);
    if (existing) {
      return existing;
    }

    const task = ImagePreviewCache.fetchInternal(context, rpc, hostPath, worktreeSelector)
      .finally(() => {
        ImagePreviewCache.inFlight.delete(hostPath);
      });
    ImagePreviewCache.inFlight.set(hostPath, task);
    return task;
  }

  private static async fetchInternal(
    context: common.Context,
    rpc: OrcaRpcClient,
    hostPath: string,
    worktreeSelector: string
  ): Promise<string> {
    let rawContent = '';
    let mimeType = '';

    // 1. Primary: agentSessionAttachment.read
    try {
      const resp = await rpc.sendRequest('agentSessionAttachment.read', {
        'path': hostPath
      } as Record<string, Object>, 20000);
      if (resp.ok && resp.result && typeof resp.result === 'object') {
        const rec = resp.result as Record<string, Object>;
        if (typeof rec['content'] === 'string' && (rec['content'] as string).length > 0) {
          rawContent = rec['content'] as string;
          mimeType = typeof rec['mimeType'] === 'string' ? (rec['mimeType'] as string) : '';
        }
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'agentSessionAttachment.read failed: %{public}s', (e as Error).message);
    }

    // 2. Fallback: files.readChatImage
    if (rawContent.length === 0 && worktreeSelector.length > 0) {
      try {
        const resp = await rpc.sendRequest('files.readChatImage', {
          'worktree': worktreeSelector,
          'path': hostPath
        } as Record<string, Object>, 20000);
        if (resp.ok && resp.result && typeof resp.result === 'object') {
          const rec = resp.result as Record<string, Object>;
          if (typeof rec['content'] === 'string' && (rec['content'] as string).length > 0) {
            rawContent = rec['content'] as string;
            mimeType = typeof rec['mimeType'] === 'string' ? (rec['mimeType'] as string) : '';
          }
        }
      } catch (e) {
        hilog.warn(0xFF00, 'OrcaImg', 'files.readChatImage failed: %{public}s', (e as Error).message);
      }
    }

    if (rawContent.length === 0) {
      return '';
    }

    // Strip data URL prefix if present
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

    try {
      const bytes = fromBase64(b64);
      if (bytes.byteLength === 0) {
        return '';
      }
      const dstPath = ImagePreviewCache.cacheFilePath(context, hostPath, mimeType);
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
      ImagePreviewCache.memCache.set(hostPath, uri);
      hilog.info(0xFF00, 'OrcaImg', 'Cached preview (%{public}d bytes) -> %{public}s', bytes.byteLength, dstPath);
      return uri;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaImg', 'Failed decoding/caching preview: %{public}s', (e as Error).message);
      return '';
    }
  }
}
