import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { fromBase64, utf8Decode } from '../transport/crypto/CryptoPrimitives';
import { OrcaBotReviewService } from './OrcaBotReviewService';

export type FilePreviewKind = 'markdown' | 'html' | 'code' | 'web' | 'image' | 'video';

export interface ParsedFileLink {
  rawUrl: string;
  displayTitle: string;
  hostPath: string;
  relativePath: string;
  startLine: number;
  endLine: number;
  extension: string;
  previewKind: FilePreviewKind;
  supported: boolean;
}

export interface LoadedPreviewFile {
  ok: boolean;
  content: string;
  resolvedPath: string;
  truncated: boolean;
  byteLength: number;
  errorMessage: string;
}

export interface PreloadedHtmlAsset {
  virtualPath: string;
  mimeType: string;
  content: string;
}

const MARKDOWN_EXTS: string[] = ['md', 'mdx', 'markdown', 'mkd'];

const HTML_EXTS: string[] = ['html', 'htm', 'xhtml', 'svg'];

const CODE_TEXT_EXTS: string[] = [
  'ets', 'ts', 'tsx', 'js', 'jsx', 'mjs', 'cjs',
  'json', 'json5', 'jsonc', 'yaml', 'yml', 'toml', 'xml', 'plist',
  'css', 'scss', 'sass', 'less',
  'py', 'pyi', 'go', 'java', 'kt', 'kts', 'scala', 'groovy',
  'c', 'cc', 'cpp', 'cxx', 'h', 'hh', 'hpp', 'hxx', 'm', 'mm',
  'rs', 'swift', 'dart', 'rb', 'php', 'lua', 'r', 'pl', 'cs', 'fs',
  'sh', 'bash', 'zsh', 'fish', 'ps1', 'psm1', 'bat', 'cmd',
  'sql', 'graphql', 'gql', 'proto', 'thrift', 'avsc',
  'vue', 'svelte', 'astro',
  'txt', 'log', 'csv', 'tsv', 'ini', 'conf', 'cfg', 'env', 'properties',
  'gradle', 'cmake', 'mk', 'dockerfile', 'gitignore', 'gitattributes',
  'editorconfig', 'npmrc', 'nvmrc', 'eslintrc', 'prettierrc',
  'diff', 'patch', 'rst', 'adoc', 'tex'
];

const EXTENSIONLESS_TEXT_NAMES: string[] = [
  'dockerfile',
  'makefile',
  'cmakelists.txt',
  'jenkinsfile',
  'vagrantfile',
  'gemfile',
  'podfile',
  'procfile',
  'license',
  'readme',
  'changelog',
  'notice',
  'authors',
  'hosts'
];

const IMAGE_PREVIEW_EXTS: string[] = [
  'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'heic', 'heif', 'avif', 'tiff', 'tif'
];

const VIDEO_PREVIEW_EXTS: string[] = [
  'mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp', 'avi'
];

const BINARY_EXTS: string[] = [
  'mp3', 'wav', 'flac', 'aac', 'ogg',
  'zip', 'tar', 'gz', 'bz2', 'xz', '7z', 'rar', 'hap', 'hsp', 'har', 'apk', 'ipa', 'dmg', 'exe', 'dll', 'so', 'dylib', 'wasm',
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'p12', 'cer', 'p7b', 'keystore', 'jks',
  'ttf', 'otf', 'woff', 'woff2', 'eot', 'db', 'sqlite', 'sqlite3'
];

function asRecord(val: Object | undefined | null): Record<string, Object> | null {
  if (val !== undefined && val !== null && typeof val === 'object' && !Array.isArray(val)) {
    return val as Record<string, Object>;
  }
  return null;
}

function getStr(rec: Record<string, Object> | null, key: string, fallback: string = ''): string {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'string' ? v : fallback;
}

function getNum(rec: Record<string, Object> | null, key: string, fallback: number = 0): number {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback;
}

function getBool(rec: Record<string, Object> | null, key: string, fallback: boolean = false): boolean {
  if (!rec) {
    return fallback;
  }
  const v = rec[key];
  return typeof v === 'boolean' ? v : fallback;
}

function safeDecodeUri(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

export class FilePreviewService {
  static async loadReviewHtml(rpc: OrcaRpcClient, worktree: string, path: string): Promise<LoadedPreviewFile> {
    if (!OrcaBotReviewService.isPreviewPath(path)) {
      throw new Error('该链接不是可预览的审核附件');
    }
    if (!OrcaBotReviewService.isStoredAttachment(path)) {
      const result = await FilePreviewService.readViaWorktreeFile(rpc, worktree, path.replace(/\\/g, '/'));
      if (result && result.ok && !result.truncated) {
        return result;
      }
      throw new Error('无法完整读取 Bot 工作区中的审核原型');
    }

    let buffer = new Uint8Array(0);
    let offset = 0;
    let snapshot = '';
    while (true) {
      const request: Record<string, Object> = { 'path': path, 'offset': offset, 'length': 131072 };
      if (snapshot) {
        request['expectedSnapshot'] = snapshot;
      }
      const response = await rpc.sendRequest('agentSessionAttachment.readTextChunk', request, 20000);
      const result = response.ok ? asRecord(response.result) : null;
      const size = getNum(result, 'size', -1);
      const count = getNum(result, 'bytesRead', -1);
      const returnedSnapshot = getStr(result, 'snapshot');
      if (size < 0 || size > 4194304 || count < 0 || count > 131072 || offset + count > size ||
        !returnedSnapshot || (snapshot && (snapshot !== returnedSnapshot || buffer.length !== size))) {
        throw new Error('无法完整读取审核附件，或文件已改变');
      }
      if (!snapshot) {
        snapshot = returnedSnapshot;
        buffer = new Uint8Array(size);
      }
      const chunk = fromBase64(getStr(result, 'contentBase64'));
      if (chunk.length !== count) {
        throw new Error('主机返回的审核附件不完整');
      }
      buffer.set(chunk, offset);
      offset += count;
      if (getBool(result, 'eof', false) && offset === size) {
        return {
          ok: true, content: utf8Decode(buffer), resolvedPath: path, truncated: false, byteLength: size,
          errorMessage: ''
        };
      }
      if (!count || offset >= size) {
        throw new Error('主机返回的审核附件不完整');
      }
    }
  }
  static normalizeSlashes(p: string): string {
    return p.replace(/\\/g, '/');
  }

  static extractBasename(p: string): string {
    const normalized = FilePreviewService.normalizeSlashes(p).replace(/\/+$/, '');
    const slashIdx = normalized.lastIndexOf('/');
    return slashIdx >= 0 ? normalized.slice(slashIdx + 1) : normalized;
  }

  static extractExtension(filename: string): string {
    const base = FilePreviewService.extractBasename(filename);
    const dotIdx = base.lastIndexOf('.');
    if (dotIdx <= 0 || dotIdx >= base.length - 1) {
      return '';
    }
    return base.slice(dotIdx + 1).toLowerCase();
  }

  static computeRelativePath(hostPath: string, worktreePath: string): string {
    const normHost = FilePreviewService.normalizeSlashes(hostPath).trim();
    if (normHost.length === 0) {
      return '';
    }
    // Already a relative path (not POSIX absolute `/` and not Windows drive `C:/`)
    const isWindowsAbs = /^[A-Za-z]:\//.test(normHost);
    const isPosixAbs = normHost.startsWith('/');
    if (!isWindowsAbs && !isPosixAbs && !normHost.startsWith('~/')) {
      return normHost.replace(/^\.\//, '');
    }

    const normWt = FilePreviewService.normalizeSlashes(worktreePath).trim().replace(/\/+$/, '');
    if (normWt.length === 0) {
      return '';
    }

    const prefix = `${normWt}/`;
    // Match case-insensitively on Windows drive paths, case-sensitively on POSIX
    if (isWindowsAbs || /^[A-Za-z]:\//.test(normWt)) {
      if (normHost.toLowerCase().startsWith(prefix.toLowerCase())) {
        return normHost.slice(prefix.length);
      }
    } else if (normHost.startsWith(prefix)) {
      return normHost.slice(prefix.length);
    }
    return '';
  }

  /**
   * Parses a Markdown link URL (`file:///...#L10-L20`, relative path, absolute path, or `http(s)://...`)
   * into a structured `ParsedFileLink` ready for `FilePreviewPage`.
   */
  static parseLink(rawUrl: string, label: string, worktreePath: string): ParsedFileLink {
    let url = rawUrl.trim();
    if (url.startsWith('<') && url.endsWith('>') && url.length > 2) {
      url = url.slice(1, url.length - 1).trim();
    }

    // 1. Web URLs (http / https)
    if (url.startsWith('http://') || url.startsWith('https://')) {
      const cleanTitle = label.trim().length > 0 ? label.trim() : FilePreviewService.extractBasename(url) || url;
      return {
        rawUrl: url,
        displayTitle: cleanTitle,
        hostPath: url,
        relativePath: '',
        startLine: 0,
        endLine: 0,
        extension: FilePreviewService.extractExtension(url.split('?')[0].split('#')[0]),
        previewKind: 'web',
        supported: true
      };
    }

    // Ignore non-file schemes (mailto:, conversation://, orca://, #anchor)
    if (
      url.startsWith('#') ||
      url.startsWith('mailto:') ||
      url.startsWith('tel:') ||
      url.startsWith('conversation://') ||
      url.startsWith('orca://')
    ) {
      return {
        rawUrl: url,
        displayTitle: label.trim() || url,
        hostPath: '',
        relativePath: '',
        startLine: 0,
        endLine: 0,
        extension: '',
        previewKind: 'code',
        supported: false
      };
    }

    // 2. Strip #L10-L20 / #10 anchor
    let startLine = 0;
    let endLine = 0;
    let pathPart = url;
    const hashIdx = pathPart.indexOf('#');
    if (hashIdx >= 0) {
      const fragment = pathPart.slice(hashIdx + 1);
      pathPart = pathPart.slice(0, hashIdx);
      const lineMatch = /^L?(\d+)(?:-L?(\d+))?$/i.exec(fragment.trim());
      if (lineMatch) {
        startLine = parseInt(lineMatch[1], 10);
        endLine = lineMatch[2] ? parseInt(lineMatch[2], 10) : startLine;
      }
    }

    // Strip query string if any
    const qIdx = pathPart.indexOf('?');
    if (qIdx >= 0) {
      pathPart = pathPart.slice(0, qIdx);
    }

    // 3. Strip file:// scheme
    if (pathPart.toLowerCase().startsWith('file://')) {
      pathPart = pathPart.slice(7);
      if (pathPart.toLowerCase().startsWith('localhost/')) {
        pathPart = pathPart.slice(9);
      }
      // file:///C:/Users/... -> C:/Users/...
      if (/^\/[A-Za-z]:[\/\\]/.test(pathPart)) {
        pathPart = pathPart.slice(1);
      }
    }

    pathPart = safeDecodeUri(pathPart);

    // 4. Support trailing :line or :line-end suffix (avoid stripping Windows drive C:/)
    if (startLine === 0) {
      const colonMatch = /^(.*):(\d+)(?:-(\d+))?$/.exec(pathPart);
      if (colonMatch && colonMatch[1].length > 2) {
        pathPart = colonMatch[1];
        startLine = parseInt(colonMatch[2], 10);
        endLine = colonMatch[3] ? parseInt(colonMatch[3], 10) : startLine;
      }
    }

    const hostPath = FilePreviewService.normalizeSlashes(pathPart).trim();
    const baseName = FilePreviewService.extractBasename(hostPath);
    const ext = FilePreviewService.extractExtension(baseName);
    const lowerBase = baseName.toLowerCase();
    const relativePath = FilePreviewService.computeRelativePath(hostPath, worktreePath);

    let previewKind: FilePreviewKind = 'code';
    let supported = false;

    if (IMAGE_PREVIEW_EXTS.includes(ext)) {
      previewKind = 'image';
      supported = true;
    } else if (VIDEO_PREVIEW_EXTS.includes(ext)) {
      previewKind = 'video';
      supported = true;
    } else if (MARKDOWN_EXTS.includes(ext)) {
      previewKind = 'markdown';
      supported = true;
    } else if (HTML_EXTS.includes(ext)) {
      previewKind = 'html';
      supported = true;
    } else if (CODE_TEXT_EXTS.includes(ext) || EXTENSIONLESS_TEXT_NAMES.includes(lowerBase)) {
      previewKind = 'code';
      supported = true;
    } else if (ext.length > 0 && !BINARY_EXTS.includes(ext)) {
      // Unknown non-binary extension (e.g. .ohpmrc, .h, .kts, custom config): allow code/text preview
      previewKind = 'code';
      supported = true;
    }

    const cleanLabel = label.trim();
    const displayTitle = baseName.length > 0 ? baseName : (cleanLabel.length > 0 ? cleanLabel : hostPath);

    return {
      rawUrl: url,
      displayTitle,
      hostPath,
      relativePath,
      startLine,
      endLine,
      extension: ext,
      previewKind,
      supported
    };
  }

  private static async readViaWorktreeFile(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    relativePath: string
  ): Promise<LoadedPreviewFile | null> {
    if (worktreeSelector.length === 0 || relativePath.length === 0) {
      return null;
    }

    // 1. Primary: files.read
    try {
      const resp = await rpc.sendRequest('files.read', {
        'worktree': worktreeSelector,
        'relativePath': relativePath
      } as Record<string, Object>, 20000);
      if (resp.ok) {
        const rec = asRecord(resp.result);
        if (rec && typeof rec['content'] === 'string') {
          return {
            ok: true,
            content: rec['content'] as string,
            resolvedPath: getStr(rec, 'relativePath', relativePath),
            truncated: getBool(rec, 'truncated', false),
            byteLength: getNum(rec, 'byteLength', (rec['content'] as string).length),
            errorMessage: ''
          };
        }
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaPreview', 'files.read failed: %{public}s', (e as Error).message);
    }

    // 2. Secondary: files.readPreview (handles some larger/alternate preview paths)
    try {
      const resp = await rpc.sendRequest('files.readPreview', {
        'worktree': worktreeSelector,
        'relativePath': relativePath
      } as Record<string, Object>, 20000);
      if (resp.ok) {
        const rec = asRecord(resp.result);
        if (rec && !getBool(rec, 'isBinary', false) && typeof rec['content'] === 'string') {
          return {
            ok: true,
            content: rec['content'] as string,
            resolvedPath: relativePath,
            truncated: false,
            byteLength: (rec['content'] as string).length,
            errorMessage: ''
          };
        }
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaPreview', 'files.readPreview failed: %{public}s', (e as Error).message);
    }

    return null;
  }

  /**
   * Loads remote file content from the paired Orca desktop host via:
   * 1) `files.read` / `files.readPreview` (workspace relative path)
   * 2) `files.resolveTerminalPath` -> `files.read` or `files.readTerminalArtifact` (cross-workspace & absolute files)
   * 3) `agentSessionAttachment.readTextChunk` (uploaded / attachment text files)
   */
  static async loadRemoteFileContent(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    parsed: ParsedFileLink,
    sessionId: string = ''
  ): Promise<LoadedPreviewFile> {
    if (parsed.hostPath.length === 0) {
      return {
        ok: false,
        content: '',
        resolvedPath: '',
        truncated: false,
        byteLength: 0,
        errorMessage: '无效的文件路径'
      };
    }

    // Strategy 1: direct worktree relative read
    if (worktreeSelector.length > 0 && parsed.relativePath.length > 0) {
      const direct = await FilePreviewService.readViaWorktreeFile(rpc, worktreeSelector, parsed.relativePath);
      if (direct !== null) {
        return direct;
      }
    }

    let lastError = '';

    // Strategy 2: resolveTerminalPath (handles cross-workspace files, Windows/POSIX absolute paths, artifacts)
    if (worktreeSelector.length > 0) {
      try {
        const resolveParams: Record<string, Object> = {
          'worktree': worktreeSelector,
          'pathText': parsed.hostPath,
          'crossWorkspace': true
        };
        if (worktreePath.length > 0) {
          resolveParams['cwd'] = worktreePath;
        }
        const resp = await rpc.sendRequest('files.resolveTerminalPath', resolveParams, 20000);
        if (resp.ok) {
          const rec = asRecord(resp.result);
          const exists = getBool(rec, 'exists', false);
          const isDirectory = getBool(rec, 'isDirectory', false);
          if (isDirectory) {
            return {
              ok: false,
              content: '',
              resolvedPath: parsed.hostPath,
              truncated: false,
              byteLength: 0,
              errorMessage: '该链接指向目录，暂不支持预览目录'
            };
          }
          if (exists && rec) {
            const resolvedWtRaw = getStr(rec, 'worktree');
            const resolvedWt = resolvedWtRaw.length > 0
              ? (resolvedWtRaw.startsWith('id:') ? resolvedWtRaw : `id:${resolvedWtRaw}`)
              : worktreeSelector;
            const resolvedRel = getStr(rec, 'relativePath');
            const openTarget = asRecord(rec['openTarget']);
            const targetKind = getStr(openTarget, 'kind');
            const grantId = getStr(openTarget, 'grantId');
            const absPath = getStr(openTarget, 'absolutePath') || getStr(rec, 'absolutePath') || parsed.hostPath;

            if (targetKind === 'absolute-file' && grantId.length > 0) {
              const artResp = await rpc.sendRequest('files.readTerminalArtifact', {
                'worktree': worktreeSelector,
                'grantId': grantId,
                'absolutePath': absPath
              } as Record<string, Object>, 20000);
              if (artResp.ok) {
                const artRec = asRecord(artResp.result);
                if (artRec && typeof artRec['content'] === 'string') {
                  return {
                    ok: true,
                    content: artRec['content'] as string,
                    resolvedPath: absPath,
                    truncated: getBool(artRec, 'truncated', false),
                    byteLength: getNum(artRec, 'byteLength', (artRec['content'] as string).length),
                    errorMessage: ''
                  };
                }
              } else if (artResp.error) {
                lastError = artResp.error.message;
              }
            } else if (resolvedRel.length > 0) {
              const wtRead = await FilePreviewService.readViaWorktreeFile(rpc, resolvedWt, resolvedRel);
              if (wtRead !== null) {
                return wtRead;
              }
              // Retry using original selector in case resolvedWt format differed
              if (resolvedWt !== worktreeSelector) {
                const fallbackWtRead = await FilePreviewService.readViaWorktreeFile(rpc, worktreeSelector, resolvedRel);
                if (fallbackWtRead !== null) {
                  return fallbackWtRead;
                }
              }
            }
          }
        } else if (resp.error) {
          lastError = resp.error.message;
        }
      } catch (e) {
        lastError = (e as Error).message;
        hilog.warn(0xFF00, 'OrcaPreview', 'files.resolveTerminalPath failed: %{public}s', lastError);
      }
    }

    // Strategy 3: agentSessionAttachment.readTextChunk (for uploaded/session attachment text files)
    try {
      const attResp = await rpc.sendRequest('agentSessionAttachment.readTextChunk', {
        'path': parsed.hostPath,
        'offset': 0,
        'length': 262144
      } as Record<string, Object>, 20000);
      if (attResp.ok) {
        const rec = asRecord(attResp.result);
        const text = getStr(rec, 'content') || getStr(rec, 'text');
        if (text.length > 0 || (rec !== null && rec['content'] === '')) {
          return {
            ok: true,
            content: text,
            resolvedPath: parsed.hostPath,
            truncated: getBool(rec, 'truncated', getBool(rec, 'hasMore', false)),
            byteLength: getNum(rec, 'totalBytes', getNum(rec, 'byteLength', text.length)),
            errorMessage: ''
          };
        }
      } else if (attResp.error && lastError.length === 0) {
        lastError = attResp.error.message;
      }
    } catch (e) {
      if (lastError.length === 0) {
        lastError = (e as Error).message;
      }
    }

    // Strategy 4: agentSession.readVisual (for inline HTML visuals referenced by filename)
    if (sessionId.length > 0 && parsed.previewKind === 'html') {
      try {
        const visResp = await rpc.sendRequest('agentSession.readVisual', {
          'sessionId': sessionId,
          'file': parsed.displayTitle
        } as Record<string, Object>, 15000);
        if (visResp.ok) {
          const rec = asRecord(visResp.result);
          const html = getStr(rec, 'html') || getStr(rec, 'content');
          if (html.length > 0) {
            return {
              ok: true,
              content: html,
              resolvedPath: parsed.displayTitle,
              truncated: false,
              byteLength: html.length,
              errorMessage: ''
            };
          }
        }
      } catch {
        // ignore
      }
    }

    return {
      ok: false,
      content: '',
      resolvedPath: parsed.hostPath,
      truncated: false,
      byteLength: 0,
      errorMessage: lastError.length > 0
        ? `无法读取该文件：${lastError}`
        : '文件不存在、不在当前工作区授权范围内，或为二进制文件'
    };
  }

  private static normalizeVirtualSegments(rawPath: string): string {
    const normalized = FilePreviewService.normalizeSlashes(rawPath).trim();
    const parts = normalized.split('/');
    const stack: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i];
      if (seg.length === 0 || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    return stack.join('/');
  }

  private static resolveRelativePathFromDir(baseDir: string, refPath: string): string {
    const cleanRef = FilePreviewService.normalizeSlashes(refPath).trim();
    if (cleanRef.startsWith('/')) {
      return FilePreviewService.normalizeVirtualSegments(cleanRef);
    }
    const combined = baseDir.length > 0 ? `${baseDir}/${cleanRef}` : cleanRef;
    return FilePreviewService.normalizeVirtualSegments(combined);
  }

  private static mimeTypeForAssetExt(ext: string): string {
    if (ext === 'css') {
      return 'text/css';
    }
    if (ext === 'js' || ext === 'mjs' || ext === 'cjs') {
      return 'application/javascript';
    }
    if (ext === 'json') {
      return 'application/json';
    }
    if (ext === 'svg') {
      return 'image/svg+xml';
    }
    if (ext === 'html' || ext === 'htm' || ext === 'xhtml') {
      return 'text/html';
    }
    if (ext === 'xml') {
      return 'application/xml';
    }
    return 'text/plain';
  }

  private static extractLocalAssetRefs(html: string): string[] {
    const refs: string[] = [];
    const seen: Set<string> = new Set();
    const attrRegex = /<(?:link|script)\b[^>]*?\b(?:href|src)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>`]+))/gi;
    let match: RegExpExecArray | null = attrRegex.exec(html);
    while (match !== null) {
      const rawRef = (match[1] || match[2] || match[3] || '').trim();
      if (rawRef.length > 0) {
        const lower = rawRef.toLowerCase();
        const isExternal =
          lower.startsWith('http://') ||
          lower.startsWith('https://') ||
          lower.startsWith('//') ||
          lower.startsWith('data:') ||
          lower.startsWith('blob:') ||
          lower.startsWith('javascript:') ||
          lower.startsWith('mailto:') ||
          lower.startsWith('#');
        if (!isExternal) {
          const cleanRef = safeDecodeUri(rawRef.split('#')[0].split('?')[0].trim());
          const ext = FilePreviewService.extractExtension(cleanRef);
          const isLoadableTextAsset =
            ext === 'css' ||
            ext === 'js' ||
            ext === 'mjs' ||
            ext === 'cjs' ||
            ext === 'json' ||
            ext === 'svg' ||
            ext === 'txt' ||
            ext === 'xml';
          if (cleanRef.length > 0 && isLoadableTextAsset && !seen.has(cleanRef)) {
            seen.add(cleanRef);
            refs.push(cleanRef);
            if (refs.length >= 16) {
              break;
            }
          }
        }
      }
      match = attrRegex.exec(html);
    }
    return refs;
  }

  /**
   * Preloads local relative CSS/JS/JSON/SVG assets referenced by an HTML file so ArkWeb's
   * `onInterceptRequest` can serve multi-file local HTML pages (such as `prototype/index.html`).
   */
  static async loadHtmlRelativeAssets(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    htmlResolvedPath: string,
    htmlContent: string,
    sessionId: string = ''
  ): Promise<Map<string, PreloadedHtmlAsset>> {
    const assetMap: Map<string, PreloadedHtmlAsset> = new Map();
    const refs = FilePreviewService.extractLocalAssetRefs(htmlContent);
    if (refs.length === 0) {
      return assetMap;
    }

    const normHtmlPath = FilePreviewService.normalizeSlashes(htmlResolvedPath).trim();
    const lastSlash = normHtmlPath.lastIndexOf('/');
    const baseHostDir = lastSlash >= 0 ? normHtmlPath.slice(0, lastSlash) : '';
    const relHtmlPath = FilePreviewService.computeRelativePath(normHtmlPath, worktreePath) || normHtmlPath;
    const relLastSlash = relHtmlPath.lastIndexOf('/');
    const baseVirtualDir = relLastSlash >= 0
      ? FilePreviewService.normalizeVirtualSegments(relHtmlPath.slice(0, relLastSlash))
      : '';

    const tasks: Promise<void>[] = [];
    for (let i = 0; i < refs.length; i++) {
      const ref = refs[i];
      const virtualPath = FilePreviewService.resolveRelativePathFromDir(baseVirtualDir, ref);
      const targetHostPath = baseHostDir.length > 0 && !ref.startsWith('/')
        ? `${baseHostDir}/${ref}`
        : ref;
      const ext = FilePreviewService.extractExtension(ref);
      const mimeType = FilePreviewService.mimeTypeForAssetExt(ext);
      const parsedRef = FilePreviewService.parseLink(targetHostPath, ref, worktreePath);

      tasks.push(
        FilePreviewService.loadRemoteFileContent(rpc, worktreeSelector, worktreePath, parsedRef, sessionId)
          .then((res: LoadedPreviewFile) => {
            if (res.ok && virtualPath.length > 0) {
              assetMap.set(virtualPath, {
                virtualPath,
                mimeType,
                content: res.content
              });
            }
          })
          .catch(() => {
            // Optional sub-resource: skip silently if missing
          })
      );
    }

    await Promise.all(tasks);
    return assetMap;
  }
}
