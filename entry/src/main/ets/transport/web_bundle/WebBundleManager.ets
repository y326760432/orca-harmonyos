import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { OrcaRpcClient } from '../rpc/OrcaRpcClient';
import {
  concatBytes,
  fromBase64,
  gunzipBounded,
  sha256,
  sha256HexAsync,
  toHex,
  utf8Encode
} from '../crypto/CryptoPrimitives';

export interface MobileWebBundleAsset {
  path: string;
  sha256: string;
  byteLength: number;
  contentType: string;
  brotliByteLength?: number;
  kind?: string;
}

export interface MobileWebBundleRoute {
  pathname: string;
  grants: string[];
  optionalGrants?: string[];
  canOwnHostArea?: boolean;
  canOwnHostAreaAcrossLayouts?: boolean;
}

export interface MobileWebBundleManifest {
  schemaVersion: number;
  buildId: string;
  desktopVersion?: string;
  minCompatibleRuntimeProtocolVersion: number;
  runtimeProtocolVersion: number;
  pageVersion?: number;
  entrypoint: string;
  totalBytes: number;
  assets: MobileWebBundleAsset[];
  routes?: MobileWebBundleRoute[];
}

export interface LoadedBundleAsset {
  path: string;
  contentType: string;
  bytes: Uint8Array;
}

export interface StagedWebBundle {
  buildId: string;
  manifest: MobileWebBundleManifest;
  assetsByPath: Map<string, LoadedBundleAsset>;
}

export type BundleProgressCallback = (loadedBytes: number, totalBytes: number, stage: string) => void;

const MAX_TOTAL_BYTES = 32 * 1024 * 1024;
const MAX_CONCURRENT_READS = 4;

interface CanonicalAssetHashEntry {
  path: string;
  sha256: string;
  byteLength: number;
  contentType: string;
}

function computeBundleBuildId(assets: MobileWebBundleAsset[]): string {
  const sorted = assets.slice().sort((a: MobileWebBundleAsset, b: MobileWebBundleAsset) => {
    if (a.path < b.path) {
      return -1;
    }
    if (a.path > b.path) {
      return 1;
    }
    return 0;
  });
  const mapped: CanonicalAssetHashEntry[] = [];
  for (let i = 0; i < sorted.length; i++) {
    const a = sorted[i];
    mapped.push({
      path: a.path,
      sha256: a.sha256,
      byteLength: a.byteLength,
      contentType: a.contentType
    });
  }
  const canonicalJson = JSON.stringify(mapped);
  return toHex(sha256(utf8Encode(canonicalJson)));
}

function ensureDirSync(dirPath: string): void {
  if (!fs.accessSync(dirPath)) {
    fs.mkdirSync(dirPath, true);
  }
}

function writeFileBytesSync(filePath: string, bytes: Uint8Array): void {
  const lastSlash = filePath.lastIndexOf('/');
  if (lastSlash > 0) {
    ensureDirSync(filePath.slice(0, lastSlash));
  }
  const file = fs.openSync(filePath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
  try {
    const slice = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    fs.writeSync(file.fd, slice);
  } finally {
    fs.closeSync(file.fd);
  }
}

function readFileBytesSync(filePath: string): Uint8Array | null {
  if (!fs.accessSync(filePath)) {
    return null;
  }
  const stat = fs.statSync(filePath);
  const buf = new ArrayBuffer(stat.size);
  const file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
  try {
    fs.readSync(file.fd, buf);
    return new Uint8Array(buf);
  } finally {
    fs.closeSync(file.fd);
  }
}

export class WebBundleManager {
  private readonly baseDir: string;

  constructor(context: common.Context) {
    this.baseDir = `${context.filesDir}/orca-web-bundles`;
    ensureDirSync(this.baseDir);
  }

  async fetchAndStageBundle(
    rpc: OrcaRpcClient,
    onProgress?: BundleProgressCallback
  ): Promise<StagedWebBundle> {
    if (onProgress) {
      onProgress(0, 1, 'Fetching mobile web bundle manifest...');
    }
    const resp = await rpc.sendRequest('mobileWeb.bundle.manifest', null, 30000);
    if (!resp.ok || !resp.result) {
      const msg = resp.error ? `${resp.error.code}: ${resp.error.message}` : 'Failed to fetch manifest';
      throw new Error(msg);
    }

    const reply = resp.result as Record<string, Object>;
    const manifest = reply['manifest'] as MobileWebBundleManifest;
    const chunkBytes = reply['chunkBytes'] as number;
    const rangeBytes = typeof reply['rangeBytes'] === 'number' ? (reply['rangeBytes'] as number) : undefined;

    if (!manifest || manifest.schemaVersion !== 1) {
      throw new Error(`Unsupported mobile web bundle schema: ${manifest?.schemaVersion}`);
    }

    const computedId = computeBundleBuildId(manifest.assets);
    if (computedId !== manifest.buildId) {
      throw new Error(`Bundle buildId mismatch: expected ${manifest.buildId}, computed ${computedId}`);
    }

    const downloadableAssets = manifest.assets.filter(
      (a: MobileWebBundleAsset) => a.kind !== 'catalog'
    );
    let totalBytes = 0;
    for (let i = 0; i < downloadableAssets.length; i++) {
      totalBytes += downloadableAssets[i].byteLength;
    }
    if (totalBytes > MAX_TOTAL_BYTES) {
      throw new Error(`Bundle total bytes ${totalBytes} exceeds 32 MiB limit`);
    }

    const bundleDir = `${this.baseDir}/${manifest.buildId}`;
    const readyMarker = `${bundleDir}/.ready`;
    const assetsByPath: Map<string, LoadedBundleAsset> = new Map();

    // Fast path: already cached & verified on disk (async read, non-blocking)
    if (fs.accessSync(readyMarker)) {
      let cacheValid = true;
      for (let i = 0; i < downloadableAssets.length; i++) {
        const asset = downloadableAssets[i];
        const diskPath = `${bundleDir}/${asset.path}`;
        const diskBytes = readFileBytesSync(diskPath);
        if (!diskBytes || diskBytes.byteLength !== asset.byteLength) {
          cacheValid = false;
          break;
        }
        assetsByPath.set(asset.path, {
          path: asset.path,
          contentType: asset.contentType,
          bytes: diskBytes
        });
        // Yield to UI event loop every 4 files so main thread stays responsive
        if (i % 4 === 3) {
          await new Promise<void>((resolve) => setTimeout(resolve, 0));
        }
      }
      if (cacheValid) {
        if (onProgress) {
          onProgress(totalBytes, totalBytes, 'Loaded cached bundle');
        }
        return { buildId: manifest.buildId, manifest, assetsByPath };
      }
      assetsByPath.clear();
    }

    // Download missing assets (largest first)
    ensureDirSync(bundleDir);
    const sortedQueue = downloadableAssets.slice().sort(
      (a: MobileWebBundleAsset, b: MobileWebBundleAsset) => b.byteLength - a.byteLength
    );
    let downloadedBytes = 0;
    const useRange = rangeBytes !== undefined && rangeBytes > 0;
    const windowSize = useRange ? (rangeBytes as number) : chunkBytes;

    let queueIdx = 0;
    const worker = async (): Promise<void> => {
      while (queueIdx < sortedQueue.length) {
        const idx = queueIdx;
        queueIdx += 1;
        const asset = sortedQueue[idx];
        const bytes = await this.downloadSingleAsset(
          rpc,
          manifest.buildId,
          asset,
          useRange,
          windowSize,
          (delta: number) => {
            downloadedBytes += delta;
            if (onProgress) {
              onProgress(Math.min(downloadedBytes, totalBytes), totalBytes, `Downloading ${asset.path}`);
            }
          }
        );
        if (bytes.byteLength !== asset.byteLength) {
          throw new Error(`Asset ${asset.path} length mismatch: expected ${asset.byteLength}, got ${bytes.byteLength}`);
        }
        const digest = await sha256HexAsync(bytes);
        if (digest !== asset.sha256) {
          throw new Error(`Asset ${asset.path} SHA-256 mismatch`);
        }
        writeFileBytesSync(`${bundleDir}/${asset.path}`, bytes);
        assetsByPath.set(asset.path, {
          path: asset.path,
          contentType: asset.contentType,
          bytes
        });
      }
    };

    const workers: Promise<void>[] = [];
    const concurrency = Math.min(MAX_CONCURRENT_READS, sortedQueue.length);
    for (let i = 0; i < concurrency; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);

    writeFileBytesSync(readyMarker, utf8Encode(manifest.buildId));
    if (onProgress) {
      onProgress(totalBytes, totalBytes, 'Bundle ready');
    }
    return { buildId: manifest.buildId, manifest, assetsByPath };
  }

  private async downloadSingleAsset(
    rpc: OrcaRpcClient,
    buildId: string,
    asset: MobileWebBundleAsset,
    useRange: boolean,
    windowSize: number,
    onDelta: (delta: number) => void
  ): Promise<Uint8Array> {
    const parts: Uint8Array[] = [];
    let offset = 0;
    const method = useRange ? 'mobileWeb.bundle.range' : 'mobileWeb.bundle.chunk';

    while (offset < asset.byteLength || (asset.byteLength === 0 && offset === 0)) {
      const resp = await rpc.sendRequest(
        method,
        {
          'buildId': buildId,
          'path': asset.path,
          'offset': offset
        } as Record<string, Object>,
        60000
      );
      if (!resp.ok || !resp.result) {
        const msg = resp.error ? `${resp.error.code}: ${resp.error.message}` : `Failed reading ${asset.path}`;
        throw new Error(msg);
      }
      const chunk = resp.result as Record<string, Object>;
      const dataB64 = chunk['dataBase64'] as string;
      let chunkBytes = fromBase64(dataB64);
      const encoding = chunk['encoding'] as string | undefined;
      if (useRange && encoding === 'gzip') {
        const expectedMax = Math.min(windowSize, asset.byteLength - offset) + 1;
        chunkBytes = gunzipBounded(chunkBytes, expectedMax);
      }
      parts.push(chunkBytes);
      onDelta(chunkBytes.byteLength);
      offset += chunkBytes.byteLength;
      if (chunk['eof'] === true || chunkBytes.byteLength === 0) {
        break;
      }
    }

    return concatBytes(parts);
  }
}
