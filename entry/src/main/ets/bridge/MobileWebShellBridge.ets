import { webview } from '@kit.ArkWeb';
import { pasteboard } from '@kit.BasicServicesKit';
import { common, Want } from '@kit.AbilityKit';
import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OrcaRpcClient, RpcConnectionSnapshot, RpcErrorPayload, RpcResponse } from '../transport/rpc/OrcaRpcClient';
import { StagedWebBundle } from '../transport/web_bundle/WebBundleManager';
import { HostStore, PairedHostRecord, DeviceStoreWriteOp } from '../storage/HostStore';
import { sha256, toBase64, toHex, utf8Encode } from '../transport/crypto/CryptoPrimitives';

export const MOBILE_WEB_SHELL_CSP =
  "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
  "img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self'; " +
  "media-src blob:; object-src 'none'; frame-src 'self'; child-src 'none'; " +
  "worker-src 'none'; base-uri about:; form-action 'none'; frame-ancestors 'none'";

const BRIDGE_PROTOCOL_VERSION = 1;
const BRIDGE_MAX_FRAME_BYTES = 640 * 1024;
const BRIDGE_CHUNK_CHARS = 480 * 1024;
const BRIDGE_PAGE_CLIENT_ID = 'orca-page-client';

const BRIDGE_SHELL_GRANTS: string[] = [
  'fault',
  'rpcEnvelope',
  'hostCatalogs',
  'sessionPaneReturn',
  'chatVisualFrame',
  'externalLinkLong',
  'relayedGroupRoute',
  'connectorReturn',
  'native.clipboard.write',
  'native.clipboard.read',
  'native.storage.read',
  'native.store.rows',
  'native.link.open',
  'native.a11y.announce'
];

export interface BridgeSafeAreaInsets {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

export interface BridgeNavigationCallbacks {
  onNavigateBack: () => void;
  onPagePainted?: () => void;
  onFault?: (message: string) => void;
}

export class NativeBridgeProxy {
  private readonly handler: (json: string) => void;

  constructor(handler: (json: string) => void) {
    this.handler = handler;
  }

  postMessage(json: string): void {
    this.handler(json);
  }
}

export class MobileWebShellBridge {
  private readonly sessionId: string;
  private readonly originHost: string;
  private readonly originUrl: string;
  private readonly controller: webview.WebviewController;
  private readonly rpc: OrcaRpcClient;
  private readonly bundle: StagedWebBundle;
  private readonly host: PairedHostRecord;
  private readonly hostStatus: Record<string, Object>;
  private readonly context: common.UIAbilityContext;
  private readonly navCallbacks: BridgeNavigationCallbacks;
  private readonly streamSeqMap: Map<string, number> = new Map();
  private readonly activeSubIds: Set<string> = new Set();
  private safeAreaInsets: BridgeSafeAreaInsets = { top: 0, right: 0, bottom: 0, left: 0 };
  private keyboardInset: number = 0;
  private lastReadyStorageKeys: string[] = [];
  private initSent: boolean = false;
  private backClaimed: boolean = false;
  private currentHref: string = '';
  private disposed: boolean = false;

  constructor(
    sessionId: string,
    controller: webview.WebviewController,
    rpc: OrcaRpcClient,
    bundle: StagedWebBundle,
    host: PairedHostRecord,
    hostStatus: Record<string, Object>,
    context: common.UIAbilityContext,
    navCallbacks: BridgeNavigationCallbacks
  ) {
    this.sessionId = sessionId;
    const hashPrefix = toHex(sha256(utf8Encode(sessionId))).slice(0, 32);
    this.originHost = `${hashPrefix}.orca-mobile-web.invalid`;
    this.originUrl = `https://${this.originHost}/`;
    this.controller = controller;
    this.rpc = rpc;
    this.bundle = bundle;
    this.host = host;
    this.hostStatus = hostStatus;
    this.context = context;
    this.navCallbacks = navCallbacks;
  }

  getOriginUrl(): string {
    return this.originUrl;
  }

  getBootstrapScript(): string {
    return (
      "(function(){" +
      "if(window.orcaBridge)return;" +
      "window.orcaBridge={" +
      "onmessage:null," +
      "postMessage:function(msg){" +
      "if(window.__orcaNativeBridge&&typeof window.__orcaNativeBridge.postMessage==='function'){" +
      "window.__orcaNativeBridge.postMessage(String(msg));" +
      "}" +
      "}" +
      "};" +
      "})();"
    );
  }

  createJsProxy(): NativeBridgeProxy {
    return new NativeBridgeProxy((json: string) => {
      this.handlePageMessage(json);
    });
  }

  handleInterceptRequest(request: WebResourceRequest): WebResourceResponse | null {
    const url = request.getRequestUrl();
    const method = request.getRequestMethod();
    if (method !== 'GET' || !url.startsWith(this.originUrl)) {
      hilog.warn(0xFF00, 'OrcaWeb', 'Blocked request: %{public}s %{public}s', method, url);
      const blocked = new WebResourceResponse();
      blocked.setResponseCode(403);
      blocked.setReasonMessage('Forbidden');
      blocked.setResponseData('');
      blocked.setResponseMimeType('text/plain');
      blocked.setResponseEncoding('utf-8');
      return blocked;
    }

    let relPath = url.slice(this.originUrl.length);
    const qIdx = relPath.indexOf('?');
    if (qIdx >= 0) {
      relPath = relPath.slice(0, qIdx);
    }
    const hIdx = relPath.indexOf('#');
    if (hIdx >= 0) {
      relPath = relPath.slice(0, hIdx);
    }
    if (relPath === '' || relPath === '/') {
      relPath = this.bundle.manifest.entrypoint || 'index.html';
    } else if (relPath.startsWith('/')) {
      relPath = relPath.slice(1);
    }

    const asset = this.bundle.assetsByPath.get(relPath);
    if (!asset) {
      hilog.warn(0xFF00, 'OrcaWeb', '404 missing asset: %{public}s', relPath);
      const notFound = new WebResourceResponse();
      notFound.setResponseCode(404);
      notFound.setReasonMessage('Not Found');
      notFound.setResponseData('Not Found');
      notFound.setResponseMimeType('text/plain');
      notFound.setResponseEncoding('utf-8');
      return notFound;
    }

    const resp = new WebResourceResponse();
    resp.setResponseCode(200);
    resp.setReasonMessage('OK');
    const mimeParts = asset.contentType.split(';');
    resp.setResponseMimeType(mimeParts[0].trim());
    resp.setResponseEncoding('utf-8');
    resp.setResponseHeader([
      { headerKey: 'Content-Security-Policy', headerValue: MOBILE_WEB_SHELL_CSP },
      { headerKey: 'Cache-Control', headerValue: 'no-store' },
      { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' }
    ]);
    const buf = asset.bytes.buffer.slice(asset.bytes.byteOffset, asset.bytes.byteOffset + asset.bytes.byteLength);
    resp.setResponseData(buf);
    resp.setResponseIsReady(true);
    return resp;
  }

  pushConnectionState(snapshot: RpcConnectionSnapshot): void {
    const formatted = this.formatConnectionSnapshot(snapshot) as Object;
    this.sendToPage({
      'v': BRIDGE_PROTOCOL_VERSION,
      'type': 'state',
      'connection': formatted
    } as Record<string, Object>);
    this.sendToPage({
      'v': BRIDGE_PROTOCOL_VERSION,
      'type': 'connectionPath',
      'connection': formatted
    } as Record<string, Object>);
  }

  updateLayoutInsets(safeArea: BridgeSafeAreaInsets, keyboardHeightVp: number): void {
    const changed =
      this.safeAreaInsets.top !== safeArea.top ||
      this.safeAreaInsets.bottom !== safeArea.bottom ||
      this.safeAreaInsets.left !== safeArea.left ||
      this.safeAreaInsets.right !== safeArea.right ||
      this.keyboardInset !== keyboardHeightVp;
    this.safeAreaInsets = safeArea;
    this.keyboardInset = keyboardHeightVp;
    if (changed && this.initSent && !this.disposed) {
      this.sendInitFrame(this.lastReadyStorageKeys);
    }
  }

  handleSystemBack(): boolean {
    if (this.disposed || !this.initSent) {
      return false;
    }
    if (this.backClaimed) {
      hilog.info(0xFF00, 'OrcaWeb', 'Back handled via backClaim');
      this.sendToPage({
        'v': BRIDGE_PROTOCOL_VERSION,
        'type': 'back'
      } as Record<string, Object>);
      return true;
    }

    // Check actual WebView URL (works reliably with expo-router history.pushState)
    let currentUrl = '';
    try {
      currentUrl = this.controller.getUrl() ?? '';
    } catch {
      currentUrl = '';
    }
    let pathname = this.currentHref;
    if (currentUrl.startsWith(this.originUrl)) {
      let rel = '/' + currentUrl.slice(this.originUrl.length);
      const qIdx = rel.indexOf('?');
      if (qIdx >= 0) {
        rel = rel.slice(0, qIdx);
      }
      const hIdx = rel.indexOf('#');
      if (hIdx >= 0) {
        rel = rel.slice(0, hIdx);
      }
      if (rel.length > 1) {
        pathname = rel;
      }
    }

    const hostRoot = `/h/${this.host.id}`;
    const isAtRoot =
      pathname === '' ||
      pathname === '/' ||
      pathname === hostRoot ||
      pathname === `${hostRoot}/`;

    hilog.info(
      0xFF00,
      'OrcaWeb',
      'Back pressed: pathname=%{public}s url=%{public}s isAtRoot=%{public}s accessBack=%{public}s',
      pathname,
      currentUrl,
      String(isAtRoot),
      String(this.controller.accessBackward())
    );

    if (!isAtRoot) {
      try {
        this.controller.runJavaScript('window.history.back();');
      } catch {
        // ignore
      }
      return true;
    }
    return false;
  }

  dispose(): void {
    this.disposed = true;
    this.activeSubIds.forEach((id: string) => {
      this.rpc.unsubscribe(id);
    });
    this.activeSubIds.clear();
    this.streamSeqMap.clear();
  }

  private formatConnectionSnapshot(snap: RpcConnectionSnapshot): Record<string, Object | null> {
    return {
      'state': snap.state,
      'reconnectAttempt': snap.reconnectAttempt,
      'lastConnectedAt': snap.lastConnectedAt,
      'lastInboundAt': snap.lastInboundAt,
      'generation': snap.generation,
      'activePath': snap.activePath,
      'pendingPath': null
    };
  }

  private sendToPage(frame: Record<string, Object>): void {
    if (this.disposed) {
      return;
    }
    const serialized = JSON.stringify(frame);
    const escaped = JSON.stringify(serialized);
    const js = `if(window.orcaBridge&&typeof window.orcaBridge.onmessage==='function'){window.orcaBridge.onmessage({data:${escaped}});}`;
    try {
      this.controller.runJavaScript(js);
    } catch {
      // WebView may already be destroyed
    }
  }

  private sendReplyToPage(id: string, payload: RpcResponse): void {
    const fullFrame: Record<string, Object> = {
      'v': BRIDGE_PROTOCOL_VERSION,
      'type': 'reply',
      'id': id,
      'payload': payload as Object
    };
    const serialized = JSON.stringify(fullFrame);
    if (utf8Encode(serialized).byteLength <= BRIDGE_MAX_FRAME_BYTES) {
      this.sendToPage(fullFrame);
      return;
    }
    // Chunked reply for payloads > 640 KiB
    const payloadStr = JSON.stringify(payload);
    const totalParts = Math.ceil(payloadStr.length / BRIDGE_CHUNK_CHARS);
    for (let i = 0; i < totalParts; i++) {
      const chunk = payloadStr.slice(i * BRIDGE_CHUNK_CHARS, (i + 1) * BRIDGE_CHUNK_CHARS);
      this.sendToPage({
        'v': BRIDGE_PROTOCOL_VERSION,
        'type': 'reply',
        'id': id,
        'part': { 'i': i, 'of': totalParts } as Record<string, Object>,
        'chunk': chunk
      } as Record<string, Object>);
    }
  }

  private handlePageMessage(json: string): void {
    if (this.disposed) {
      return;
    }
    let msg: Record<string, Object>;
    try {
      msg = JSON.parse(json) as Record<string, Object>;
    } catch {
      return;
    }

    const type = msg['type'] as string;
    if (type === 'ready') {
      this.handleReady(msg);
    } else if (type === 'request') {
      this.handleRequest(msg);
    } else if (type === 'subscribe') {
      this.handleSubscribe(msg);
    } else if (type === 'cancel') {
      this.handleCancel(msg);
    } else if (type === 'notify') {
      this.handleNotify(msg);
    }
  }

  private handleReady(msg: Record<string, Object>): void {
    const requestedKeys = Array.isArray(msg['storageKeys']) ? (msg['storageKeys'] as string[]) : [];
    this.lastReadyStorageKeys = requestedKeys;
    this.backClaimed = false;
    this.currentHref = `/h/${this.host.id}`;
    this.initSent = true;
    this.sendInitFrame(requestedKeys);
  }

  private sendInitFrame(requestedKeys: string[]): void {
    const store = HostStore.getInstance();
    const storageOut: Record<string, string> = {};
    for (let i = 0; i < requestedKeys.length; i++) {
      const k = requestedKeys[i];
      const v = store.getWebStorageValue(k);
      if (v !== null) {
        storageOut[k] = v;
      }
    }

    const pageRoutes: string[] = [];
    const pageRouteGrants: Array<Record<string, Object>> = [];
    const allGrantsSet: Set<string> = new Set(BRIDGE_SHELL_GRANTS);
    if (this.bundle.manifest.routes) {
      for (let i = 0; i < this.bundle.manifest.routes.length; i++) {
        const r = this.bundle.manifest.routes[i];
        pageRoutes.push(r.pathname);
        const mergedRouteGrants: string[] = [];
        for (let j = 0; j < r.grants.length; j++) {
          mergedRouteGrants.push(r.grants[j]);
          allGrantsSet.add(r.grants[j]);
        }
        if (r.optionalGrants) {
          for (let j = 0; j < r.optionalGrants.length; j++) {
            mergedRouteGrants.push(r.optionalGrants[j]);
            allGrantsSet.add(r.optionalGrants[j]);
          }
        }
        pageRouteGrants.push({
          'pathname': r.pathname,
          'grants': mergedRouteGrants
        } as Record<string, Object>);
      }
    }
    const allGrants: string[] = Array.from(allGrantsSet);

    const initFrame: Record<string, Object> = {
      'v': BRIDGE_PROTOCOL_VERSION,
      'type': 'init',
      'sessionId': this.sessionId,
      'buildId': this.bundle.buildId,
      'connection': this.formatConnectionSnapshot(this.rpc.getSnapshot()) as Object,
      'grants': {
        'rpc': { 'maxPendingRequests': 64, 'maxSubscriptions': 32 } as Record<string, Object>,
        'native': allGrants
      } as Record<string, Object>,
      'route': {
        'pathname': `/h/${this.host.id}`,
        'params': { 'hostId': this.host.id } as Record<string, Object>
      } as Record<string, Object>,
      'safeAreaInsets': {
        'top': this.safeAreaInsets.top,
        'right': this.safeAreaInsets.right,
        'bottom': this.safeAreaInsets.bottom,
        'left': this.safeAreaInsets.left
      } as Record<string, Object>,
      'keyboardInset': this.keyboardInset,
      'colorScheme': store.getColorScheme(),
      'uiLocale': 'zh-CN',
      'host': {
        'id': this.host.id,
        'name': this.host.name,
        'lastKnownMachineName': this.host.lastKnownMachineName ?? this.host.name,
        'lastKnownHostPlatform': this.host.lastKnownHostPlatform ?? 'darwin',
        'endpoint': this.host.endpoint,
        'lastConnected': this.host.lastConnected
      } as Record<string, Object>,
      'hostStatus': this.hostStatus,
      'hostStatusComplete': true,
      'storage': storageOut,
      'pageRoutes': pageRoutes,
      'pageRouteGrants': pageRouteGrants,
      'ownsHostArea': true
    };
    this.sendToPage(initFrame);
  }

  private substitutePageClientIdentity(params: Object | undefined): Object | undefined {
    if (!params || typeof params !== 'object' || Array.isArray(params)) {
      return params;
    }
    const clientIdentity = this.host.deviceId;
    if (!clientIdentity) {
      return params;
    }
    const src = params as Record<string, Object>;
    const identityFields: string[] = ['client', 'mobileClient'];
    let needsClone = false;
    for (let i = 0; i < identityFields.length; i++) {
      const f = identityFields[i];
      const val = src[f];
      if (val && typeof val === 'object' && !Array.isArray(val)) {
        const rec = val as Record<string, Object>;
        if (rec['id'] === BRIDGE_PAGE_CLIENT_ID) {
          needsClone = true;
          break;
        }
      }
    }
    if (!needsClone) {
      return params;
    }
    const next: Record<string, Object> = {};
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if ((k === 'client' || k === 'mobileClient') && src[k] && typeof src[k] === 'object' && !Array.isArray(src[k])) {
        const rec = src[k] as Record<string, Object>;
        if (rec['id'] === BRIDGE_PAGE_CLIENT_ID) {
          const cloned: Record<string, Object> = {};
          const subKeys = Object.keys(rec);
          for (let j = 0; j < subKeys.length; j++) {
            cloned[subKeys[j]] = rec[subKeys[j]];
          }
          cloned['id'] = clientIdentity;
          next[k] = cloned;
          continue;
        }
      }
      next[k] = src[k];
    }
    return next;
  }

  private handleRequest(msg: Record<string, Object>): void {
    const id = msg['id'] as string;
    const method = msg['method'] as string;
    const rawParams = msg['params'] as Object | undefined;
    const envelope = msg['envelope'] as Record<string, Object> | undefined;
    const options = msg['options'] as Record<string, Object> | undefined;
    const timeoutMs = options && typeof options['timeoutMs'] === 'number'
      ? (options['timeoutMs'] as number)
      : 30000;

    if (method.startsWith('native.')) {
      this.handleNativeVerb(id, method, rawParams).catch((e: Error) => {
        this.sendReplyToPage(id, {
          id,
          ok: false,
          error: { code: 'native_verb_error', message: e.message }
        });
      });
      return;
    }

    const params = this.substitutePageClientIdentity(rawParams);
    this.rpc.sendRequest(method, params, timeoutMs, envelope)
      .then((resp: RpcResponse) => {
        if (!resp.ok || method.startsWith('terminal.')) {
          hilog.info(
            0xFF00,
            'OrcaRpc',
            'RPC %{public}s -> ok=%{public}s err=%{public}s res=%{public}s',
            method,
            String(resp.ok),
            resp.error ? JSON.stringify(resp.error) : '',
            resp.result ? JSON.stringify(resp.result).slice(0, 160) : ''
          );
        }
        const reply: RpcResponse = {
          id,
          ok: resp.ok,
          result: resp.result,
          error: resp.error,
          _meta: resp._meta
        };
        this.sendReplyToPage(id, reply);
      })
      .catch((e: Error) => {
        hilog.error(0xFF00, 'OrcaRpc', 'RPC %{public}s threw: %{public}s', method, e.message);
        this.sendReplyToPage(id, {
          id,
          ok: false,
          error: { code: 'rpc_failed', message: e.message }
        });
      });
  }

  private async handleNativeVerb(id: string, method: string, params?: Object): Promise<void> {
    const p = (params ?? {}) as Record<string, Object>;
    if (method === 'native.clipboard.write') {
      const value = typeof p['value'] === 'string' ? (p['value'] as string) : '';
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
      this.sendReplyToPage(id, { id, ok: true, result: { 'written': true } as Record<string, Object> });
      return;
    }
    if (method === 'native.clipboard.read') {
      const sysBoard = pasteboard.getSystemPasteboard();
      const data = await sysBoard.getData();
      const text = data.getPrimaryText() ?? '';
      this.sendReplyToPage(id, { id, ok: true, result: { 'value': text } as Record<string, Object> });
      return;
    }
    if (method === 'native.storage.read') {
      const key = typeof p['key'] === 'string' ? (p['key'] as string) : '';
      const val = HostStore.getInstance().getWebStorageValue(key);
      this.sendReplyToPage(id, { id, ok: true, result: { 'value': val } as Record<string, Object | null> });
      return;
    }
    if (method === 'native.store.rows') {
      const action = p['action'] as string;
      const table = typeof p['table'] === 'string' ? (p['table'] as string) : 'cache';
      if (action === 'read') {
        const keys = Array.isArray(p['keys']) ? (p['keys'] as string[]) : [];
        const values = HostStore.getInstance().readDeviceStoreRows(this.host.id, table, keys);
        this.sendReplyToPage(id, {
          id,
          ok: true,
          result: { 'values': values, 'deferred': [] } as Record<string, Object>
        });
        return;
      }
      if (action === 'write') {
        const rawOps = Array.isArray(p['ops']) ? (p['ops'] as Array<Record<string, Object | null>>) : [];
        const ops: DeviceStoreWriteOp[] = [];
        for (let i = 0; i < rawOps.length; i++) {
          const k = rawOps[i]['key'];
          const v = rawOps[i]['value'];
          if (typeof k === 'string') {
            ops.push({ key: k, value: typeof v === 'string' ? v : null });
          }
        }
        await HostStore.getInstance().writeDeviceStoreRows(this.host.id, table, ops);
        this.sendReplyToPage(id, { id, ok: true, result: { 'written': true } as Record<string, Object> });
        return;
      }
    }
    if (method === 'native.link.open') {
      const url = typeof p['url'] === 'string' ? (p['url'] as string) : '';
      const opened = await this.openExternalUrl(url);
      this.sendReplyToPage(id, { id, ok: true, result: { 'opened': opened } as Record<string, Object> });
      return;
    }
    if (method === 'native.a11y.announce') {
      this.sendReplyToPage(id, { id, ok: true, result: { 'announced': true } as Record<string, Object> });
      return;
    }
    this.sendReplyToPage(id, {
      id,
      ok: false,
      error: { code: 'native_verb_ungranted', message: `Native verb '${method}' is not enabled yet` }
    });
  }

  private handleSubscribe(msg: Record<string, Object>): void {
    const id = msg['id'] as string;
    const method = msg['method'] as string;
    const params = this.substitutePageClientIdentity(msg['params'] as Object | undefined);
    const envelope = msg['envelope'] as Record<string, Object> | undefined;

    this.activeSubIds.add(id);
    this.streamSeqMap.set(id, 0);

    this.rpc.subscribe(
      id,
      method,
      params,
      {
        onEvent: (payload: Object) => {
          const seq = this.streamSeqMap.get(id) ?? 0;
          this.streamSeqMap.set(id, seq + 1);
          this.sendToPage({
            'v': BRIDGE_PROTOCOL_VERSION,
            'type': 'event',
            'id': id,
            'seq': seq,
            'payload': payload
          } as Record<string, Object>);
        },
        onBinary: (bytes: Uint8Array) => {
          const seq = this.streamSeqMap.get(id) ?? 0;
          this.streamSeqMap.set(id, seq + 1);
          this.sendToPage({
            'v': BRIDGE_PROTOCOL_VERSION,
            'type': 'event',
            'id': id,
            'seq': seq,
            'payload': { 'binaryB64': toBase64(bytes) } as Record<string, Object>
          } as Record<string, Object>);
        },
        onEnd: (reason: string) => {
          this.activeSubIds.delete(id);
          this.streamSeqMap.delete(id);
          this.sendToPage({
            'v': BRIDGE_PROTOCOL_VERSION,
            'type': 'end',
            'id': id,
            'reason': reason
          } as Record<string, Object>);
        },
        onError: (err: RpcErrorPayload) => {
          this.activeSubIds.delete(id);
          this.streamSeqMap.delete(id);
          this.sendToPage({
            'v': BRIDGE_PROTOCOL_VERSION,
            'type': 'error',
            'id': id,
            'error': err as Object
          } as Record<string, Object>);
        }
      },
      envelope
    );
  }

  private handleCancel(msg: Record<string, Object>): void {
    const id = msg['id'] as string;
    const target = msg['target'] as string;
    if (target === 'subscription') {
      this.activeSubIds.delete(id);
      this.streamSeqMap.delete(id);
      this.rpc.unsubscribe(id);
    }
  }

  private handleNotify(msg: Record<string, Object>): void {
    const name = msg['name'] as string;
    if (name === 'foreground' || name === 'livenessProbe') {
      this.rpc.probeOrReconnect();
    } else if (name === 'storage') {
      const key = msg['key'] as string;
      const value = msg['value'] === null ? null : String(msg['value'] ?? '');
      HostStore.getInstance().setWebStorageValue(key, value).catch(() => {});
    } else if (name === 'navigate-back') {
      this.navCallbacks.onNavigateBack();
    } else if (name === 'backClaim') {
      this.backClaimed = msg['claimed'] === true;
    } else if (name === 'pageLocation') {
      if (typeof msg['href'] === 'string') {
        const rawHref = msg['href'] as string;
        const qIdx = rawHref.indexOf('?');
        this.currentHref = qIdx >= 0 ? rawHref.slice(0, qIdx) : rawHref;
      }
    } else if (name === 'externalLink') {
      const url = msg['url'] as string;
      this.openExternalUrl(url).catch(() => {});
    } else if (name === 'haptics') {
      try {
        vibrator.startVibration({ type: 'time', duration: 15 }, { id: 0, usage: 'touch' });
      } catch {
        // simulator may not support vibrator
      }
    } else if (name === 'pagePainted') {
      if (this.navCallbacks.onPagePainted) {
        this.navCallbacks.onPagePainted();
      }
    } else if (name === 'fault') {
      const errObj = msg['error'] as Record<string, Object> | undefined;
      const errMsg = errObj && typeof errObj['message'] === 'string'
        ? (errObj['message'] as string)
        : 'Web shell reported a fault';
      if (this.navCallbacks.onFault) {
        this.navCallbacks.onFault(errMsg);
      }
    }
  }

  private async openExternalUrl(url: string): Promise<boolean> {
    if (!url.startsWith('https://') && !url.startsWith('http://') && !url.startsWith('mailto:')) {
      return false;
    }
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: url
      };
      await this.context.startAbility(want);
      return true;
    } catch {
      return false;
    }
  }
}
