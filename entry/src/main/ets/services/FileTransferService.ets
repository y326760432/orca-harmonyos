import { common } from '@kit.AbilityKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { toBase64 } from '../transport/crypto/CryptoPrimitives';
import { PendingLocalAttachment } from './OrcaModels';

const MAX_UPLOAD_BYTES = 50 * 1024 * 1024;
// 96 KiB (exact multiple of 3 bytes -> 128 KiB base64 -> ~175 KiB encrypted E2EE WS frame)
// Keeps memory flat, avoids WebSocket frame size limits, and keeps the UI responsive.
const STREAM_UPLOAD_CHUNK_BYTES = 96 * 1024;
const COPY_BUFFER_BYTES = 64 * 1024;

const IMAGE_EXTENSIONS: string[] = [
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.heic', '.heif', '.bmp', '.avif', '.tiff'
];

export interface UploadedFileResult {
  hostPath: string;
  relativePath: string;
  name: string;
  byteLength: number;
  isImage: boolean;
}

interface StagedLocalFile {
  stagedPath: string;
  previewUri: string;
  name: string;
  byteLength: number;
}

export type UploadProgressCallback = (sentBytes: number, totalBytes: number) => void;

export function isImageFileName(name: string): boolean {
  const lower = name.toLowerCase();
  for (let i = 0; i < IMAGE_EXTENSIONS.length; i++) {
    if (lower.endsWith(IMAGE_EXTENSIONS[i])) {
      return true;
    }
  }
  return false;
}

export function formatFileSize(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

export function sanitizeUploadFileName(rawName: string): string {
  let leaf = rawName;
  const slashIdx = Math.max(leaf.lastIndexOf('/'), leaf.lastIndexOf('\\'));
  if (slashIdx >= 0) {
    leaf = leaf.slice(slashIdx + 1);
  }
  try {
    leaf = decodeURIComponent(leaf);
  } catch {
    // keep raw leaf
  }
  const cleaned = leaf.replace(/[\x00-\x1f\x7f<>:"|?*]/g, '_').trim();
  const visible = cleaned.replace(/^\.+/, '').replace(/[. ]+$/, '');
  if (visible.length === 0) {
    return `file_${Date.now()}.bin`;
  }
  return visible.length > 160 ? visible.slice(visible.length - 160) : visible;
}

function yieldToUi(): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, 0);
  });
}

export class FileTransferService {
  /**
   * Opens HarmonyOS system Camera Picker (no runtime camera permission required)
   * and stages the captured photo into the app sandbox cache.
   */
  static async takePhoto(context: common.UIAbilityContext): Promise<PendingLocalAttachment | null> {
    const profile: cameraPicker.PickerProfile = {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK
    };
    const result = await cameraPicker.pick(
      context,
      [cameraPicker.PickerMediaType.PHOTO],
      profile
    );
    if (!result || result.resultCode !== 0 || !result.resultUri || result.resultUri.length === 0) {
      return null;
    }
    const staged = FileTransferService.stagePickedUriToCache(context, result.resultUri, true, 0);
    return {
      id: `att_${Date.now().toString(36)}_cam_${Math.floor(Math.random() * 1e5).toString(36)}`,
      uri: staged.stagedPath,
      name: staged.name,
      byteLength: staged.byteLength,
      isImage: true,
      uploading: false,
      progress: 0,
      uploadedHostPath: '',
      error: ''
    };
  }

  /**
   * Opens HarmonyOS native Gallery picker for both photos and videos, and immediately stages
   * selected items into the app's sandbox cache so temporary URI grants never expire.
   */
  static async pickMedia(
    context: common.UIAbilityContext,
    maxCount: number = 6
  ): Promise<PendingLocalAttachment[]> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
    options.maxSelectNumber = maxCount;
    const photoPicker = new photoAccessHelper.PhotoViewPicker();
    const res = await photoPicker.select(options);
    const uris: string[] = res && res.photoUris ? res.photoUris : [];
    const out: PendingLocalAttachment[] = [];
    for (let i = 0; i < uris.length; i++) {
      const rawName = sanitizeUploadFileName(uris[i]);
      const isVideo = /\.(mp4|mov|mkv|avi|webm|3gp|m4v)$/i.test(rawName);
      const staged = FileTransferService.stagePickedUriToCache(context, uris[i], !isVideo, i);
      out.push({
        id: `att_${Date.now().toString(36)}_${i}_${Math.floor(Math.random() * 1e5).toString(36)}`,
        uri: staged.stagedPath,
        name: staged.name,
        byteLength: staged.byteLength,
        isImage: !isVideo && isImageFileName(staged.name),
        uploading: false,
        progress: 0,
        uploadedHostPath: '',
        error: ''
      });
    }
    return out;
  }

  /**
   * Opens HarmonyOS native Document picker for arbitrary files and stages them to sandbox cache.
   */
  static async pickDocuments(
    context: common.UIAbilityContext,
    maxCount: number = 5
  ): Promise<PendingLocalAttachment[]> {
    const docOptions = new picker.DocumentSelectOptions();
    docOptions.maxSelectNumber = maxCount;
    const docPicker = new picker.DocumentViewPicker(context);
    const uris: string[] = await docPicker.select(docOptions);
    const out: PendingLocalAttachment[] = [];
    if (!uris || uris.length === 0) {
      return out;
    }
    for (let i = 0; i < uris.length; i++) {
      const staged = FileTransferService.stagePickedUriToCache(context, uris[i], false, i);
      out.push({
        id: `att_${Date.now().toString(36)}_${i}_${Math.floor(Math.random() * 1e5).toString(36)}`,
        uri: staged.stagedPath,
        name: staged.name,
        byteLength: staged.byteLength,
        isImage: isImageFileName(staged.name),
        uploading: false,
        progress: 0,
        uploadedHostPath: '',
        error: ''
      });
    }
    return out;
  }

  /**
   * Copies a picked media/document URI into `${context.cacheDir}/orca-uploads/` in 64 KiB chunks.
   */
  private static stagePickedUriToCache(
    context: common.UIAbilityContext,
    uri: string,
    forceImageExt: boolean,
    index: number
  ): StagedLocalFile {
    let name = sanitizeUploadFileName(uri);
    if (forceImageExt && !isImageFileName(name)) {
      name = `${name}.jpg`;
    }
    const stagingDir = `${context.cacheDir}/orca-upload-staging`;
    try {
      if (!fs.accessSync(stagingDir)) {
        fs.mkdirSync(stagingDir, true);
      }
    } catch {
      // ignore if already exists
    }
    const stagedPath = `${stagingDir}/${Date.now().toString(36)}_${index}_${name}`;
    let byteLength = 0;

    const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(src.fd);
      if (stat.size > MAX_UPLOAD_BYTES) {
        throw new Error(`文件超过 50 MB 上限 (${formatFileSize(stat.size)})`);
      }
      const dst = fs.openSync(
        stagedPath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY
      );
      try {
        const buf = new ArrayBuffer(COPY_BUFFER_BYTES);
        let fileOffset = 0;
        while (true) {
          const n = fs.readSync(src.fd, buf, { offset: fileOffset, length: COPY_BUFFER_BYTES });
          if (n <= 0) {
            break;
          }
          fs.writeSync(dst.fd, buf, { length: n });
          fileOffset += n;
        }
        byteLength = fileOffset;
      } finally {
        fs.closeSync(dst.fd);
      }
    } finally {
      fs.closeSync(src.fd);
    }

    hilog.info(0xFF00, 'OrcaFile', 'Staged %{public}s (%{public}d bytes) -> %{public}s', name, byteLength, stagedPath);
    const result: StagedLocalFile = {
      stagedPath,
      previewUri: `file://${stagedPath}`,
      name,
      byteLength
    };
    return result;
  }

  /**
   * Streams a local file in 96 KiB chunks without loading the entire file into memory.
   */
  private static async streamFileChunks(
    filePath: string,
    onChunk: (offset: number, chunkBytes: Uint8Array, totalBytes: number) => Promise<void>
  ): Promise<number> {
    const file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(file.fd);
      const total = stat.size;
      if (total > MAX_UPLOAD_BYTES) {
        throw new Error(`文件超过 50 MB 上限 (${formatFileSize(total)})`);
      }
      if (total === 0) {
        await onChunk(0, new Uint8Array(0), 0);
        return 0;
      }
      let fileOffset = 0;
      while (fileOffset < total) {
        const toRead = Math.min(STREAM_UPLOAD_CHUNK_BYTES, total - fileOffset);
        const buf = new ArrayBuffer(toRead);
        const n = fs.readSync(file.fd, buf, { offset: fileOffset, length: toRead });
        if (n <= 0) {
          break;
        }
        const chunkBytes = n === toRead ? new Uint8Array(buf) : new Uint8Array(buf.slice(0, n));
        await onChunk(fileOffset, chunkBytes, total);
        fileOffset += n;
        await yieldToUi();
      }
      return total;
    } finally {
      fs.closeSync(file.fd);
    }
  }

  private static statFileSize(filePath: string): number {
    const file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(file.fd);
      return stat.size;
    } finally {
      fs.closeSync(file.fd);
    }
  }

  /**
   * Uploads a selected file to a Structured Agent Session using Orca's official
   * `agentSessionAttachment.uploadStart` -> `uploadAppend` -> `uploadCommit` RPC protocol.
   * Falls back to worktree file upload if the desktop host rejects attachment RPCs.
   */
  static async uploadForAgentSession(
    rpc: OrcaRpcClient,
    sessionId: string,
    worktreeSelector: string,
    worktreePath: string,
    attachment: PendingLocalAttachment,
    onProgress?: UploadProgressCallback
  ): Promise<UploadedFileResult> {
    const total = FileTransferService.statFileSize(attachment.uri);
    if (total > MAX_UPLOAD_BYTES) {
      throw new Error(`文件超过 50 MB 上限 (${formatFileSize(total)})`);
    }
    const safeName = sanitizeUploadFileName(attachment.name);
    hilog.info(0xFF00, 'OrcaFile', 'uploadForAgentSession start: name=%{public}s bytes=%{public}d', safeName, total);

    try {
      const startResp = await rpc.sendRequest('agentSessionAttachment.uploadStart', {
        'sessionId': sessionId,
        'name': safeName,
        'byteLength': total
      } as Record<string, Object>, 20000);

      if (!startResp.ok || !startResp.result) {
        const errMsg = startResp.error ? `${startResp.error.code}: ${startResp.error.message}` : 'uploadStart failed';
        throw new Error(errMsg);
      }

      const startRes = startResp.result as Record<string, Object>;
      const uploadId = String(startRes['uploadId'] ?? '');
      if (uploadId.length === 0) {
        throw new Error('uploadStart returned empty uploadId');
      }
      hilog.info(0xFF00, 'OrcaFile', 'uploadStart ok: uploadId=%{public}s', uploadId);

      try {
        await FileTransferService.streamFileChunks(
          attachment.uri,
          async (offset: number, chunkBytes: Uint8Array, totalBytes: number) => {
            const b64 = chunkBytes.byteLength > 0 ? toBase64(chunkBytes) : '';
            const appResp = await rpc.sendRequest('agentSessionAttachment.uploadAppend', {
              'uploadId': uploadId,
              'offset': offset,
              'contentBase64': b64
            } as Record<string, Object>, 45000);
            if (!appResp.ok) {
              throw new Error(appResp.error ? appResp.error.message : 'uploadAppend failed');
            }
            if (onProgress) {
              onProgress(offset + chunkBytes.byteLength, totalBytes);
            }
          }
        );

        const commitResp = await rpc.sendRequest('agentSessionAttachment.uploadCommit', {
          'uploadId': uploadId
        } as Record<string, Object>, 30000);
        if (!commitResp.ok || !commitResp.result) {
          throw new Error(commitResp.error ? commitResp.error.message : 'uploadCommit failed');
        }
        const commitRes = commitResp.result as Record<string, Object>;
        const hostPath = String(commitRes['path'] ?? '');
        if (hostPath.length === 0) {
          throw new Error('uploadCommit returned empty path');
        }
        hilog.info(0xFF00, 'OrcaFile', 'uploadCommit ok: path=%{public}s', hostPath);
        return {
          hostPath,
          relativePath: hostPath,
          name: typeof commitRes['name'] === 'string' ? (commitRes['name'] as string) : safeName,
          byteLength: total,
          isImage: attachment.isImage
        };
      } catch (uploadErr) {
        rpc.sendRequest('agentSessionAttachment.uploadAbort', {
          'uploadId': uploadId
        } as Record<string, Object>, 5000).catch(() => {});
        throw uploadErr as Error;
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaFile', 'agentSessionAttachment upload failed, trying worktree upload: %{public}s', (e as Error).message);
      if (worktreeSelector.length > 0) {
        return FileTransferService.uploadToWorktree(
          rpc,
          worktreeSelector,
          worktreePath,
          attachment,
          onProgress
        );
      }
      throw e as Error;
    }
  }

  /**
   * Uploads a file directly into the target worktree (`.orca-uploads/<timestamp>_<name>`)
   * using Orca's staged upload RPC (`files.uploadBegin` -> `files.saveChunk` -> `files.uploadCommit`),
   * with automatic fallback to `files.writeBase64` / `files.writeBase64Chunk`.
   */
  static async uploadToWorktree(
    rpc: OrcaRpcClient,
    worktreeSelector: string,
    worktreePath: string,
    attachment: PendingLocalAttachment,
    onProgress?: UploadProgressCallback
  ): Promise<UploadedFileResult> {
    const total = FileTransferService.statFileSize(attachment.uri);
    if (total > MAX_UPLOAD_BYTES) {
      throw new Error(`文件超过 50 MB 上限 (${formatFileSize(total)})`);
    }
    const safeName = sanitizeUploadFileName(attachment.name);
    const stamp = Date.now().toString(36);
    const relativePath = `.orca-uploads/${stamp}_${safeName}`;
    hilog.info(0xFF00, 'OrcaFile', 'uploadToWorktree start: rel=%{public}s bytes=%{public}d', relativePath, total);

    // Ensure `.orca-uploads` directory exists (best-effort)
    await rpc.sendRequest('files.createDir', {
      'worktree': worktreeSelector,
      'relativePath': '.orca-uploads'
    } as Record<string, Object>, 10000).catch(() => {});

    // Strategy A: Staged chunked upload (files.uploadBegin -> files.saveChunk -> files.uploadCommit)
    let stagedSucceeded = false;
    try {
      const beginResp = await rpc.sendRequest('files.uploadBegin', {
        'worktree': worktreeSelector,
        'relativePath': relativePath,
        'totalBytes': total
      } as Record<string, Object>, 20000);
      if (beginResp.ok && beginResp.result) {
        const beginRes = beginResp.result as Record<string, Object>;
        const saveId = String(beginRes['saveId'] ?? '');
        if (saveId.length > 0) {
          try {
            await FileTransferService.streamFileChunks(
              attachment.uri,
              async (offset: number, chunkBytes: Uint8Array, totalBytes: number) => {
                const chunkResp = await rpc.sendRequest('files.saveChunk', {
                  'saveId': saveId,
                  'offset': offset,
                  'contentBase64': chunkBytes.byteLength > 0 ? toBase64(chunkBytes) : ''
                } as Record<string, Object>, 45000);
                if (!chunkResp.ok) {
                  throw new Error(chunkResp.error ? chunkResp.error.message : 'files.saveChunk failed');
                }
                if (onProgress) {
                  onProgress(offset + chunkBytes.byteLength, totalBytes);
                }
              }
            );
            const commitResp = await rpc.sendRequest('files.uploadCommit', {
              'saveId': saveId
            } as Record<string, Object>, 30000);
            if (!commitResp.ok) {
              throw new Error(commitResp.error ? commitResp.error.message : 'files.uploadCommit failed');
            }
            stagedSucceeded = true;
          } catch (chunkErr) {
            rpc.sendRequest('files.saveAbort', {
              'saveId': saveId
            } as Record<string, Object>, 5000).catch(() => {});
            throw chunkErr as Error;
          }
        }
      }
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaFile', 'files.uploadBegin fallback to writeBase64Chunk: %{public}s', (e as Error).message);
    }

    // Strategy B: Fallback to files.writeBase64Chunk (streaming 96 KiB chunks)
    if (!stagedSucceeded) {
      let chunkIndex = 0;
      await FileTransferService.streamFileChunks(
        attachment.uri,
        async (offset: number, chunkBytes: Uint8Array, totalBytes: number) => {
          const resp = await rpc.sendRequest('files.writeBase64Chunk', {
            'worktree': worktreeSelector,
            'relativePath': relativePath,
            'contentBase64': chunkBytes.byteLength > 0 ? toBase64(chunkBytes) : '',
            'append': chunkIndex > 0
          } as Record<string, Object>, 45000);
          if (!resp.ok) {
            throw new Error(resp.error ? resp.error.message : 'files.writeBase64Chunk 失败');
          }
          chunkIndex += 1;
          if (onProgress) {
            onProgress(offset + chunkBytes.byteLength, totalBytes);
          }
        }
      );
    }

    let resolvedPath = relativePath;
    if (worktreePath.length > 0) {
      const cleanRoot = worktreePath.endsWith('/') ? worktreePath.slice(0, worktreePath.length - 1) : worktreePath;
      resolvedPath = `${cleanRoot}/${relativePath}`;
    }

    hilog.info(0xFF00, 'OrcaFile', 'uploadToWorktree ok: path=%{public}s', resolvedPath);
    return {
      hostPath: resolvedPath,
      relativePath,
      name: safeName,
      byteLength: total,
      isImage: attachment.isImage
    };
  }
}
