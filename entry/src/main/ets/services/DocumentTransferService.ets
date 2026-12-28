import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { filePreview } from '@kit.PreviewKit';
import { fromBase64 } from '../transport/crypto/CryptoPrimitives';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { FilePreviewService, ParsedFileLink } from './FilePreviewService';
import { sanitizeUploadFileName } from './FileTransferService';
import { OrcaBotReviewService } from './OrcaBotReviewService';

const CHUNK_BYTES = 64 * 1024;
const CACHE_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const DOCUMENT_MIME_TYPES: Record<string, string> = {
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'xls': 'application/vnd.ms-excel',
  'pdf': 'application/pdf',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'doc': 'application/msword'
};

export interface CachedDocument {
  path: string;
  name: string;
  mimeType: string;
  byteLength: number;
}

interface DocumentSource {
  statMethod: string;
  chunkMethod: string;
  params: Record<string, Object>;
}

async function readResult(rpc: OrcaRpcClient, method: string,
  params: Record<string, Object>): Promise<Record<string, Object>> {
  const response = await rpc.sendRequest(method, params, 20000);
  if (!response.ok || !response.result || typeof response.result !== 'object' || Array.isArray(response.result)) {
    throw new Error(response.error?.message || '主机未返回文件内容');
  }
  return response.result as Record<string, Object>;
}

function workspaceFile(selector: string, relativePath: string): DocumentSource {
  return {
    statMethod: 'files.stat',
    chunkMethod: 'files.readChunk',
    params: { 'worktree': selector, 'relativePath': relativePath }
  };
}

async function findDocumentSource(rpc: OrcaRpcClient, link: ParsedFileLink, selector: string,
  worktreePath: string): Promise<DocumentSource> {
  if (OrcaBotReviewService.isStoredAttachment(link.hostPath)) {
    return {
      statMethod: '',
      chunkMethod: 'agentSessionAttachment.readTextChunk',
      params: { 'path': link.hostPath }
    };
  }
  if (selector.length === 0) {
    throw new Error('缺少文件所在的工作区');
  }
  if (link.relativePath.length > 0 && !link.relativePath.split('/').includes('..')) {
    return workspaceFile(selector, link.relativePath);
  }
  const params: Record<string, Object> = {
    'worktree': selector, 'pathText': link.hostPath, 'crossWorkspace': true
  };
  if (worktreePath.length > 0) {
    params['cwd'] = worktreePath;
  }
  const resolved = await readResult(rpc, 'files.resolveTerminalPath', params);
  if (resolved['isDirectory'] === true || resolved['exists'] !== true) {
    throw new Error('未找到可读取的文件');
  }
  const target = resolved['openTarget'] as Record<string, Object> | undefined;
  if (target?.['kind'] === 'absolute-file' && typeof target['grantId'] === 'string' &&
    typeof target['absolutePath'] === 'string') {
    return {
      statMethod: 'files.statTerminalArtifact',
      chunkMethod: 'files.readTerminalArtifactChunk',
      params: { 'worktree': selector, 'absolutePath': target['absolutePath'], 'grantId': target['grantId'] }
    };
  }
  const relativePath = resolved['relativePath'];
  const worktree = resolved['worktree'];
  if (typeof relativePath !== 'string' || relativePath.length === 0) {
    throw new Error('文件不在主机已授权的目录中');
  }
  const resolvedSelector = typeof worktree !== 'string' || !worktree
    ? selector : (worktree.startsWith('id:') ? worktree : `id:${worktree}`);
  return workspaceFile(resolvedSelector, relativePath);
}

function checkSize(size: Object | undefined): number {
  if (typeof size !== 'number' || !Number.isSafeInteger(size) || size < 0) {
    throw new Error('主机返回的文件大小无效');
  }
  return size;
}

async function copyRemoteDocument(rpc: OrcaRpcClient, source: DocumentSource, descriptor: number): Promise<void> {
  const initial = source.statMethod
    ? await readResult(rpc, source.statMethod, source.params) : null;
  if (initial?.['isDirectory'] === true) {
    throw new Error('该链接指向目录');
  }
  let size = initial ? checkSize(initial['size']) : -1;
  let offset = 0;
  let snapshot = '';
  const request: Record<string, Object> = {};
  for (const key of Object.keys(source.params)) {
    request[key] = source.params[key];
  }
  while (size < 0 || offset < size) {
    request['offset'] = offset;
    request['length'] = size < 0 ? CHUNK_BYTES : Math.min(CHUNK_BYTES, size - offset);
    if (snapshot.length > 0) {
      request['expectedSnapshot'] = snapshot;
    }
    const chunk = await readResult(rpc, source.chunkMethod, request);
    if (!initial) {
      const token = chunk['snapshot'];
      const chunkSize = checkSize(chunk['size']);
      if (typeof token !== 'string' || token.length === 0 || (snapshot && (snapshot !== token || size !== chunkSize))) {
        throw new Error('读取期间原文件已改变，请重试');
      }
      snapshot = token;
      size = chunkSize;
    }
    const encoded = chunk['contentBase64'];
    const count = chunk['bytesRead'];
    if (typeof encoded !== 'string' || typeof count !== 'number' || !Number.isInteger(count) ||
      count < 0 || count > CHUNK_BYTES || encoded.length !== Math.ceil(count / 3) * 4 || offset + count > size ||
      (count === 0 && offset < size) || chunk['eof'] !== (offset + count === size)) {
      throw new Error('主机返回的文件内容不完整');
    }
    const bytes = fromBase64(encoded);
    if (bytes.length !== count) {
      throw new Error('文件内容长度与主机返回的大小不匹配');
    }
    const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) as ArrayBuffer;
    if (count > 0 && fs.writeSync(descriptor, buffer, { length: count }) !== count) {
      throw new Error('写入文件缓存失败');
    }
    offset += count;
  }
  if (initial) {
    const final = await readResult(rpc, source.statMethod, source.params);
    if (final['size'] !== size || final['mtime'] !== initial['mtime'] || final['ctime'] !== initial['ctime']) {
      throw new Error('读取期间原文件已改变，请重试');
    }
  }
}

function pruneDocumentCache(root: string): void {
  try {
    const cutoff = Date.now() - CACHE_MAX_AGE_MS;
    for (const name of fs.listFileSync(root)) {
      if (!/^preview-[0-9a-f-]{36}$/.test(name)) {
        continue;
      }
      const folder = `${root}/${name}`;
      const stat = fs.statSync(folder);
      if (stat.isDirectory() && stat.mtime * 1000 < cutoff) {
        for (const file of fs.listFileSync(folder)) {
          fs.unlinkSync(`${folder}/${file}`);
        }
        fs.rmdirSync(folder);
      }
    }
  } catch {
    // The system also reclaims the app's cache.
  }
}

export class DocumentTransferService {
  static formatName(extension: string): string {
    if (extension === 'pdf') {
      return 'PDF';
    }
    return extension === 'doc' || extension === 'docx' ? 'Word' : 'Excel';
  }

  static isDocumentLink(link: ParsedFileLink): boolean {
    return link.previewKind !== 'web' && typeof DOCUMENT_MIME_TYPES[link.extension] === 'string';
  }

  static async download(context: common.UIAbilityContext, rpc: OrcaRpcClient, link: ParsedFileLink,
    selector: string, worktreePath: string): Promise<CachedDocument> {
    if (!DocumentTransferService.isDocumentLink(link)) {
      throw new Error('暂不支持该文档类型');
    }
    const source = await findDocumentSource(rpc, link, selector, worktreePath);
    const root = `${context.cacheDir}/document-preview`;
    const folder = `${root}/preview-${util.generateRandomUUID()}`;
    const name = sanitizeUploadFileName(FilePreviewService.extractBasename(link.hostPath));
    const path = `${folder}/${name}`;
    fs.mkdirSync(folder, true);
    pruneDocumentCache(root);
    try {
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
      try {
        await copyRemoteDocument(rpc, source, file.fd);
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (error) {
      try {
        if (fs.accessSync(path)) {
          fs.unlinkSync(path);
        }
        fs.rmdirSync(folder);
      } catch {
        // The entry stays private to the app and can be removed on the next cache cleanup.
      }
      throw error as Error;
    }
    return { path, name, mimeType: DOCUMENT_MIME_TYPES[link.extension], byteLength: fs.statSync(path).size };
  }

  static async preview(context: common.UIAbilityContext, file: CachedDocument): Promise<boolean> {
    const uri = fileUri.getUriFromPath(file.path);
    if (!canIUse('SystemCapability.FileManagement.FilePreview.Core') ||
      !(await filePreview.canPreview(context, uri))) {
      return false;
    }
    await filePreview.openPreview(context, { title: file.name, uri, mimeType: file.mimeType });
    return true;
  }

  static async save(context: common.UIAbilityContext, file: CachedDocument): Promise<boolean> {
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
}
