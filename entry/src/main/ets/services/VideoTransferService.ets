import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { filePreview } from '@kit.PreviewKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fromBase64, sha256, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { FilePreviewService, ParsedFileLink } from './FilePreviewService';
import { sanitizeUploadFileName } from './FileTransferService';
import { OrcaBotReviewService } from './OrcaBotReviewService';

const VIDEO_CHUNK_BYTES = 256 * 1024;
const MAX_PARALLEL_CHUNKS = 3;
const CACHE_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const CACHE_MAX_TOTAL_BYTES = 500 * 1024 * 1024;

const VIDEO_MIME_TYPES: Record<string, string> = {
  'mp4': 'video/mp4',
  'mov': 'video/quicktime',
  'm4v': 'video/x-m4v',
  'webm': 'video/webm',
  'mkv': 'video/x-matroska',
  '3gp': 'video/3gpp',
  'avi': 'video/x-msvideo'
};

export interface CachedVideo {
  path: string;
  uri: string;
  name: string;
  extension: string;
  mimeType: string;
  byteLength: number;
  resolvedPath: string;
  fromCache: boolean;
}

export interface VideoDownloadProgress {
  loadedBytes: number;
  totalBytes: number;
  percent: number;
}

export interface VideoDownloadToken {
  cancelled: boolean;
}

interface VideoSource {
  statMethod: string;
  chunkMethod: string;
  params: Record<string, Object>;
  resolvedPath: string;
}

interface CacheEntryInfo {
  path: string;
  size: number;
  mtimeMs: number;
}

export class VideoEmptyError extends Error {
  constructor() {
    super('VIDEO_EMPTY');
  }
}

export class VideoCancelledError extends Error {
  constructor() {
    super('VIDEO_CANCELLED');
  }
}

async function readResult(
  rpc: OrcaRpcClient,
  method: string,
  params: Record<string, Object>,
  timeoutMs: number = 25000
): Promise<Record<string, Object>> {
  const response = await rpc.sendRequest(method, params, timeoutMs);
  if (!response.ok || !response.result || typeof response.result !== 'object' || Array.isArray(response.result)) {
    throw new Error(response.error?.message || '主机未返回视频内容');
  }
  return response.result as Record<string, Object>;
}

function workspaceVideoSource(selector: string, relativePath: string, resolvedPath: string): VideoSource {
  return {
    statMethod: 'files.stat',
    chunkMethod: 'files.readChunk',
    params: { 'worktree': selector, 'relativePath': relativePath },
    resolvedPath
  };
}

function checkSize(size: Object | undefined): number {
  if (typeof size !== 'number' || !Number.isSafeInteger(size) || size < 0) {
    throw new Error('主机返回的视频文件大小无效');
  }
  return size;
}

function cloneParams(src: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  const keys = Object.keys(src);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    out[k] = src[k];
  }
  return out;
}

async function findVideoSource(
  rpc: OrcaRpcClient,
  link: ParsedFileLink,
  selector: string,
  worktreePath: string
): Promise<VideoSource> {
  if (OrcaBotReviewService.isStoredAttachment(link.hostPath)) {
    return {
      statMethod: '',
      chunkMethod: 'agentSessionAttachment.readTextChunk',
      params: { 'path': link.hostPath },
      resolvedPath: link.hostPath
    };
  }
  if (selector.length === 0) {
    throw new Error('缺少视频所在的工作区信息');
  }
  if (link.relativePath.length > 0 && !link.relativePath.split('/').includes('..')) {
    const direct = workspaceVideoSource(selector, link.relativePath, link.hostPath || link.relativePath);
    try {
      await readResult(rpc, direct.statMethod, direct.params, 15000);
      return direct;
    } catch {
      // Fall back to resolveTerminalPath when direct worktree stat fails
    }
  }
  const params: Record<string, Object> = {
    'worktree': selector,
    'pathText': link.hostPath,
    'crossWorkspace': true
  };
  if (worktreePath.length > 0) {
    params['cwd'] = worktreePath;
  }
  const resolved = await readResult(rpc, 'files.resolveTerminalPath', params);
  if (resolved['isDirectory'] === true || resolved['exists'] !== true) {
    throw new Error('未找到可读取的文件');
  }
  const target = resolved['openTarget'] as Record<string, Object> | undefined;
  if (
    target?.['kind'] === 'absolute-file' &&
    typeof target['grantId'] === 'string' &&
    typeof target['absolutePath'] === 'string'
  ) {
    const absPath = target['absolutePath'] as string;
    return {
      statMethod: 'files.statTerminalArtifact',
      chunkMethod: 'files.readTerminalArtifactChunk',
      params: { 'worktree': selector, 'absolutePath': absPath, 'grantId': target['grantId'] },
      resolvedPath: absPath
    };
  }
  const relativePath = resolved['relativePath'];
  const worktree = resolved['worktree'];
  if (typeof relativePath !== 'string' || relativePath.length === 0) {
    throw new Error('文件不在主机已授权的目录中');
  }
  const resolvedSelector = typeof worktree !== 'string' || !worktree
    ? selector
    : (worktree.startsWith('id:') ? worktree : `id:${worktree}`);
  return workspaceVideoSource(resolvedSelector, relativePath, relativePath);
}

function ensureCacheDir(context: common.Context): string {
  const dir = `${context.cacheDir}/video-preview`;
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch {
    try {
      fs.mkdirSync(dir, true);
    } catch {
      // ignore if already exists
    }
  }
  return dir;
}

function pruneVideoCache(root: string, preservePath: string): void {
  try {
    const now = Date.now();
    const cutoff = now - CACHE_MAX_AGE_MS;
    const names = fs.listFileSync(root);
    const entries: CacheEntryInfo[] = [];
    let totalBytes = 0;

    for (let i = 0; i < names.length; i++) {
      const name = names[i];
      const full = `${root}/${name}`;
      if (full === preservePath) {
        continue;
      }
      try {
        const st = fs.statSync(full);
        if (!st.isFile()) {
          continue;
        }
        const mtimeMs = st.mtime * 1000;
        if (name.endsWith('.part') || mtimeMs < cutoff) {
          fs.unlinkSync(full);
          continue;
        }
        totalBytes += st.size;
        entries.push({ path: full, size: st.size, mtimeMs });
      } catch {
        // ignore single entry errors
      }
    }

    if (totalBytes > CACHE_MAX_TOTAL_BYTES) {
      entries.sort((a: CacheEntryInfo, b: CacheEntryInfo) => a.mtimeMs - b.mtimeMs);
      for (let i = 0; i < entries.length && totalBytes > CACHE_MAX_TOTAL_BYTES; i++) {
        try {
          fs.unlinkSync(entries[i].path);
          totalBytes -= entries[i].size;
        } catch {
          // ignore
        }
      }
    }
  } catch {
    // System also reclaims cache directory
  }
}

async function copyAttachmentSequential(
  rpc: OrcaRpcClient,
  source: VideoSource,
  fd: number,
  token: VideoDownloadToken,
  onProgress?: (progress: VideoDownloadProgress) => void
): Promise<number> {
  const CHUNK_LEN = 131072;
  let size = -1;
  let offset = 0;
  let snapshot = '';

  while (size < 0 || offset < size) {
    if (token.cancelled) {
      throw new VideoCancelledError();
    }
    const req = cloneParams(source.params);
    req['offset'] = offset;
    req['length'] = size < 0 ? CHUNK_LEN : Math.min(CHUNK_LEN, size - offset);
    if (snapshot.length > 0) {
      req['expectedSnapshot'] = snapshot;
    }
    const chunk = await readResult(rpc, source.chunkMethod, req);
    const tokenVal = chunk['snapshot'];
    const chunkSize = checkSize(chunk['size']);
    if (chunkSize === 0) {
      throw new VideoEmptyError();
    }
    if (
      typeof tokenVal !== 'string' ||
      tokenVal.length === 0 ||
      (snapshot.length > 0 && (snapshot !== tokenVal || size !== chunkSize))
    ) {
      throw new Error('读取期间原视频已改变，请重试');
    }
    snapshot = tokenVal;
    size = chunkSize;

    const encoded = chunk['contentBase64'];
    const count = chunk['bytesRead'];
    if (
      typeof encoded !== 'string' ||
      typeof count !== 'number' ||
      !Number.isInteger(count) ||
      count < 0 ||
      count > CHUNK_LEN ||
      offset + count > size ||
      (count === 0 && offset < size) ||
      chunk['eof'] !== (offset + count === size)
    ) {
      throw new Error('主机返回的视频数据不完整');
    }
    const bytes = fromBase64(encoded);
    if (bytes.length !== count) {
      throw new Error('视频数据长度与主机返回的大小不匹配');
    }
    if (count > 0) {
      const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) as ArrayBuffer;
      if (fs.writeSync(fd, buffer, { offset, length: count }) !== count) {
        throw new Error('写入视频缓存失败');
      }
    }
    offset += count;
    if (onProgress) {
      const pct = size > 0 ? Math.min(100, Math.round((offset / size) * 100)) : 0;
      onProgress({ loadedBytes: offset, totalBytes: size, percent: pct });
    }
  }
  return size;
}

async function copyRangeParallel(
  rpc: OrcaRpcClient,
  source: VideoSource,
  totalSize: number,
  initialStat: Record<string, Object>,
  fd: number,
  token: VideoDownloadToken,
  onProgress?: (progress: VideoDownloadProgress) => void
): Promise<void> {
  const totalChunks = Math.ceil(totalSize / VIDEO_CHUNK_BYTES);
  let nextChunkIndex = 0;
  let loadedBytes = 0;
  let firstErrorMessage = '';
  let lastReportedPct = -1;

  const workerCount = Math.min(MAX_PARALLEL_CHUNKS, Math.max(1, totalChunks));

  const runWorker = async (): Promise<void> => {
    while (true) {
      if (token.cancelled) {
        throw new VideoCancelledError();
      }
      if (firstErrorMessage.length > 0) {
        return;
      }
      const idx = nextChunkIndex;
      if (idx >= totalChunks) {
        return;
      }
      nextChunkIndex += 1;

      const offset = idx * VIDEO_CHUNK_BYTES;
      const expectedLen = Math.min(VIDEO_CHUNK_BYTES, totalSize - offset);
      const req = cloneParams(source.params);
      req['offset'] = offset;
      req['length'] = expectedLen;

      try {
        const chunk = await readResult(rpc, source.chunkMethod, req, 30000);
        if (token.cancelled) {
          throw new VideoCancelledError();
        }
        const encoded = chunk['contentBase64'];
        const count = chunk['bytesRead'];
        if (
          typeof encoded !== 'string' ||
          typeof count !== 'number' ||
          !Number.isInteger(count) ||
          count !== expectedLen
        ) {
          throw new Error('主机返回的视频分片不完整');
        }
        const bytes = fromBase64(encoded);
        if (bytes.length !== count) {
          throw new Error('视频分片长度与预期不匹配');
        }
        const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) as ArrayBuffer;
        if (fs.writeSync(fd, buffer, { offset, length: count }) !== count) {
          throw new Error('写入视频缓存失败');
        }
        loadedBytes += count;
        if (onProgress) {
          const pct = Math.min(100, Math.round((loadedBytes / totalSize) * 100));
          if (pct !== lastReportedPct || loadedBytes === totalSize) {
            lastReportedPct = pct;
            onProgress({ loadedBytes, totalBytes: totalSize, percent: pct });
          }
        }
      } catch (e) {
        if (firstErrorMessage.length === 0) {
          firstErrorMessage = (e as Error)?.message || '读取视频分片失败';
        }
        return;
      }
    }
  };

  const workers: Promise<void>[] = [];
  for (let w = 0; w < workerCount; w++) {
    workers.push(runWorker());
  }
  await Promise.all(workers);

  if (token.cancelled) {
    throw new VideoCancelledError();
  }
  if (firstErrorMessage.length > 0) {
    throw new Error(firstErrorMessage);
  }

  const finalStat = await readResult(rpc, source.statMethod, source.params);
  if (
    finalStat['size'] !== totalSize ||
    finalStat['mtime'] !== initialStat['mtime'] ||
    finalStat['ctime'] !== initialStat['ctime']
  ) {
    throw new Error('读取期间原视频已改变，请重试');
  }
}

export class VideoTransferService {
  static isVideoExtension(extension: string): boolean {
    return typeof VIDEO_MIME_TYPES[extension.toLowerCase()] === 'string';
  }

  static isVideoLink(link: ParsedFileLink): boolean {
    return link.previewKind !== 'web' && VideoTransferService.isVideoExtension(link.extension);
  }

  static formatName(extension: string): string {
    const ext = extension.trim().toLowerCase();
    return ext.length > 0 ? ext.toUpperCase() : 'MP4';
  }

  static mimeTypeFor(extension: string): string {
    return VIDEO_MIME_TYPES[extension.toLowerCase()] || 'video/mp4';
  }

  static async download(
    context: common.UIAbilityContext,
    rpc: OrcaRpcClient,
    link: ParsedFileLink,
    selector: string,
    worktreePath: string,
    token: VideoDownloadToken,
    onProgress?: (progress: VideoDownloadProgress) => void
  ): Promise<CachedVideo> {
    if (!VideoTransferService.isVideoLink(link)) {
      throw new Error('暂不支持该视频格式');
    }
    const ext = link.extension.toLowerCase();
    const mimeType = VideoTransferService.mimeTypeFor(ext);
    const name = sanitizeUploadFileName(FilePreviewService.extractBasename(link.hostPath));
    const source = await findVideoSource(rpc, link, selector, worktreePath);
    if (token.cancelled) {
      throw new VideoCancelledError();
    }

    const cacheRoot = ensureCacheDir(context);

    // Attachment path (no separate stat endpoint)
    if (source.statMethod.length === 0) {
      const hash = toHex(sha256(utf8Encode(`${source.resolvedPath}|att`))).slice(0, 28);
      const finalPath = `${cacheRoot}/${hash}.${ext}`;
      const partPath = `${finalPath}.${Date.now()}.part`;
      try {
        const file = fs.openSync(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
        let totalSize = 0;
        try {
          totalSize = await copyAttachmentSequential(rpc, source, file.fd, token, onProgress);
        } finally {
          fs.closeSync(file.fd);
        }
        fs.renameSync(partPath, finalPath);
        pruneVideoCache(cacheRoot, finalPath);
        return {
          path: finalPath,
          uri: fileUri.getUriFromPath(finalPath),
          name,
          extension: ext,
          mimeType,
          byteLength: totalSize,
          resolvedPath: source.resolvedPath,
          fromCache: false
        };
      } catch (err) {
        try {
          if (fs.accessSync(partPath)) {
            fs.unlinkSync(partPath);
          }
        } catch {
          // ignore
        }
        throw err as Error;
      }
    }

    // Standard stat + cache lookup + parallel range download
    const initialStat = await readResult(rpc, source.statMethod, source.params);
    if (initialStat['isDirectory'] === true) {
      throw new Error('该链接指向目录，暂不支持预览目录');
    }
    const size = checkSize(initialStat['size']);
    if (size === 0) {
      throw new VideoEmptyError();
    }

    const mtime = String(initialStat['mtime'] ?? '');
    const ctime = String(initialStat['ctime'] ?? '');
    const cacheKey = `${source.resolvedPath}|${size}|${mtime}|${ctime}`;
    const hash = toHex(sha256(utf8Encode(cacheKey))).slice(0, 28);
    const finalPath = `${cacheRoot}/${hash}.${ext}`;

    // Instant cache hit
    try {
      if (fs.accessSync(finalPath)) {
        const st = fs.statSync(finalPath);
        if (st.isFile() && st.size === size) {
          hilog.info(0xFF00, 'OrcaVideo', 'Cache hit for %{public}s (%{public}d bytes)', name, size);
          return {
            path: finalPath,
            uri: fileUri.getUriFromPath(finalPath),
            name,
            extension: ext,
            mimeType,
            byteLength: size,
            resolvedPath: source.resolvedPath,
            fromCache: true
          };
        }
      }
    } catch {
      // Cache miss
    }

    if (onProgress) {
      onProgress({ loadedBytes: 0, totalBytes: size, percent: 0 });
    }

    const partPath = `${finalPath}.${Date.now()}.part`;
    try {
      const file = fs.openSync(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
      try {
        await copyRangeParallel(rpc, source, size, initialStat, file.fd, token, onProgress);
      } finally {
        fs.closeSync(file.fd);
      }
      fs.renameSync(partPath, finalPath);
      pruneVideoCache(cacheRoot, finalPath);
      hilog.info(0xFF00, 'OrcaVideo', 'Cached video %{public}s (%{public}d bytes)', name, size);
      return {
        path: finalPath,
        uri: fileUri.getUriFromPath(finalPath),
        name,
        extension: ext,
        mimeType,
        byteLength: size,
        resolvedPath: source.resolvedPath,
        fromCache: false
      };
    } catch (err) {
      try {
        if (fs.accessSync(partPath)) {
          fs.unlinkSync(partPath);
        }
      } catch {
        // ignore
      }
      throw err as Error;
    }
  }

  static async saveToGallery(context: common.UIAbilityContext, file: CachedVideo): Promise<string> {
    const ext = file.extension.toLowerCase() || 'mp4';
    const helper = photoAccessHelper.getPhotoAccessHelper(context);
    const assetUri = await helper.createAsset(photoAccessHelper.PhotoType.VIDEO, ext);
    const src = fs.openSync(file.path, fs.OpenMode.READ_ONLY);
    try {
      const dst = fs.openSync(assetUri, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        const buf = new ArrayBuffer(256 * 1024);
        let offset = 0;
        while (true) {
          const n = fs.readSync(src.fd, buf, { offset, length: buf.byteLength });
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
    hilog.info(0xFF00, 'OrcaVideo', 'Saved video to gallery: %{public}s', file.name);
    return assetUri;
  }

  static async saveToLocalFile(context: common.UIAbilityContext, file: CachedVideo): Promise<boolean> {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [file.name];
    const paths = await new picker.DocumentViewPicker(context).save(options);
    if (!paths || paths.length === 0) {
      return false;
    }
    const target = fs.openSync(paths[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC | fs.OpenMode.CREATE);
    try {
      await fs.copyFile(file.path, target.fd);
    } finally {
      fs.closeSync(target.fd);
    }
    return true;
  }

  static async openSystemPreview(context: common.UIAbilityContext, file: CachedVideo): Promise<boolean> {
    const uri = fileUri.getUriFromPath(file.path);
    if (
      !canIUse('SystemCapability.FileManagement.FilePreview.Core') ||
      !(await filePreview.canPreview(context, uri))
    ) {
      return false;
    }
    await filePreview.openPreview(context, { title: file.name, uri, mimeType: file.mimeType });
    return true;
  }
}
