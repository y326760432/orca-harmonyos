import { describe, beforeAll, afterAll, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { http, socket, webSocket } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import {
  applyClipboardProxyText,
  buildRecoveredProxyFormAfterClearFailure,
  computeProxyPageCapabilities,
  defaultNetworkProxyConfig,
  evaluateProxyPageLoadPhase,
  formatProxySummary,
  isValidProxyHost,
  NetworkProxyConfig,
  normalizeProxyHost,
  PairingInviteGuard,
  parseProxyUri,
  parseProxyUriDetailed,
  ProxySettingsFormDraft,
  ResolvedProxyConfig,
  sanitizeNetworkProxyConfig,
  validateProxyInput
} from '../../../main/ets/transport/proxy/ProxyConfig';
import { ProxyCredentialStore } from '../../../main/ets/transport/proxy/ProxyCredentialStore';
import {
  classifyEndpointScope,
  classifyHostScope,
  isIpv6Literal,
  ProxyPersistenceDriver,
  ProxyRoutingPolicy,
  ProxyRoutingStateListener
} from '../../../main/ets/transport/proxy/ProxyRoutingPolicy';
import {
  buildSocks5AuthPacket,
  LocalProxyBridge,
  parseSocks5AuthReply,
  parseSocks5ConnectReply
} from '../../../main/ets/transport/proxy/LocalProxyBridge';
import { preferences } from '@kit.ArkData';
import { ProxyTester } from '../../../main/ets/transport/proxy/ProxyTester';
import {
  ARKWEB_STATIC_BYPASS_RULES,
  ArkWebProxyManager
} from '../../../main/ets/transport/proxy/ArkWebProxyManager';
import { ConnectionListener, OrcaRpcClient, RpcConnectionSnapshot } from '../../../main/ets/transport/rpc/OrcaRpcClient';
import { ImagePreviewCache, RemoteImageDownloadEnv } from '../../../main/ets/services/ImagePreviewCache';
import { HostStore, PairedHostRecord, PersistedProxyState } from '../../../main/ets/storage/HostStore';

const HOST_IP = '10.0.2.2';
const CTRL_BASE = `http://${HOST_IP}:18099`;
const AUTH_USER = 'orca';
const AUTH_PASS = 'secret123';
const TAG = 'ProxyProdTest';
const encoder = new util.TextEncoder();

function logInfo(id: string, detail: string): void {
  hilog.info(0xFF00, TAG, 'PROD_TEST | %{public}s | %{public}s', id, detail);
}

async function downloadCaPem(): Promise<string> {
  const req = http.createHttp();
  try {
    const resp = await req.request(`${CTRL_BASE}/ca.pem`, {
      method: http.RequestMethod.GET,
      usingProxy: false,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 5000,
      readTimeout: 5000
    });
    if (resp.responseCode !== 200) {
      throw new Error(`ca.pem HTTP ${resp.responseCode}`);
    }
    return resp.result as string;
  } finally {
    req.destroy();
  }
}

async function fetchHarnessStats(): Promise<Record<string, Object>> {
  const req = http.createHttp();
  try {
    const resp = await req.request(`${CTRL_BASE}/stats`, {
      method: http.RequestMethod.GET,
      usingProxy: false,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 5000,
      readTimeout: 5000
    });
    return JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
  } finally {
    req.destroy();
  }
}

async function resetHarnessStats(): Promise<void> {
  const req = http.createHttp();
  try {
    await req.request(`${CTRL_BASE}/reset`, {
      method: http.RequestMethod.POST,
      usingProxy: false,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 5000,
      readTimeout: 5000
    });
  } finally {
    req.destroy();
  }
}

function wsRoundTrip(
  url: string,
  options: webSocket.WebSocketRequestOptions,
  payload: string,
  timeoutMs: number = 8000
): Promise<string> {
  return new Promise<string>((resolve, reject) => {
    const ws = webSocket.createWebSocket();
    let done = false;
    const timer = setTimeout(() => {
      if (!done) {
        done = true;
        try {
          ws.close();
        } catch {
          // ignore
        }
        reject(new Error(`WS timeout ${timeoutMs}ms`));
      }
    }, timeoutMs);

    const finishOk = (val: string): void => {
      if (done) {
        return;
      }
      done = true;
      clearTimeout(timer);
      try {
        ws.close();
      } catch {
        // ignore
      }
      resolve(val);
    };

    const finishErr = (err: Error): void => {
      if (done) {
        return;
      }
      done = true;
      clearTimeout(timer);
      try {
        ws.close();
      } catch {
        // ignore
      }
      reject(err);
    };

    ws.on('open', () => {
      ws.send(payload, (err: BusinessError) => {
        if (err) {
          finishErr(new Error(`send err: ${err.code}`));
        }
      });
    });
    ws.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
      if (err) {
        finishErr(new Error(`msg err: ${err.code}`));
        return;
      }
      finishOk(typeof value === 'string' ? value : `bin:${value.byteLength}`);
    });
    ws.on('error', (err: BusinessError) => finishErr(new Error(`ws err: ${err.code}`)));
    ws.on('close', (_err: BusinessError, res: webSocket.CloseResult) => {
      if (!done) {
        finishErr(new Error(`ws close: ${res.code}`));
      }
    });
    ws.connect(url, options, (err: BusinessError) => {
      if (err) {
        finishErr(new Error(`connect err: ${err.code}`));
      }
    });
  });
}

function sendRawConnectAndReadStatus(port: number, rawRequest: string): Promise<number> {
  return new Promise<number>((resolve, reject) => {
    const tcp = socket.constructTCPSocketInstance();
    let settled = false;
    const decoder = util.TextDecoder.create('utf-8');
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        tcp.close().catch(() => {});
        reject(new Error('raw connect timeout'));
      }
    }, 4000);

    const finish = (code: number): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      tcp.close().catch(() => {});
      resolve(code);
    };

    tcp.on('message', (info: socket.SocketMessageInfo) => {
      const text = decoder.decodeToString(new Uint8Array(info.message));
      const m = /^HTTP\/\d\.\d\s+(\d{3})/.exec(text);
      finish(m ? parseInt(m[1], 10) : 0);
    });
    tcp.on('error', () => finish(-1));
    tcp.connect({ address: { address: '127.0.0.1', port, family: 1 }, timeout: 3000 })
      .then(() => tcp.send({ data: encoder.encodeInto(rawRequest).buffer }))
      .catch(() => finish(-1));
  });
}

export default function proxyProductionTest(): void {
  describe('ProxyProductionSuite', () => {
    let caPem: string = '';
    let caPath: string = '';

    beforeAll(async () => {
      caPem = await downloadCaPem();
      const ctx = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      caPath = `${ctx.cacheDir}/prod_phase05_ca.pem`;
      const f = fs.openSync(caPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
      try {
        fs.writeSync(f.fd, caPem);
      } finally {
        fs.closeSync(f.fd);
      }
    });

    afterAll(async () => {
      await LocalProxyBridge.getInstance().stop();
    });

    // Unit 1: URI Parsing, Validation, Summary & Scope Classification
    it('U1_config_parser_validation_and_scope_rules', 0, () => {
      const p1 = parseProxyUri('socks5h://user%401:p%3Ass@sg.proxy.example:1080');
      expect(p1 !== null).assertTrue();
      expect(p1?.protocol).assertEqual('socks5');
      expect(p1?.host).assertEqual('sg.proxy.example');
      expect(p1?.port).assertEqual(1080);
      expect(p1?.username).assertEqual('user@1');
      expect(p1?.password).assertEqual('p:ss');

      const p2 = parseProxyUri('https://[2001:db8::1]:8443');
      expect(p2?.protocol).assertEqual('https');
      expect(p2?.host).assertEqual('2001:db8::1');
      expect(p2?.port).assertEqual(8443);
      expect(isIpv6Literal(p2?.host ?? '')).assertTrue();

      expect(validateProxyInput(true, '', '1080', '', '').length > 0).assertTrue();
      expect(validateProxyInput(true, 'a.com', '70000', '', '').length > 0).assertTrue();
      expect(validateProxyInput(true, 'a.com', '1080', 'u', '').length > 0).assertTrue();
      expect(validateProxyInput(true, 'a.com', '1080', 'u', 'p')).assertEqual('');

      const cfg = defaultNetworkProxyConfig();
      cfg.enabled = true;
      cfg.protocol = 'socks5';
      cfg.host = 'sg.example.com';
      cfg.port = 1080;
      cfg.username = 'secretuser';
      const summary = formatProxySummary(cfg);
      expect(summary).assertEqual('智能 · SOCKS5');
      expect(summary.includes('secretuser')).assertFalse();

      // Private / Tailscale / Single-label vs Public
      expect(classifyEndpointScope('ws://192.168.1.5:6768')).assertEqual('private');
      expect(classifyEndpointScope('ws://100.88.1.2:6768')).assertEqual('private');
      expect(classifyEndpointScope('wss://mac-studio.tail1234.ts.net:6768')).assertEqual('private');
      expect(classifyEndpointScope('ws://mac-studio:6768')).assertEqual('private');
      expect(classifyEndpointScope('https://orca-preview.local/index.html')).assertEqual('private');
      expect(classifyEndpointScope('https://[::1]:8080')).assertEqual('private');
      expect(classifyEndpointScope('https://[fd12:3456::1]:8080')).assertEqual('private');
      expect(classifyEndpointScope('wss://relay.orca.dev/v1/connect/abc')).assertEqual('public');
      expect(classifyEndpointScope('wss://corp.internal.example.com', ['*.internal.example.com'])).assertEqual('private');
      // ArkWeb private bypass rules must include full RFC1918, CGNAT, and IPv6 private ranges
      expect(ARKWEB_STATIC_BYPASS_RULES.includes('172.16.0.0/12')).assertTrue();
      expect(ARKWEB_STATIC_BYPASS_RULES.includes('100.64.0.0/10')).assertTrue();
      expect(ARKWEB_STATIC_BYPASS_RULES.includes('fc00::/7')).assertTrue();
      expect(ARKWEB_STATIC_BYPASS_RULES.includes('fe80::/10')).assertTrue();
      expect(ARKWEB_STATIC_BYPASS_RULES.includes('::1/128')).assertTrue();

      logInfo('U1', 'PASS');
    });

    // T7 Strict: AssetStoreKit exact NOT_FOUND code 24000002 assertion (isolated test alias prefix)
    it('T7_strict_credential_store_lifecycle', 0, async () => {
      const prefix = 'horca_test_t7_pwd_v';
      const store = new ProxyCredentialStore(prefix);
      const ver = 9991;
      await store.removeVersion(ver);
      await store.savePassword(ver, 'top_secret_v1');
      store.clearMemoryCache();
      const loaded = await store.loadPassword(ver);
      expect(loaded).assertEqual('top_secret_v1');

      await store.removeVersion(ver);
      let notFoundCode = 0;
      const q: asset.AssetMap = new Map();
      q.set(asset.Tag.ALIAS, encoder.encodeInto(`${prefix}${ver}`));
      q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      try {
        await asset.query(q);
      } catch (e) {
        notFoundCode = (e as BusinessError).code;
      }
      expect(notFoundCode).assertEqual(24000002);
      logInfo('T7_STRICT', `PASS notFoundCode=${notFoundCode}`);
    });

    // T8 (Phase 0.5 P0): Wrong proxy password classification via ProxyTester + LocalProxyBridge
    it('T8_wrong_proxy_password_classified_as_proxy_auth_failed', 0, async () => {
      // 1. ProxyTester on HTTP Auth (18202) with wrong password
      const httpBad: ResolvedProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18202,
        username: AUTH_USER, password: 'WRONG', credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const rHttp = await ProxyTester.test(httpBad, 'mock-relay.test', 18102);
      expect(rHttp.ok).assertFalse();
      expect(rHttp.errorCode).assertEqual('proxy_auth_failed');

      // 2. ProxyTester on SOCKS5 Auth (18206) with wrong password
      const s5Bad: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: 'WRONG', credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const rS5 = await ProxyTester.test(s5Bad, 'mock-relay.test', 18102);
      expect(rS5.ok).assertFalse();
      expect(rS5.errorCode).assertEqual('proxy_auth_failed');

      // 3. Production LocalProxyBridge records exact proxy_auth_failed error code
      const bridge = new LocalProxyBridge();
      const lease = await bridge.acquireTargetLease(s5Bad, 'mock-relay.test', 18102, false);
      try {
        let failed = false;
        try {
          await wsRoundTrip(
            'wss://mock-relay.test:18102/t8',
            { caPath, proxy: { host: '127.0.0.1', port: lease.port, exclusionList: [] } },
            'x',
            4000
          );
        } catch {
          failed = true;
        }
        expect(failed).assertTrue();
        const rec = bridge.getLastTargetError('mock-relay.test', 18102);
        expect(rec?.code).assertEqual('proxy_auth_failed');
        logInfo('T8', `PASS http=${rHttp.errorCode} s5=${rS5.errorCode} bridge=${rec?.code}`);
      } finally {
        lease.release();
        await bridge.stop();
      }
    });

    // T9 (Phase 0.5 P0): Blackhole proxy handshake timeout closes upstream socket cleanly
    it('T9_blackhole_proxy_handshake_timeout', 0, async () => {
      const bridge = new LocalProxyBridge();
      bridge.configureLimitsForTest(4 * 1024 * 1024, 16 * 1024 * 1024, 1200, 1200, 5000);
      const blackholeCfg: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18105,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const lease = await bridge.acquireTargetLease(blackholeCfg, 'mock-relay.test', 18102, false);
      try {
        const t0 = Date.now();
        const status = await sendRawConnectAndReadStatus(
          lease.port,
          'CONNECT mock-relay.test:18102 HTTP/1.1\r\nHost: mock-relay.test:18102\r\n\r\n'
        );
        const elapsed = Date.now() - t0;
        let blackholeOpen = -1;
        for (let wait = 0; wait < 20; wait++) {
          await new Promise<void>((r) => setTimeout(r, 100));
          const harnessStats = await fetchHarnessStats();
          blackholeOpen = Number(harnessStats['blackholeOpenConnections'] ?? -1);
          if (blackholeOpen === 0 && bridge.getMetrics().activeTunnels === 0) {
            break;
          }
        }
        const rec = bridge.getLastTargetError('mock-relay.test', 18102);
        const m = bridge.getMetrics();
        logInfo('T9', `PASS status=${status} ms=${elapsed} errCode=${rec?.code} active=${m.activeTunnels} upSock=${m.activeUpstreamSockets} harnessOpen=${blackholeOpen}`);
        expect(status).assertEqual(504);
        expect(rec?.code).assertEqual('proxy_unreachable');
        expect(m.activeTunnels).assertEqual(0);
        expect(m.activeUpstreamSockets).assertEqual(0);
        expect(blackholeOpen).assertEqual(0);
      } finally {
        lease.release();
        await bridge.stop();
      }
    });

    // T10 (Phase 0.5 P0): Bounded per-tunnel & global queue backpressure triggers & releases cleanly
    it('T10_bounded_queue_backpressure_protection', 0, async () => {
      const bridge = new LocalProxyBridge();
      // Configure tight 16 KiB per-tunnel / 32 KiB global cap on a 512 KiB HTTPS response
      bridge.configureLimitsForTest(16 * 1024, 32 * 1024, 5000, 5000, 5000);
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const lease = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18104, true);
      const req = http.createHttp();
      try {
        let failed = false;
        try {
          await req.request('https://mock-relay.test:18104/large', {
            method: http.RequestMethod.GET,
            expectDataType: http.HttpDataType.ARRAY_BUFFER,
            caPath,
            usingProxy: {
              host: '127.0.0.1',
              port: lease.port,
              username: 'bridge',
              password: lease.localToken,
              exclusionList: []
            },
            connectTimeout: 5000,
            readTimeout: 5000
          });
        } catch {
          failed = true;
        }
        await new Promise<void>((r) => setTimeout(r, 200));
        const m = bridge.getMetrics();
        logInfo('T10', `PASS failed=${failed} globalQueuedAfter=${m.globalQueuedBytes} peakQueued=${m.peakGlobalQueuedBytes} active=${m.activeTunnels} upSock=${m.activeUpstreamSockets} rejectedBp=${m.rejectedBackpressure}`);
        expect(failed).assertTrue();
        expect(m.rejectedBackpressure > 0).assertTrue();
        expect(m.peakGlobalQueuedBytes <= 32 * 1024).assertTrue();
        expect(m.globalQueuedBytes).assertEqual(0);
        expect(m.activeTunnels).assertEqual(0);
        expect(m.activeUpstreamSockets).assertEqual(0);
      } finally {
        req.destroy();
        lease.release();
        await bridge.stop();
      }
    });

    // T11 (Phase 0.5 P0): Rapid connect/disconnect leak test (100 sequential cycles per v3 spec)
    it('T11_rapid_connect_disconnect_resource_release', 0, async () => {
      const bridge = new LocalProxyBridge();
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const lease = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18102, false);
      try {
        for (let i = 0; i < 100; i++) {
          const reply = await wsRoundTrip(
            'wss://mock-relay.test:18102/cycle',
            { caPath, proxy: { host: '127.0.0.1', port: lease.port, exclusionList: [] } },
            `c_${i}`,
            5000
          );
          expect(reply).assertEqual(`c_${i}`);
        }
        await new Promise<void>((r) => setTimeout(r, 300));
        const m = bridge.getMetrics();
        logInfo('T11', `PASS cycles=100 totalAccepted=${m.totalAccepted} active=${m.activeTunnels} upSock=${m.activeUpstreamSockets} inFlight=${m.inFlightHandshakes} queued=${m.globalQueuedBytes}`);
        expect(m.totalAccepted >= 100).assertTrue();
        expect(m.activeTunnels).assertEqual(0);
        expect(m.activeUpstreamSockets).assertEqual(0);
        expect(m.inFlightHandshakes).assertEqual(0);
        expect(m.globalQueuedBytes).assertEqual(0);
      } finally {
        lease.release();
        await bridge.stop();
      }
    });

    // T12 (Phase 0.5 P0): Untrusted HTTPS proxy cert AND untrusted target server cert rejected
    it('T12_https_proxy_and_target_untrusted_cert_rejected', 0, async () => {
      const httpsNoCa: ResolvedProxyConfig = {
        enabled: true, protocol: 'https', host: HOST_IP, port: 18204,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      // 1. Untrusted HTTPS proxy cert MUST be rejected by TLS validation
      const resFail = await ProxyTester.test(httpsNoCa, 'mock-relay.test', 18102);
      expect(resFail.ok).assertFalse();
      expect(resFail.errorCode === 'proxy_protocol_error' || resFail.errorCode === 'proxy_unreachable').assertTrue();

      // 2. Trusted HTTPS proxy cert succeeds
      const resOk = await ProxyTester.test(httpsNoCa, 'mock-relay.test', 18102, caPem);
      expect(resOk.ok).assertTrue();
      expect(resOk.steps.length).assertEqual(3);

      // 3. Trusted SOCKS5 proxy, but target wss:// uses self-signed cert WITHOUT caPath -> MUST reject
      const bridge = new LocalProxyBridge();
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const lease = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18102, false);
      let targetCertRejected = false;
      try {
        try {
          await wsRoundTrip(
            'wss://mock-relay.test:18102/no-ca',
            { proxy: { host: '127.0.0.1', port: lease.port, exclusionList: [] } },
            'x',
            4000
          );
        } catch {
          targetCertRejected = true;
        }
      } finally {
        lease.release();
        await bridge.stop();
      }
      expect(targetCertRejected).assertTrue();
      logInfo('T12', `PASS proxyUntrusted=${resFail.errorCode} proxyTrustedOk=${resOk.ok} targetCertRejected=${targetCertRejected}`);
    });

    // T13 (Phase 0.5 P0): Security Allowlist & Lease Auth Isolation
    it('T13_bridge_rejects_unregistered_private_and_bad_auth', 0, async () => {
      const bridge = new LocalProxyBridge();
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      // Register mock-relay.test:18104 with requireLocalAuth=true
      const leaseAuth = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18104, true);
      try {
        // 1. Unregistered public target -> 403
        const sUnreg = await sendRawConnectAndReadStatus(
          leaseAuth.port,
          'CONNECT evil.example.com:443 HTTP/1.1\r\nHost: evil.example.com:443\r\n\r\n'
        );
        expect(sUnreg).assertEqual(403);

        // 2. Private/loopback target -> 403 (ALWAYS blocked)
        const sPriv = await sendRawConnectAndReadStatus(
          leaseAuth.port,
          'CONNECT 127.0.0.1:18103 HTTP/1.1\r\nHost: 127.0.0.1:18103\r\n\r\n'
        );
        expect(sPriv).assertEqual(403);

        // 3. Registered target with requireLocalAuth=true but missing Proxy-Authorization -> 407
        const sNoAuth = await sendRawConnectAndReadStatus(
          leaseAuth.port,
          'CONNECT mock-relay.test:18104 HTTP/1.1\r\nHost: mock-relay.test:18104\r\n\r\n'
        );
        expect(sNoAuth).assertEqual(407);

        // 4. Lease auth isolation: acquire & release an open WS lease on same target,
        //    then verify auth is STILL enforced (407) for the remaining auth lease!
        const leaseOpen = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18104, false);
        leaseOpen.release();
        const sAfterOpenRelease = await sendRawConnectAndReadStatus(
          leaseAuth.port,
          'CONNECT mock-relay.test:18104 HTTP/1.1\r\nHost: mock-relay.test:18104\r\n\r\n'
        );
        expect(sAfterOpenRelease).assertEqual(407);

        const m = bridge.getMetrics();
        expect(m.rejectedUnregistered >= 1).assertTrue();
        expect(m.rejectedPrivate >= 1).assertTrue();
        expect(m.rejectedAuth >= 2).assertTrue();
        logInfo('T13', `PASS unreg=${sUnreg} priv=${sPriv} noAuth=${sNoAuth} afterOpenRelease=${sAfterOpenRelease}`);
      } finally {
        leaseAuth.release();
        await bridge.stop();
      }
    });

    // T14 (Phase 0.5 P1): Plain HTTP & public ws:// through production LocalProxyBridge -> SOCKS5
    it('T14_plain_http_and_ws_through_local_bridge', 0, async () => {
      const bridge = new LocalProxyBridge();
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const leaseHttp = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18103, true);
      const leaseWs = await bridge.acquireTargetLease(s5Ok, 'mock-relay.test', 18101, false);
      const req = http.createHttp();
      try {
        // Plain HTTP image over bridge -> SOCKS5
        const resp = await req.request('http://mock-relay.test:18103/image.png', {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          usingProxy: {
            host: '127.0.0.1',
            port: leaseHttp.port,
            username: 'bridge',
            password: leaseHttp.localToken,
            exclusionList: []
          },
          connectTimeout: 6000,
          readTimeout: 6000
        });
        expect(resp.responseCode).assertEqual(200);
        expect((resp.result as ArrayBuffer).byteLength > 20).assertTrue();

        // Plain ws:// over bridge -> SOCKS5
        const wsReply = await wsRoundTrip(
          'ws://mock-relay.test:18101/plain',
          { proxy: { host: '127.0.0.1', port: leaseWs.port, exclusionList: [] } },
          'hello_plain_ws'
        );
        expect(wsReply).assertEqual('hello_plain_ws');
        logInfo('T14', `PASS httpCode=${resp.responseCode} wsReply=${wsReply}`);
      } finally {
        req.destroy();
        leaseHttp.release();
        leaseWs.release();
        await bridge.stop();
      }
    });

    // T15 (Phase 0.5 P1): ArkWeb strict proxy state machine (timeout -> failed -> blocks public; retry -> ready -> allows)
    it('T15_arkweb_strict_proxy_state_machine_and_blocking', 0, async () => {
      const mgr = ArkWebProxyManager.getInstance();
      const strictNoAuthCfg = defaultNetworkProxyConfig();
      strictNoAuthCfg.enabled = true;
      strictNoAuthCfg.protocol = 'http';
      strictNoAuthCfg.host = HOST_IP;
      strictNoAuthCfg.port = 18201;
      strictNoAuthCfg.routingMode = 'always-relay';

      const strictAuthCfg = defaultNetworkProxyConfig();
      strictAuthCfg.enabled = true;
      strictAuthCfg.protocol = 'socks5';
      strictAuthCfg.host = HOST_IP;
      strictAuthCfg.port = 18206;
      strictAuthCfg.username = AUTH_USER;
      strictAuthCfg.hasPassword = true;
      strictAuthCfg.routingMode = 'always-relay';

      try {
        // 1. Simulate applyProxyOverride never calling back -> must enter 'failed' and block public URLs
        let applyCalls = 0;
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], _onDone: () => void) => {
            applyCalls += 1;
          },
          removeOverride: (onDone: () => void) => {
            onDone();
          }
        }, 120);

        const stFailed = await mgr.syncFromPolicy(strictNoAuthCfg, false);
        expect(stFailed).assertEqual('failed');
        expect(mgr.shouldBlockPublicWebRequest('https://cdn.example.com/app.js', strictNoAuthCfg)).assertTrue();
        expect(mgr.shouldBlockPublicWebRequest('http://192.168.1.10/local', strictNoAuthCfg)).assertFalse();
        expect(mgr.shouldBlockPublicWebRequest('https://appassets.local.invalid/index.html', strictNoAuthCfg)).assertFalse();

        // 2. Subsequent sync MUST retry (not stick to failed cache) and allow public loads once 'ready'
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], onDone: () => void) => {
            applyCalls += 1;
            onDone();
          },
          removeOverride: (onDone: () => void) => {
            onDone();
          }
        }, 120);
        const stReady = await mgr.syncFromPolicy(strictNoAuthCfg, false);
        expect(stReady).assertEqual('ready');
        expect(applyCalls >= 2).assertTrue();
        expect(mgr.shouldBlockPublicWebRequest('https://cdn.example.com/app.js', strictNoAuthCfg)).assertFalse();

        // 3. Authenticated proxy in strict mode always blocks public URLs while allowing private/local origins
        expect(mgr.shouldBlockPublicWebRequest('https://cdn.example.com/app.js', strictAuthCfg)).assertTrue();
        expect(mgr.shouldBlockPublicWebRequest('http://172.16.0.5/api', strictAuthCfg)).assertFalse();

        // 4. Restore real ArkWeb ProxyController driver and verify removeOverride cleanly returns to disabled
        mgr.configureForTest(null);
        await mgr.removeOverride();
        expect(mgr.getState()).assertEqual('disabled');
        logInfo('T15', `PASS failedState=${stFailed} readyState=${stReady} retries=${applyCalls}`);
      } finally {
        mgr.configureForTest(null);
      }
    });

    // T16 (Phase 0.5 P1): IPv6 URI parsing, scope classification, and SOCKS5 ATYP=0x04 IPv6 target tunnel
    it('T16_ipv6_parsing_classification_and_socks5_atyp4_tunnel', 0, async () => {
      // 1. IPv6 URI parsing
      const parsedV6 = parseProxyUri('socks5://orca:secret123@[2001:db8::1]:1080');
      expect(parsedV6 !== null).assertTrue();
      expect(parsedV6?.protocol).assertEqual('socks5');
      expect(parsedV6?.host).assertEqual('2001:db8::1');
      expect(parsedV6?.port).assertEqual(1080);
      expect(parsedV6?.username).assertEqual('orca');
      expect(parsedV6?.password).assertEqual('secret123');

      // 2. IPv6 private vs public scope classification
      expect(classifyEndpointScope('http://[::1]:8080/a')).assertEqual('private');
      expect(classifyEndpointScope('http://[fc00::1]:8080/a')).assertEqual('private');
      expect(classifyEndpointScope('http://[fe80::1]:8080/a')).assertEqual('private');
      expect(classifyEndpointScope('http://[::ffff:192.168.1.5]:8080/a')).assertEqual('private');
      expect(classifyEndpointScope('http://[2001:db8::1]:18103/image.png')).assertEqual('public');

      // 3. Real SOCKS5 IPv6 target (ATYP=0x04) through LocalProxyBridge -> PC harness (maps 2001:db8::1 -> 127.0.0.1)
      const bridge = new LocalProxyBridge();
      const s5Ok: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const leaseV6 = await bridge.acquireTargetLease(s5Ok, '2001:db8::1', 18103, true);
      const req = http.createHttp();
      try {
        const resp = await req.request('http://[2001:db8::1]:18103/image.png', {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          usingProxy: {
            host: '127.0.0.1',
            port: leaseV6.port,
            username: 'bridge',
            password: leaseV6.localToken,
            exclusionList: []
          },
          connectTimeout: 6000,
          readTimeout: 6000
        });
        expect(resp.responseCode).assertEqual(200);
        expect((resp.result as ArrayBuffer).byteLength > 20).assertTrue();
        logInfo('T16', `PASS ipv6HttpCode=${resp.responseCode} bytes=${(resp.result as ArrayBuffer).byteLength}`);
      } finally {
        req.destroy();
        leaseV6.release();
        await bridge.stop();
      }
    });

    // T17 (P0): Relay concurrent race — cancelled proxy restarts for paired host, never for first-time pairing
    it('T17_relay_concurrent_race_restarts_cancelled_proxy_fallback', 0, async () => {
      const smartProxyCfg: ResolvedProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18208,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      // Trigger relay proxy after 80ms so it races in parallel with slow relay direct (220ms),
      // gets cancelled when direct opens at 220ms, and MUST restart after direct drops mid-auth!
      OrcaRpcClient.configureForTest(caPath, 80, 18207);
      try {
        // Case A: Already-paired device (persistent resumeToken) -> cancelled proxy MUST restart and send 2nd auth
        await resetHarnessStats();
        const pairedHost: PairedHostRecord = {
          id: 'host_t17_paired',
          name: 'T17 Paired',
          endpoint: 'ws://127.0.0.1:1',
          publicKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
          deviceToken: 'dev_tok_t17',
          deviceId: 'dev_id_t17',
          deviceSecretKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
          lastConnected: Date.now(),
          relay: {
            directorUrl: 'https://mock-relay.test:18102',
            cellUrl: 'https://mock-relay.test:18102',
            relayHostId: 'relay_t17',
            assignmentEpoch: 1,
            resumeToken: 'resume_tok_t17',
            resumeExpiresAt: Date.now() + 60000
          }
        };
        const rpcPaired = new OrcaRpcClient(pairedHost, false);
        try {
          await rpcPaired.connectWithProxyOverrideForTest(smartProxyCfg);
        } catch {
          // Expected: harness replies invalid_credential on the 2nd (restarted proxy) relay-auth to terminate quickly
        } finally {
          rpcPaired.disconnect();
        }
        const stPaired = await fetchHarnessStats();
        const pairedAuths = Number(stPaired['t17RelayAuthCount'] ?? 0);
        const pairedProxyConns = Number(stPaired['t17ProxyConnectCount'] ?? 0);
        expect(pairedProxyConns >= 2).assertTrue();
        expect(pairedAuths).assertEqual(2);
        expect(rpcPaired.getLastErrorCode()).assertEqual('credential_rejected');

        // Case B: First-time pairing (one-shot inviteToken) -> cancelled proxy MUST NOT restart after direct sent auth
        await resetHarnessStats();
        const inviteHost: PairedHostRecord = {
          id: 'host_t17_invite',
          name: 'T17 Invite',
          endpoint: 'ws://127.0.0.1:1',
          publicKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
          deviceToken: 'dev_tok_t17',
          lastConnected: Date.now(),
          relay: {
            directorUrl: 'https://mock-relay.test:18102',
            cellUrl: 'https://mock-relay.test:18102',
            relayHostId: 'relay_t17',
            assignmentEpoch: 1,
            resumeToken: 'invite_tok_t17',
            resumeExpiresAt: Date.now() + 60000
          }
        };
        const rpcInvite = new OrcaRpcClient(inviteHost, true);
        try {
          await rpcInvite.connectWithProxyOverrideForTest(smartProxyCfg);
        } catch {
          // Expected: direct drops mid-auth and first-time pairing stops without re-submitting inviteToken
        } finally {
          rpcInvite.disconnect();
        }
        const stInvite = await fetchHarnessStats();
        const inviteAuths = Number(stInvite['t17RelayAuthCount'] ?? 0);
        expect(inviteAuths).assertEqual(1);
        expect(rpcInvite.wasInviteAuthSubmitted()).assertTrue();
        logInfo('T17', `PASS pairedAuths=${pairedAuths} pairedProxyConns=${pairedProxyConns} inviteAuths=${inviteAuths}`);
      } finally {
        OrcaRpcClient.configureForTest('');
      }
    });

    // T18 (P0): ArkWeb removeOverride timeout/error keeps remove-failed state and retries on next sync
    it('T18_arkweb_remove_override_failure_and_retry_cleanup', 0, async () => {
      const mgr = ArkWebProxyManager.getInstance();
      const enabledCfg = defaultNetworkProxyConfig();
      enabledCfg.enabled = true;
      enabledCfg.protocol = 'http';
      enabledCfg.host = HOST_IP;
      enabledCfg.port = 18201;
      enabledCfg.routingMode = 'always-relay';

      const disabledCfg = defaultNetworkProxyConfig();
      disabledCfg.enabled = false;

      let removeCalls = 0;
      try {
        // 1. Apply succeeds -> ready
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], onDone: () => void) => onDone(),
          removeOverride: (_onDone: () => void) => {
            removeCalls += 1;
            throw new Error('simulated removeOverride throw');
          }
        }, 100);
        const st1 = await mgr.syncFromPolicy(enabledCfg, false);
        expect(st1).assertEqual('ready');

        // 2. Disable proxy while removeOverride throws -> MUST stay 'remove-failed', NOT 'disabled'
        const st2 = await mgr.syncFromPolicy(disabledCfg, false);
        expect(st2).assertEqual('remove-failed');
        expect(removeCalls).assertEqual(1);

        // 3. Timeout on removeOverride -> still 'remove-failed'
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], onDone: () => void) => onDone(),
          removeOverride: (_onDone: () => void) => {
            removeCalls += 1;
            // intentionally never invokes _onDone
          }
        }, 100);
        await mgr.syncFromPolicy(enabledCfg, false);
        const st3 = await mgr.syncFromPolicy(disabledCfg, false);
        expect(st3).assertEqual('remove-failed');
        expect(removeCalls).assertEqual(2);

        // 4. Subsequent sync with working removeOverride retries and reaches 'disabled'
        let finalRemoveCalls = 0;
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], onDone: () => void) => onDone(),
          removeOverride: (onDone: () => void) => {
            finalRemoveCalls += 1;
            if (finalRemoveCalls === 1) {
              // Fail first attempt
              throw new Error('transient');
            }
            onDone();
          }
        }, 100);
        await mgr.syncFromPolicy(enabledCfg, false);
        const stFailOnce = await mgr.syncFromPolicy(disabledCfg, false);
        expect(stFailOnce).assertEqual('remove-failed');
        const stClean = await mgr.syncFromPolicy(disabledCfg, false);
        expect(stClean).assertEqual('disabled');
        expect(finalRemoveCalls).assertEqual(2);
        logInfo('T18', `PASS throwState=${st2} timeoutState=${st3} retryClean=${stClean} retries=${finalRemoveCalls}`);
      } finally {
        mgr.configureForTest(null);
      }
    });

    // T19 (P0): Config switch during LocalProxyBridge startup does not hijack or leave upstream null
    it('T19_bridge_config_switch_during_startup_generation_isolation', 0, async () => {
      const bridge = new LocalProxyBridge();
      const proxyA: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const proxyB: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      bridge.configureStartDelayForTest(250);
      try {
        let aRejected = false;
        const pA = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => {
            h.release();
          })
          .catch(() => {
            aRejected = true;
          });
        await new Promise<void>((r) => setTimeout(r, 60));
        bridge.configureStartDelayForTest(0);
        const leaseB = await bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false);
        await pA;

        const m = bridge.getMetrics();
        const up = bridge.getUpstreamForTest();
        expect(aRejected).assertTrue();
        expect(m.running).assertTrue();
        expect(up !== null).assertTrue();
        expect(up?.port).assertEqual(18206);
        expect(bridge.getActiveLeaseCount('mock-relay.test', 18102)).assertEqual(1);
        leaseB.release();
        logInfo('T19', `PASS aRejected=${aRejected} running=${m.running} upstreamPort=${up?.port}`);
      } finally {
        bridge.configureStartDelayForTest(0);
        await bridge.stop();
      }
    });

    // T20 (P0): Releasing a stale lease from a previous bridge generation does not delete new bridge's lease
    it('T20_old_bridge_lease_release_does_not_delete_new_bridge_lease', 0, async () => {
      const bridge = new LocalProxyBridge();
      const proxyA: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const proxyB: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      try {
        const leaseA = await bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false);
        // Switching to proxyB stops bridge gen A and starts bridge gen B
        const leaseB = await bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false);
        expect(bridge.getActiveLeaseCount('mock-relay.test', 18102)).assertEqual(1);

        // Stale release from gen A MUST NOT decrement gen B's lease count
        leaseA.release();
        expect(bridge.getActiveLeaseCount('mock-relay.test', 18102)).assertEqual(1);

        // Releasing gen B's lease decrements cleanly to 0
        leaseB.release();
        expect(bridge.getActiveLeaseCount('mock-relay.test', 18102)).assertEqual(0);
        logInfo('T20', 'PASS staleReleaseIgnored=true newReleaseZero=true');
      } finally {
        await bridge.stop();
      }
    });

    // T21 (P1): Manual & QR pairing invite-token re-submission guard
    it('T21_manual_pairing_invite_token_resubmission_guard', 0, () => {
      const guard = new PairingInviteGuard();
      expect(guard.isSubmitted('invite_abc_1')).assertFalse();
      expect(guard.isSubmitted('')).assertFalse();
      expect(guard.isSubmitted(undefined)).assertFalse();

      // After first submission, repeated clicks on manual Connect or returning from ProxySettings are blocked
      guard.markSubmitted('invite_abc_1');
      expect(guard.isSubmitted('invite_abc_1')).assertTrue();
      expect(guard.isSubmitted('  invite_abc_1  ')).assertTrue();

      // A freshly generated invite token is allowed
      expect(guard.isSubmitted('invite_xyz_2')).assertFalse();
      guard.clear();
      expect(guard.isSubmitted('invite_abc_1')).assertFalse();
      logInfo('T21', 'PASS');
    });

    // T22 (P1): SOCKS5 ProxyTester reflects actual negotiated auth method and supports IPv6 ATYP=0x04
    it('T22_socks5_tester_negotiated_auth_feedback_and_ipv6_atyp', 0, async () => {
      // 1. User filled credentials, but server (18205) negotiated No Auth (0x00)
      const s5NoAuthWithCreds: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const r1 = await ProxyTester.test(s5NoAuthWithCreds, 'mock-relay.test', 18102);
      expect(r1.ok).assertTrue();
      expect(r1.steps[1].label).assertEqual('服务器未要求验证账号密码');

      // 2. User left credentials blank and server (18205) negotiated No Auth (0x00)
      const s5NoAuthBlank: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const r2 = await ProxyTester.test(s5NoAuthBlank, 'mock-relay.test', 18102);
      expect(r2.ok).assertTrue();
      expect(r2.steps[1].label).assertEqual('服务器无需身份验证');

      // 3. Server (18206) negotiated username/password (0x02) + IPv6 target (ATYP=0x04)
      const s5AuthV6: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const r3 = await ProxyTester.test(s5AuthV6, '2001:db8::1', 18103);
      expect(r3.ok).assertTrue();
      expect(r3.steps[1].label).assertEqual('身份验证成功');
      expect(r3.steps[2].label).assertEqual('中继服务器隧道连通');
      logInfo('T22', `PASS noAuthWithCreds=${r1.steps[1].label} noAuthBlank=${r2.steps[1].label} authV6=${r3.steps[1].label}`);
    });

    // T23 (P1): IPv6 canonicalization (expanded loopback, hex/dotted IPv4-mapped) & FQDN trailing dots
    it('T23_ipv6_canonicalization_and_fqdn_trailing_dot_scope', 0, () => {
      expect(classifyHostScope('0:0:0:0:0:0:0:1')).assertEqual('private');
      expect(classifyHostScope('0000:0000:0000:0000:0000:0000:0000:0001')).assertEqual('private');
      expect(classifyHostScope('0:0:0:0:0:0:0:0')).assertEqual('private');
      expect(classifyHostScope('::ffff:c0a8:101')).assertEqual('private');
      expect(classifyHostScope('::ffff:172.16.2.3')).assertEqual('private');
      expect(classifyHostScope('::ffff:100.64.1.2')).assertEqual('private');
      expect(classifyHostScope('::ffff:0808:0808')).assertEqual('public');
      expect(classifyHostScope('::ffff:8.8.8.8')).assertEqual('public');
      expect(classifyHostScope('fe80::1%eth0')).assertEqual('private');
      expect(classifyHostScope('mac-studio.local.')).assertEqual('private');
      expect(classifyHostScope('localhost.')).assertEqual('private');
      expect(classifyHostScope('devbox.ts.net.')).assertEqual('private');
      expect(classifyHostScope('relay.example.com.')).assertEqual('public');
      logInfo('T23', 'PASS');
    });

    // T24 (P0): Multiple concurrent waiters on LocalProxyBridge startup MUST NOT restart bridge after stop()
    it('T24_concurrent_waiters_do_not_restart_bridge_after_stop', 0, async () => {
      const bridge = new LocalProxyBridge();
      const proxyA: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      bridge.configureStartDelayForTest(250);
      try {
        let rej1 = false;
        let rej2 = false;
        const p1 = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { rej1 = true; });
        const p2 = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { rej2 = true; });
        await new Promise<void>((r) => setTimeout(r, 60));
        await bridge.stop();
        await p1;
        await p2;
        const m = bridge.getMetrics();
        const up = bridge.getUpstreamForTest();
        expect(rej1).assertTrue();
        expect(rej2).assertTrue();
        expect(m.running).assertFalse();
        expect(up === null).assertTrue();
        logInfo('T24', `PASS rej1=${rej1} rej2=${rej2} running=${m.running}`);
      } finally {
        bridge.configureStartDelayForTest(0);
        await bridge.stop();
      }
    });

    // T25 (P0): Rapid A -> B -> C and dual-waiter A -> B bridge switches converge cleanly to latest config
    it('T25_bridge_rapid_a_b_c_switch_converges_cleanly', 0, async () => {
      const bridge = new LocalProxyBridge();
      const proxyA: ResolvedProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18202,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const proxyB: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const proxyC: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 2, routingMode: 'smart', bypassHosts: []
      };
      try {
        // Part 1: A -> B -> C rapid switch
        bridge.configureStartDelayForTest(220);
        let aRej = false;
        let bRej = false;
        const pA = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { aRej = true; });
        await new Promise<void>((r) => setTimeout(r, 40));
        const pB = bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { bRej = true; });
        await new Promise<void>((r) => setTimeout(r, 40));
        bridge.configureStartDelayForTest(0);
        const leaseC = await bridge.acquireTargetLease(proxyC, 'mock-relay.test', 18102, false);
        await pA;
        await pB;
        expect(aRej).assertTrue();
        expect(bRej).assertTrue();
        expect(bridge.getMetrics().running).assertTrue();
        expect(bridge.getUpstreamForTest()?.port).assertEqual(18206);
        expect(bridge.getActiveLeaseCount('mock-relay.test', 18102)).assertEqual(1);
        leaseC.release();
        await bridge.stop();

        // Part 2: Two waiters on A while switching to B -> both A waiters reject, B wins cleanly
        bridge.configureStartDelayForTest(220);
        let a1Rej = false;
        let a2Rej = false;
        const pA1 = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { a1Rej = true; });
        const pA2 = bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { a2Rej = true; });
        await new Promise<void>((r) => setTimeout(r, 50));
        bridge.configureStartDelayForTest(0);
        const leaseB = await bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false);
        await pA1;
        await pA2;
        expect(a1Rej).assertTrue();
        expect(a2Rej).assertTrue();
        expect(bridge.getUpstreamForTest()?.port).assertEqual(18205);
        leaseB.release();
        logInfo('T25', `PASS abc=(${aRej},${bRej},18206) dualWaiter=(${a1Rej},${a2Rej},18205)`);
      } finally {
        bridge.configureStartDelayForTest(0);
        await bridge.stop();
      }
    });

    // T26 (P0): Image download re-evaluates configEpoch on retry (never bypasses always-relay or reuses disabled proxy)
    it('T26_image_download_respects_config_epoch_on_retry', 0, async () => {
      const dummyPng = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

      // Scenario 1: Smart mode proxy fails while user switches to always-relay -> MUST NOT fall back to direct!
      let epoch1 = 1;
      let cfg1: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const calls1: boolean[] = [];
      const env1: RemoteImageDownloadEnv = {
        getConfigEpoch: () => epoch1,
        resolveConfig: async () => cfg1,
        isProxyPreferred: () => true,
        executeFetch: async (_u: string, withProxy: boolean): Promise<Uint8Array> => {
          calls1.push(withProxy);
          if (calls1.length === 1) {
            // Switch to always-relay mid-request
            cfg1 = {
              enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
              username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'always-relay', bypassHosts: []
            };
            epoch1 += 1;
            throw new Error('transient proxy failure');
          }
          return dummyPng;
        }
      };
      const res1 = await ImagePreviewCache.downloadRemoteImageBytesWithEnv('https://cdn.example.com/a.png', env1);
      expect(res1.byteLength).assertEqual(8);
      expect(calls1.length).assertEqual(2);
      expect(calls1[0]).assertTrue();
      expect(calls1[1]).assertTrue(); // NEVER direct!

      // Scenario 2: Smart mode direct fails while user disables proxy -> MUST NOT retry via old proxy!
      let epoch2 = 1;
      let cfg2: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const calls2: boolean[] = [];
      const env2: RemoteImageDownloadEnv = {
        getConfigEpoch: () => epoch2,
        resolveConfig: async () => cfg2,
        isProxyPreferred: () => false,
        executeFetch: async (_u: string, withProxy: boolean): Promise<Uint8Array> => {
          calls2.push(withProxy);
          if (calls2.length === 1) {
            // Disable proxy mid-request
            cfg2 = {
              enabled: false, protocol: 'socks5', host: '', port: 0,
              username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
            };
            epoch2 += 1;
            throw new Error('transient direct failure');
          }
          return dummyPng;
        }
      };
      const res2 = await ImagePreviewCache.downloadRemoteImageBytesWithEnv('https://cdn.example.com/b.png', env2);
      expect(res2.byteLength).assertEqual(8);
      expect(calls2.length).assertEqual(2);
      expect(calls2[0]).assertFalse();
      expect(calls2[1]).assertFalse(); // NEVER uses old disabled proxy!
      logInfo('T26', `PASS s1=${calls1.join(',')} s2=${calls2.join(',')}`);
    });

    // T27 (P0): Malformed proxy URIs, invalid ports, and credential-in-host persistence guard
    it('T27_malformed_proxy_uri_bad_ports_and_credential_persistence_guard', 0, () => {
      // 1. Credentialed URI with missing host MUST fail parsing & validation (even when disabled)
      const rEmptyHost = parseProxyUriDetailed('https://user:demo@');
      expect(rEmptyHost.status).assertEqual('invalid');
      expect(parseProxyUri('https://user:demo@') === null).assertTrue();
      expect(validateProxyInput(true, 'https://user:demo@', '443', '', '').length > 0).assertTrue();
      expect(validateProxyInput(false, 'https://user:demo@', '443', '', '').length > 0).assertTrue();

      // 2. Out-of-range port (99999) MUST fail parsing (never silently keep old port)
      const rPortOverflow = parseProxyUriDetailed('https://user:demo@b.test:99999');
      expect(rPortOverflow.status).assertEqual('invalid');
      expect(parseProxyUri('https://user:demo@b.test:99999') === null).assertTrue();

      // 3. Garbage port suffix (8080xyz) MUST fail parsing (never truncate to 8080)
      const rPortGarbage = parseProxyUriDetailed('https://user:demo@b.test:8080xyz');
      expect(rPortGarbage.status).assertEqual('invalid');
      expect(parseProxyUri('https://user:demo@b.test:8080xyz') === null).assertTrue();

      // 4. Defense-in-depth sanitize strips credentialed/malformed host before persistence
      const rawBad = JSON.parse('{"enabled":true,"protocol":"https","host":"https://user:demo@","port":443}') as Object;
      const sanitized = sanitizeNetworkProxyConfig(rawBad);
      expect(sanitized.host).assertEqual('');
      expect(isValidProxyHost('https://user:demo@')).assertFalse();
      expect(isValidProxyHost('b.test:8080')).assertFalse();
      expect(isValidProxyHost('b.test')).assertTrue();
      expect(isValidProxyHost('2001:db8::1')).assertTrue();
      logInfo('T27', 'PASS');
    });

    // T28 (P1): ArkWeb re-enable during in-flight removeOverride serializes cleanly to 'ready'
    it('T28_arkweb_reenable_during_inflight_remove_stays_ready', 0, async () => {
      const mgr = ArkWebProxyManager.getInstance();
      const proxyA = defaultNetworkProxyConfig();
      proxyA.enabled = true;
      proxyA.protocol = 'http';
      proxyA.host = HOST_IP;
      proxyA.port = 18201;
      proxyA.routingMode = 'always-relay';

      const disabledCfg = defaultNetworkProxyConfig();
      disabledCfg.enabled = false;

      let applyCalls = 0;
      let finishRemove: (() => void) | null = null;
      try {
        mgr.configureForTest({
          applyOverride: (_r: string, _b: string[], onDone: () => void) => {
            applyCalls += 1;
            onDone();
          },
          removeOverride: (onDone: () => void) => {
            finishRemove = onDone;
          }
        }, 1000);

        // 1. Apply proxy A -> ready
        const st1 = await mgr.syncFromPolicy(proxyA, false);
        expect(st1).assertEqual('ready');
        expect(applyCalls).assertEqual(1);

        // 2. Start disabling -> enters 'removing' while native callback is still pending
        const pDisable = mgr.syncFromPolicy(disabledCfg, false);
        expect(mgr.getState()).assertEqual('removing');

        // 3. Re-enable SAME proxy A before remove callback fires
        const pReenable = mgr.syncFromPolicy(proxyA, false);

        // 4. Now let the old remove callback complete
        await new Promise<void>((r) => setTimeout(r, 30));
        if (finishRemove !== null) {
          (finishRemove as () => void)();
        }
        await pDisable;
        const stFinal = await pReenable;

        expect(stFinal).assertEqual('ready');
        expect(mgr.getState()).assertEqual('ready');
        expect(applyCalls).assertEqual(2);
        expect(mgr.shouldBlockPublicWebRequest('https://cdn.example.com/a.js', proxyA)).assertFalse();
        logInfo('T28', `PASS applyCalls=${applyCalls} finalState=${stFinal}`);
      } finally {
        mgr.configureForTest(null);
      }
    });

    // T29 (P1): WebSocket dial lease is revoked immediately when socket opens while tunnel remains alive
    it('T29_ws_dial_lease_revoked_immediately_on_open', 0, async () => {
      const s5Strict: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'always-relay', bypassHosts: []
      };
      OrcaRpcClient.configureForTest(caPath, 1500, 0);
      const bridge = LocalProxyBridge.getInstance();
      await bridge.stop();

      const host: PairedHostRecord = {
        id: 'host_t29',
        name: 'T29 Host',
        endpoint: 'wss://mock-relay.test:18102/t29',
        publicKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        deviceToken: 'tok_t29',
        deviceId: 'dev_t29',
        deviceSecretKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        lastConnected: Date.now()
      };
      const rpc = new OrcaRpcClient(host, false);
      let leaseCountOnOpen = -1;
      let activeTunnelsOnOpen = -1;
      let sawHandshaking = false;
      const listener: ConnectionListener = {
        onStateChange: (snap: RpcConnectionSnapshot) => {
          if (snap.state === 'handshaking' && !sawHandshaking) {
            sawHandshaking = true;
            leaseCountOnOpen = bridge.getActiveLeaseCount('mock-relay.test', 18102);
            activeTunnelsOnOpen = bridge.getMetrics().activeTunnels;
            // Disconnect promptly once verified so test completes quickly
            setTimeout(() => rpc.disconnect(), 40);
          }
        }
      };
      rpc.addListener(listener);
      try {
        try {
          await rpc.connectWithProxyOverrideForTest(s5Strict);
        } catch {
          // Expected: disconnected intentionally after verifying open-time lease revocation
        }
        expect(sawHandshaking).assertTrue();
        expect(leaseCountOnOpen).assertEqual(0);
        expect(activeTunnelsOnOpen >= 1).assertTrue();
        logInfo('T29', `PASS leaseCountOnOpen=${leaseCountOnOpen} activeTunnelsOnOpen=${activeTunnelsOnOpen}`);
      } finally {
        rpc.removeListener(listener);
        rpc.disconnect();
        OrcaRpcClient.configureForTest('');
        await bridge.stop();
      }
    });

    // T30 (P0): Running bridge delayed close during A->B->C switch and A->B->stop never resurrects B
    it('T30_bridge_close_delay_switch_and_stop_do_not_resurrect_stale_config', 0, async () => {
      const bridge = new LocalProxyBridge();
      const proxyA: ResolvedProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18202,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 1, routingMode: 'smart', bypassHosts: []
      };
      const proxyB: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18205,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const proxyC: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
        username: AUTH_USER, password: AUTH_PASS, credentialVersion: 2, routingMode: 'smart', bypassHosts: []
      };
      try {
        // Case 1: A running -> B starts closing A (slow 220ms) -> C arrives at 50ms -> C MUST win & A closed
        const leaseA1 = await bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false);
        const closedBefore = bridge.getClosedServersCountForTest();
        bridge.configureCloseDelayForTest(220);
        let b1Rej = false;
        const pB1 = bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { b1Rej = true; });
        await new Promise<void>((r) => setTimeout(r, 50));
        bridge.configureCloseDelayForTest(0);
        const leaseC = await bridge.acquireTargetLease(proxyC, 'mock-relay.test', 18102, false);
        await pB1;
        expect(b1Rej).assertTrue();
        expect(bridge.getMetrics().running).assertTrue();
        expect(bridge.getUpstreamForTest()?.port).assertEqual(18206);
        expect(bridge.getClosedServersCountForTest() > closedBefore).assertTrue();
        leaseA1.release();
        leaseC.release();
        await bridge.stop();

        // Case 2: A running -> B starts closing A (slow 220ms) -> stop() at 50ms -> MUST stay stopped
        const leaseA2 = await bridge.acquireTargetLease(proxyA, 'mock-relay.test', 18102, false);
        bridge.configureCloseDelayForTest(220);
        let b2Rej = false;
        const pB2 = bridge.acquireTargetLease(proxyB, 'mock-relay.test', 18102, false)
          .then((h) => h.release())
          .catch(() => { b2Rej = true; });
        await new Promise<void>((r) => setTimeout(r, 50));
        bridge.configureCloseDelayForTest(0);
        await bridge.stop();
        await pB2;
        leaseA2.release();
        expect(b2Rej).assertTrue();
        expect(bridge.getMetrics().running).assertFalse();
        expect(bridge.getUpstreamForTest() === null).assertTrue();
        logInfo('T30', `PASS case1=(bRej=${b1Rej},port=18206) case2=(bRej=${b2Rej},running=false)`);
      } finally {
        bridge.configureCloseDelayForTest(0);
        await bridge.stop();
      }
    });

    // T31 (P0): configEpoch increments atomically with config commit BEFORE slow old-credential cleanup
    it('T31_policy_epoch_increments_before_old_credential_cleanup_for_image_retry', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      const creds: Map<number, string> = new Map();
      let holdRemoveOld: (() => void) | null = null;
      let savePromise: Promise<NetworkProxyConfig> | null = null;

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (cfg: NetworkProxyConfig) => {
          storedCfg = cfg;
        },
        clearConfig: async () => {
          storedCfg = defaultNetworkProxyConfig();
        },
        savePassword: async (v: number, p: string) => {
          creds.set(v, p);
        },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          await new Promise<void>((r) => {
            holdRemoveOld = () => {
              creds.delete(v);
              r();
            };
          });
        },
        clearPasswordCache: () => {}
      };

      const dummyPng = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
      policy.configureForTest(driver);
      try {
        const smartDraft: NetworkProxyConfig = {
          enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
          username: AUTH_USER, hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        await policy.saveConfig(smartDraft, 'oldPass');

        const calls: boolean[] = [];
        const env: RemoteImageDownloadEnv = {
          getConfigEpoch: () => policy.getConfigEpoch(),
          resolveConfig: () => policy.resolveActiveConfig(),
          isProxyPreferred: () => true,
          executeFetch: async (_u: string, withProxy: boolean): Promise<Uint8Array> => {
            calls.push(withProxy);
            if (calls.length === 1) {
              // Trigger save to always-relay whose old-credential deletion stays pending!
              const strictDraft: NetworkProxyConfig = {
                enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
                username: AUTH_USER, hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
              };
              savePromise = policy.saveConfig(strictDraft, 'newPass');
              // Give setConfig a microtask tick to commit while removePasswordVersion is still blocked
              await new Promise<void>((r) => setTimeout(r, 20));
              throw new Error('transient proxy failure');
            }
            return dummyPng;
          }
        };

        const bytes = await ImagePreviewCache.downloadRemoteImageBytesWithEnv('https://cdn.example.com/t31.png', env);
        expect(bytes.byteLength).assertEqual(8);
        expect(calls.length).assertEqual(2);
        expect(calls[0]).assertTrue();
        expect(calls[1]).assertTrue(); // Must observe updated configEpoch and stay on proxy!
        if (holdRemoveOld !== null) {
          (holdRemoveOld as () => void)();
        }
        if (savePromise !== null) {
          await savePromise;
        }
        logInfo('T31', `PASS calls=${calls.join(',')}`);
      } finally {
        if (holdRemoveOld !== null) {
          (holdRemoveOld as () => void)();
        }
        policy.configureForTest(null);
      }
    });

    // T32 (P0): Preferences flush failure rolls back in-memory config & removes only new password version
    it('T32_preferences_flush_failure_rolls_back_config_and_keeps_old_password', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      const creds: Map<number, string> = new Map();
      let failNextSet = false;

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (cfg: NetworkProxyConfig) => {
          const prevSnap = storedCfg;
          storedCfg = cfg; // simulate putSync mutating in-memory state
          if (failNextSet) {
            storedCfg = prevSnap; // mirror HostStore rollback on flush failure
            throw new Error('simulated preferences flush failure');
          }
        },
        clearConfig: async () => {
          storedCfg = defaultNetworkProxyConfig();
        },
        savePassword: async (v: number, p: string) => {
          creds.set(v, p);
        },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          creds.delete(v);
        },
        clearPasswordCache: () => {}
      };

      policy.configureForTest(driver);
      try {
        const oldDraft: NetworkProxyConfig = {
          enabled: true, protocol: 'https', host: 'old.example', port: 443,
          username: 'u1', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        const savedOld = await policy.saveConfig(oldDraft, 'oldSecret');
        const oldVer = savedOld.credentialVersion;
        expect(oldVer > 0).assertTrue();

        failNextSet = true;
        const newDraft: NetworkProxyConfig = {
          enabled: true, protocol: 'https', host: 'new.example', port: 8443,
          username: 'u2', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        let threw = false;
        try {
          await policy.saveConfig(newDraft, 'newSecret');
        } catch {
          threw = true;
        }
        expect(threw).assertTrue();
        const after = await policy.resolveActiveConfig();
        expect(after.host).assertEqual('old.example');
        expect(after.credentialVersion).assertEqual(oldVer);
        expect(after.password).assertEqual('oldSecret');
        expect(creds.size).assertEqual(1);
        logInfo('T32', `PASS host=${after.host} ver=${after.credentialVersion} credsSize=${creds.size}`);
      } finally {
        policy.configureForTest(null);
      }
    });

    // T33 (P0): Concurrent clearConfig() + saveConfig() execute serially with unique credential versions
    it('T33_concurrent_clear_and_save_serialized_without_deleting_new_password', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      const creds: Map<number, string> = new Map();

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (cfg: NetworkProxyConfig) => {
          await new Promise<void>((r) => setTimeout(r, 15));
          storedCfg = cfg;
        },
        clearConfig: async () => {
          await new Promise<void>((r) => setTimeout(r, 40));
          storedCfg = defaultNetworkProxyConfig();
        },
        savePassword: async (v: number, p: string) => {
          creds.set(v, p);
        },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          await new Promise<void>((r) => setTimeout(r, 30));
          creds.delete(v);
        },
        clearPasswordCache: () => {}
      };

      policy.configureForTest(driver);
      try {
        const oldDraft: NetworkProxyConfig = {
          enabled: true, protocol: 'socks5', host: 'old.example', port: 1080,
          username: 'u1', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        const savedOld = await policy.saveConfig(oldDraft, 'oldSecret');

        const newDraft: NetworkProxyConfig = {
          enabled: true, protocol: 'socks5', host: 'new.example', port: 2080,
          username: 'u2', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        // Launch clear and save concurrently without awaiting clear first
        const pClear = policy.clearConfig();
        const pSave = policy.saveConfig(newDraft, 'newSecret');
        await pClear;
        const savedNew = await pSave;

        const resolved = await policy.resolveActiveConfig();
        expect(savedNew.credentialVersion !== savedOld.credentialVersion).assertTrue();
        expect(resolved.host).assertEqual('new.example');
        expect(resolved.password).assertEqual('newSecret');
        expect(creds.has(savedOld.credentialVersion)).assertFalse();
        expect(creds.get(savedNew.credentialVersion)).assertEqual('newSecret');
        logInfo('T33', `PASS oldVer=${savedOld.credentialVersion} newVer=${savedNew.credentialVersion} passIntact=true`);
      } finally {
        policy.configureForTest(null);
      }
    });

    // T34 (P1): Strict IPv6 validation rejects malformed literals and normalizes bracketed IPv6 for ArkWeb
    it('T34_ipv6_strict_validation_and_bracket_normalization', 0, async () => {
      // 1. Malformed IPv6 literals MUST be rejected
      expect(isValidProxyHost('1:2:3')).assertFalse();
      expect(validateProxyInput(true, '1:2:3', '80', '', '').length > 0).assertTrue();
      expect(isValidProxyHost('[2001:::]')).assertFalse();
      expect(parseProxyUriDetailed('https://[2001:::]:80').status).assertEqual('invalid');

      // 2. Bracketed valid IPv6 is normalized to bare IPv6 in storage and single-bracketed in ArkWeb rule
      expect(isValidProxyHost('[2001:db8::1]')).assertTrue();
      expect(normalizeProxyHost('[2001:db8::1]')).assertEqual('2001:db8::1');
      const sanitized = sanitizeNetworkProxyConfig(
        JSON.parse('{"enabled":true,"protocol":"http","host":"[2001:db8::1]","port":8888}') as Object
      );
      expect(sanitized.host).assertEqual('2001:db8::1');

      const mgr = ArkWebProxyManager.getInstance();
      let capturedRule = '';
      try {
        mgr.configureForTest({
          applyOverride: (rule: string, _b: string[], onDone: () => void) => {
            capturedRule = rule;
            onDone();
          },
          removeOverride: (onDone: () => void) => onDone()
        }, 200);
        const cfgBracketed: NetworkProxyConfig = {
          enabled: true, protocol: 'http', host: '[2001:db8::1]', port: 8888,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        };
        await mgr.syncFromPolicy(cfgBracketed, false);
        expect(capturedRule).assertEqual('http://[2001:db8::1]:8888');
        logInfo('T34', `PASS sanitizedHost=${sanitized.host} arkWebRule=${capturedRule}`);
      } finally {
        mgr.configureForTest(null);
      }
    });

    // T35 (P1): Smart-mode proxy preference TTL expiry proactively triggers ArkWeb proxy removal
    it('T35_smart_preference_expiry_automatically_removes_arkweb_override', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      const mgr = ArkWebProxyManager.getInstance();
      const smartCfg: NetworkProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18201,
        username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const driver: ProxyPersistenceDriver = {
        getConfig: () => smartCfg,
        setConfig: async () => {},
        clearConfig: async () => {},
        savePassword: async () => {},
        loadPassword: async () => '',
        removePasswordVersion: async () => {},
        clearPasswordCache: () => {}
      };

      let applyCalls = 0;
      let removeCalls = 0;
      let expiredReason = '';
      const routingListener: ProxyRoutingStateListener = (reason: string) => {
        if (reason === 'preference_expired') {
          expiredReason = reason;
        }
        mgr.syncFromPolicy().catch(() => {});
      };

      policy.configureForTest(driver, 120);
      mgr.configureForTest({
        applyOverride: (_r: string, _b: string[], onDone: () => void) => {
          applyCalls += 1;
          onDone();
        },
        removeOverride: (onDone: () => void) => {
          removeCalls += 1;
          onDone();
        }
      }, 200);
      policy.addRoutingStateListener(routingListener);

      try {
        // Record smart-mode proxy preference -> ArkWeb applies override
        policy.recordTargetOutcome('relay:t35', true);
        await new Promise<void>((r) => setTimeout(r, 30));
        expect(policy.hasAnyProxyPreferredOnCurrentNetwork()).assertTrue();
        expect(mgr.getState()).assertEqual('ready');
        expect(applyCalls).assertEqual(1);

        // Wait past 120ms TTL -> expiry timer fires and automatically removes ArkWeb override
        await new Promise<void>((r) => setTimeout(r, 200));
        expect(policy.hasAnyProxyPreferredOnCurrentNetwork()).assertFalse();
        expect(expiredReason).assertEqual('preference_expired');
        expect(removeCalls >= 1).assertTrue();
        expect(mgr.getState()).assertEqual('disabled');
        logInfo('T35', `PASS expiredReason=${expiredReason} applyCalls=${applyCalls} removeCalls=${removeCalls} state=${mgr.getState()}`);
      } finally {
        policy.removeRoutingStateListener(routingListener);
        policy.configureForTest(null);
        mgr.configureForTest(null);
      }
    });

    // T36 (P0): Isolated real HostStore Preferences write during flush delay is invisible & rolls back on failure
    it('T36_uncommitted_preferences_flush_not_visible_and_rolls_back_on_failure', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const store = await HostStore.createIsolatedForTest(topAbility.context, 'horca_proxy_test_t36_prefs');
      const credStore = new ProxyCredentialStore('horca_test_t36_pwd_v');
      const policy = new ProxyRoutingPolicy();
      policy.configureForTest({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => store.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => credStore.savePassword(v, p),
        loadPassword: (v: number) => credStore.loadPassword(v),
        removePasswordVersion: (v: number) => credStore.removeVersion(v),
        clearPasswordCache: () => credStore.clearMemoryCache(),
        getPendingRemoveVersions: () => store.getPendingProxyRemoveVersions(),
        setPendingRemoveVersions: (vs: number[]) => store.setPendingProxyRemoveVersions(vs)
      });

      let releaseFlushFail: (() => void) | null = null;
      const dummyPng = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
      try {
        // 1. Commit an always-relay proxy config to isolated real HostStore Preferences
        const strictCfg: NetworkProxyConfig = {
          enabled: true, protocol: 'socks5', host: HOST_IP, port: 18206,
          username: AUTH_USER, hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        };
        await policy.saveConfig(strictCfg, AUTH_PASS);
        const epochBefore = policy.getConfigEpoch();

        // 2. Hook real HostStore flush to pause and then fail while user tries to disable proxy
        store.setProxyFlushHookForTest(() => new Promise<void>((_res, rej) => {
          releaseFlushFail = () => rej(new Error('simulated disk flush failure'));
        }));

        const disableDraft: NetworkProxyConfig = {
          enabled: false, protocol: 'socks5', host: HOST_IP, port: 18206,
          username: AUTH_USER, hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        let saveFailed = false;
        const pSave = policy.saveConfig(disableDraft, '').catch(() => { saveFailed = true; });
        await new Promise<void>((r) => setTimeout(r, 40));

        // 3. Mid-flush: BOTH HostStore and ProxyRoutingPolicy MUST still expose committed always-relay config!
        const callsMidFlush: boolean[] = [];
        const env: RemoteImageDownloadEnv = {
          getConfigEpoch: () => policy.getConfigEpoch(),
          resolveConfig: () => policy.resolveActiveConfig(),
          isProxyPreferred: () => false,
          executeFetch: async (_u: string, withProxy: boolean): Promise<Uint8Array> => {
            callsMidFlush.push(withProxy);
            return dummyPng;
          }
        };
        await ImagePreviewCache.downloadRemoteImageBytesWithEnv('https://cdn.example.com/t36.png', env);
        expect(callsMidFlush.length).assertEqual(1);
        expect(callsMidFlush[0]).assertTrue(); // Must NOT leak uncommitted disabled state!
        expect(store.getNetworkProxyConfig().enabled).assertTrue();
        expect(policy.getConfigEpoch()).assertEqual(epochBefore);

        // 4. Fail the flush and verify clean rollback on real HostStore
        if (releaseFlushFail !== null) {
          (releaseFlushFail as () => void)();
        }
        await pSave;
        expect(saveFailed).assertTrue();
        store.setProxyFlushHookForTest(null);
        const afterStore = store.getNetworkProxyConfig();
        const afterPolicy = await policy.resolveActiveConfig();
        expect(afterStore.enabled).assertTrue();
        expect(afterStore.routingMode).assertEqual('always-relay');
        expect(afterPolicy.password).assertEqual(AUTH_PASS);
        logInfo('T36', `PASS midFlushProxy=${callsMidFlush[0]} saveFailed=${saveFailed} rolledBackEnabled=${afterStore.enabled}`);
      } finally {
        store.setProxyFlushHookForTest(null);
        await policy.clearConfig().catch(() => {});
      }
    });

    // T37 (P0): Isolated real HostStore clearNetworkProxyConfig() rolls back cleanly when flush() fails
    it('T37_host_store_clear_flush_failure_restores_previous_config', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const store = await HostStore.createIsolatedForTest(topAbility.context, 'horca_proxy_test_t37_prefs');
      const credStore = new ProxyCredentialStore('horca_test_t37_pwd_v');
      const policy = new ProxyRoutingPolicy();
      policy.configureForTest({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => store.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => credStore.savePassword(v, p),
        loadPassword: (v: number) => credStore.loadPassword(v),
        removePasswordVersion: (v: number) => credStore.removeVersion(v),
        clearPasswordCache: () => credStore.clearMemoryCache(),
        getPendingRemoveVersions: () => store.getPendingProxyRemoveVersions(),
        setPendingRemoveVersions: (vs: number[]) => store.setPendingProxyRemoveVersions(vs)
      });

      try {
        const cfg: NetworkProxyConfig = {
          enabled: true, protocol: 'https', host: 'keep.example', port: 8443,
          username: 'u37', hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        };
        const saved = await policy.saveConfig(cfg, 'pass37');
        const epochBefore = policy.getConfigEpoch();

        store.setProxyFlushHookForTest(async () => {
          throw new Error('simulated clear flush failure');
        });
        let clearFailed = false;
        try {
          await policy.clearConfig();
        } catch {
          clearFailed = true;
        }
        expect(clearFailed).assertTrue();

        store.setProxyFlushHookForTest(null);
        const restoredStore = store.getNetworkProxyConfig();
        const restoredResolved = await policy.resolveActiveConfig();
        expect(restoredStore.enabled).assertTrue();
        expect(restoredStore.host).assertEqual('keep.example');
        expect(restoredStore.credentialVersion).assertEqual(saved.credentialVersion);
        expect(restoredResolved.password).assertEqual('pass37');
        expect(policy.getConfigEpoch()).assertEqual(epochBefore);
        logInfo('T37', `PASS clearFailed=${clearFailed} restoredHost=${restoredStore.host}`);
      } finally {
        store.setProxyFlushHookForTest(null);
        await policy.clearConfig().catch(() => {});
      }
    });

    // T38 (P0): AssetStore credential removal failure surfaces error, tracks pending version, and cleans up on retry
    it('T38_credential_remove_failure_tracks_pending_version_and_retries_cleanup', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      const creds: Map<number, string> = new Map();
      let failRemove = true;

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (cfg: NetworkProxyConfig) => { storedCfg = cfg; },
        clearConfig: async () => { storedCfg = defaultNetworkProxyConfig(); },
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          if (failRemove) {
            throw new Error('simulated AssetStore remove error');
          }
          creds.delete(v);
        },
        clearPasswordCache: () => {}
      };

      policy.configureForTest(driver);
      try {
        const draft: NetworkProxyConfig = {
          enabled: true, protocol: 'socks5', host: 'cred.example', port: 1080,
          username: 'u38', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        };
        const saved = await policy.saveConfig(draft, 'secret38');
        expect(creds.size).assertEqual(1);

        // 1. First clearConfig fails during AssetStore remove -> MUST throw and retain pending version
        let firstClearThrew = false;
        try {
          await policy.clearConfig();
        } catch {
          firstClearThrew = true;
        }
        expect(firstClearThrew).assertTrue();
        expect(creds.size).assertEqual(1);
        expect(policy.getPendingRemoveVersions().includes(saved.credentialVersion)).assertTrue();

        // 2. Retry clearConfig once AssetStore recovers -> deletes lingering credential & drains pending set
        failRemove = false;
        await policy.clearConfig();
        expect(creds.size).assertEqual(0);
        expect(policy.getPendingRemoveVersions().length).assertEqual(0);
        logInfo('T38', `PASS firstClearThrew=${firstClearThrew} remainingCreds=${creds.size} pending=0`);
      } finally {
        policy.configureForTest(null);
      }
    });

    // T39 (P1): Active query after TTL expiry (before timer callback) still notifies ArkWeb to remove override
    it('T39_expired_cache_queried_before_timer_still_notifies_arkweb_removal', 0, async () => {
      const policy = ProxyRoutingPolicy.getInstance();
      const mgr = ArkWebProxyManager.getInstance();
      const smartCfg: NetworkProxyConfig = {
        enabled: true, protocol: 'http', host: HOST_IP, port: 18201,
        username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const driver: ProxyPersistenceDriver = {
        getConfig: () => smartCfg,
        setConfig: async () => {},
        clearConfig: async () => {},
        savePassword: async () => {},
        loadPassword: async () => '',
        removePasswordVersion: async () => {},
        clearPasswordCache: () => {}
      };

      let removeCalls = 0;
      const listener: ProxyRoutingStateListener = () => {
        mgr.syncFromPolicy().catch(() => {});
      };

      // Use 60ms TTL; query right at ~62ms so isProxyPreferredForTarget sees expiry first
      policy.configureForTest(driver, 60);
      mgr.configureForTest({
        applyOverride: (_r: string, _b: string[], onDone: () => void) => onDone(),
        removeOverride: (onDone: () => void) => {
          removeCalls += 1;
          onDone();
        }
      }, 200);
      policy.addRoutingStateListener(listener);

      try {
        policy.recordTargetOutcome('relay:t39', true);
        await new Promise<void>((r) => setTimeout(r, 20));
        expect(mgr.getState()).assertEqual('ready');

        // Wait until just past TTL (before timer's +5ms buffer), then query directly
        await new Promise<void>((r) => setTimeout(r, 42));
        const pref = policy.isProxyPreferredForTarget('relay:t39');
        await new Promise<void>((r) => setTimeout(r, 30));
        expect(pref).assertFalse();
        expect(removeCalls >= 1).assertTrue();
        expect(mgr.getState()).assertEqual('disabled');
        logInfo('T39', `PASS pref=${pref} removeCalls=${removeCalls} state=${mgr.getState()}`);
      } finally {
        policy.removeRoutingStateListener(listener);
        policy.configureForTest(null);
        mgr.configureForTest(null);
      }
    });

    // T40 (P1): Strict IPv6 rejects zero-group '::' compression and malformed zone identifiers
    it('T40_ipv6_rejects_zero_group_compression_and_malformed_zone_id', 0, () => {
      expect(isValidProxyHost('2001:db8:1:2:3:4:5::6')).assertFalse();
      expect(isValidProxyHost('1:2:3:4:5:6:7:8::')).assertFalse();
      expect(isValidProxyHost('2001:db8::1%')).assertFalse();
      expect(isValidProxyHost('fe80::1%eth/0')).assertFalse();
      expect(validateProxyInput(true, '2001:db8:1:2:3:4:5::6', '80', '', '').length > 0).assertTrue();
      expect(validateProxyInput(true, '1:2:3:4:5:6:7:8::', '80', '', '').length > 0).assertTrue();
      expect(validateProxyInput(true, '2001:db8::1%', '80', '', '').length > 0).assertTrue();
      // Valid compressed IPv6 and valid link-local zone remain accepted
      expect(isValidProxyHost('2001:db8::1')).assertTrue();
      expect(classifyHostScope('fe80::1%eth0')).assertEqual('private');
      logInfo('T40', 'PASS');
    });

    // T41 (P0): Persisted pending credential removal survives simulated app restart and cleans up on retry
    it('T41_pending_credential_removal_persists_across_restart_and_cleans_on_retry', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const store = await HostStore.createIsolatedForTest(topAbility.context, 'horca_proxy_test_t41_prefs');
      const creds: Map<number, string> = new Map();
      let failRemove = true;

      const makeDriver = (): ProxyPersistenceDriver => ({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => store.commitNetworkProxyState(st),
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          if (failRemove) {
            throw new Error('simulated AssetStore failure');
          }
          creds.delete(v);
        },
        clearPasswordCache: () => {},
        getPendingRemoveVersions: () => store.getPendingProxyRemoveVersions(),
        setPendingRemoveVersions: (vs: number[]) => store.setPendingProxyRemoveVersions(vs)
      });

      try {
        // Process 1: save & clear (AssetStore remove fails)
        const policyBeforeRestart = new ProxyRoutingPolicy();
        policyBeforeRestart.configureForTest(makeDriver());
        const saved = await policyBeforeRestart.saveConfig({
          enabled: true, protocol: 'socks5', host: 'restart.example', port: 1080,
          username: 'u41', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, 'secret41');
        let clearThrew = false;
        try {
          await policyBeforeRestart.clearConfig();
        } catch {
          clearThrew = true;
        }
        expect(clearThrew).assertTrue();
        expect(creds.size).assertEqual(1);
        expect(store.getPendingProxyRemoveVersions().includes(saved.credentialVersion)).assertTrue();

        // Process 2 (simulated app restart): brand-new ProxyRoutingPolicy hydrates pending versions from Preferences
        const policyAfterRestart = new ProxyRoutingPolicy();
        policyAfterRestart.configureForTest(makeDriver());
        expect(policyAfterRestart.getPendingRemoveVersions().includes(saved.credentialVersion)).assertTrue();

        failRemove = false;
        await policyAfterRestart.retryPendingCredentialCleanups();
        expect(creds.size).assertEqual(0);
        expect(policyAfterRestart.getPendingRemoveVersions().length).assertEqual(0);
        expect(store.getPendingProxyRemoveVersions().length).assertEqual(0);
        logInfo('T41', `PASS ver=${saved.credentialVersion} restoredAndCleaned=true`);
      } finally {
        failRemove = false;
        await store.clearNetworkProxyConfig().catch(() => {});
        await store.setPendingProxyRemoveVersions([]).catch(() => {});
      }
    });

    // T42 (P0): Config write fails AND rollback credential remove also fails -> orphan version persisted & later cleaned
    it('T42_save_flush_failure_with_rollback_remove_failure_persists_orphan_version', 0, async () => {
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      let persistedPending: number[] = [];
      const creds: Map<number, string> = new Map();
      let failSet = false;
      let failRemove = false;

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (c: NetworkProxyConfig) => {
          if (failSet) {
            throw new Error('simulated disk flush error');
          }
          storedCfg = c;
        },
        clearConfig: async () => { storedCfg = defaultNetworkProxyConfig(); },
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          if (failRemove) {
            throw new Error('simulated rollback remove error');
          }
          creds.delete(v);
        },
        clearPasswordCache: () => {},
        getPendingRemoveVersions: () => persistedPending.slice(),
        setPendingRemoveVersions: async (vs: number[]) => { persistedPending = vs.slice(); }
      };

      const policy1 = new ProxyRoutingPolicy();
      policy1.configureForTest(driver);
      const savedOld = await policy1.saveConfig({
        enabled: true, protocol: 'https', host: 'old.example', port: 443,
        username: 'u1', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      }, 'oldSecret');

      // Double failure: setConfig throws AND rollback removePasswordVersion throws
      failSet = true;
      failRemove = true;
      let doubleFailed = false;
      try {
        await policy1.saveConfig({
          enabled: true, protocol: 'https', host: 'new.example', port: 8443,
          username: 'u2', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, 'newSecret');
      } catch {
        doubleFailed = true;
      }
      expect(doubleFailed).assertTrue();
      expect(creds.size).assertEqual(2);
      expect(persistedPending.length).assertEqual(1);
      expect(persistedPending[0] !== savedOld.credentialVersion).assertTrue();

      // After simulated restart & AssetStore recovery, retry cleans ONLY the orphan version, keeping oldSecret intact
      failSet = false;
      failRemove = false;
      const policy2 = new ProxyRoutingPolicy();
      policy2.configureForTest(driver);
      await policy2.retryPendingCredentialCleanups();
      const active = await policy2.resolveActiveConfig();
      expect(creds.size).assertEqual(1);
      expect(persistedPending.length).assertEqual(0);
      expect(active.host).assertEqual('old.example');
      expect(active.password).assertEqual('oldSecret');
      logInfo('T42', `PASS doubleFailed=${doubleFailed} orphanCleaned=true activeHost=${active.host}`);
    });

    // T43 (P0): Historical pending cleanup + clearConfig flush failure keeps active config enabled & intact
    it('T43_historical_pending_cleanup_plus_clear_flush_failure_preserves_active_state', 0, async () => {
      let storedCfg: NetworkProxyConfig = defaultNetworkProxyConfig();
      let persistedPending: number[] = [];
      const creds: Map<number, string> = new Map();
      let failRemove = true;
      let failClear = false;

      const driver: ProxyPersistenceDriver = {
        getConfig: () => storedCfg,
        setConfig: async (c: NetworkProxyConfig) => { storedCfg = c; },
        clearConfig: async () => {
          if (failClear) {
            throw new Error('simulated clear flush failure');
          }
          storedCfg = defaultNetworkProxyConfig();
        },
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          if (failRemove) {
            throw new Error('simulated old credential remove failure');
          }
          creds.delete(v);
        },
        clearPasswordCache: () => {},
        getPendingRemoveVersions: () => persistedPending.slice(),
        setPendingRemoveVersions: async (vs: number[]) => { persistedPending = vs.slice(); }
      };

      const policy = new ProxyRoutingPolicy();
      policy.configureForTest(driver);
      // 1. Save v1, then update to v2 while removing v1 fails -> leaves historical pending [v1]
      const v1 = await policy.saveConfig({
        enabled: true, protocol: 'https', host: 'first.example', port: 443,
        username: 'u1', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      }, 'pass1');
      await policy.saveConfig({
        enabled: true, protocol: 'https', host: 'active.example', port: 8443,
        username: 'u2', hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
      }, 'pass2');
      expect(policy.getPendingRemoveVersions().includes(v1.credentialVersion)).assertTrue();

      // 2. Now user clicks Clear, but Preferences flush fails -> config MUST remain active.example (enabled=true)
      failClear = true;
      let clearThrew = false;
      try {
        await policy.clearConfig();
      } catch {
        clearThrew = true;
      }
      expect(clearThrew).assertTrue();
      const committed = await policy.resolveActiveConfig();
      expect(committed.enabled).assertTrue();
      expect(committed.host).assertEqual('active.example');
      expect(committed.password).assertEqual('pass2');
      expect(policy.getPendingRemoveVersions().includes(v1.credentialVersion)).assertTrue();
      logInfo('T43', `PASS clearThrew=${clearThrew} committedEnabled=${committed.enabled} host=${committed.host}`);
    });

    // T44 (P1): Isolated test stores do not overwrite or delete pre-existing proxy config & credentials
    it('T44_isolated_tests_preserve_preexisting_hoststore_proxy_and_credentials', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const existingStore = await HostStore.createIsolatedForTest(topAbility.context, 'horca_proxy_existing_sim_prefs');
      const existingCred = new ProxyCredentialStore('horca_existing_sim_pwd_v');
      const existingPolicy = new ProxyRoutingPolicy();
      existingPolicy.configureForTest({
        getConfig: () => existingStore.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => existingStore.setNetworkProxyConfig(c),
        clearConfig: () => existingStore.clearNetworkProxyConfig(),
        getState: () => existingStore.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => existingStore.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => existingCred.savePassword(v, p),
        loadPassword: (v: number) => existingCred.loadPassword(v),
        removePasswordVersion: (v: number) => existingCred.removeVersion(v),
        clearPasswordCache: () => existingCred.clearMemoryCache(),
        getPendingRemoveVersions: () => existingStore.getPendingProxyRemoveVersions(),
        setPendingRemoveVersions: (vs: number[]) => existingStore.setPendingProxyRemoveVersions(vs)
      });

      const testStore = await HostStore.createIsolatedForTest(topAbility.context, 'horca_proxy_isolated_run_prefs');
      const testCred = new ProxyCredentialStore('horca_isolated_run_pwd_v');
      const testPolicy = new ProxyRoutingPolicy();
      testPolicy.configureForTest({
        getConfig: () => testStore.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => testStore.setNetworkProxyConfig(c),
        clearConfig: () => testStore.clearNetworkProxyConfig(),
        getState: () => testStore.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => testStore.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => testCred.savePassword(v, p),
        loadPassword: (v: number) => testCred.loadPassword(v),
        removePasswordVersion: (v: number) => testCred.removeVersion(v),
        clearPasswordCache: () => testCred.clearMemoryCache(),
        getPendingRemoveVersions: () => testStore.getPendingProxyRemoveVersions(),
        setPendingRemoveVersions: (vs: number[]) => testStore.setPendingProxyRemoveVersions(vs)
      });

      try {
        // 1. Pre-existing user proxy config & credential
        await existingPolicy.saveConfig({
          enabled: true, protocol: 'socks5', host: 'user.keep.example', port: 7890,
          username: 'realUser', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, 'realUserSecret');

        // 2. Run isolated test save + clear
        await testPolicy.saveConfig({
          enabled: true, protocol: 'http', host: 'temp.test.example', port: 8080,
          username: 'tmpUser', hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        }, 'tmpSecret');
        await testPolicy.clearConfig();

        // 3. Pre-existing user proxy config & password MUST remain completely untouched!
        const verifyExisting = await existingPolicy.resolveActiveConfig();
        expect(verifyExisting.enabled).assertTrue();
        expect(verifyExisting.host).assertEqual('user.keep.example');
        expect(verifyExisting.port).assertEqual(7890);
        expect(verifyExisting.password).assertEqual('realUserSecret');
        logInfo('T44', `PASS preservedHost=${verifyExisting.host} preservedPass=true`);
      } finally {
        await testPolicy.clearConfig().catch(() => {});
        await existingPolicy.clearConfig().catch(() => {});
      }
    });

    // T45 (P0): Zero-crash-window atomic commit across save-replace, clear, and mid-WAL crash
    it('T45_atomic_state_commit_eliminates_crash_window_orphans', 0, async () => {
      let diskState: PersistedProxyState = {
        config: defaultNetworkProxyConfig(),
        pendingRemoveVersions: []
      };
      const creds: Map<number, string> = new Map();
      let simulateCrashAfterCommit = false;
      let simulateCrashAfterSavePass = false;

      const makeDriver = (): ProxyPersistenceDriver => ({
        getConfig: () => diskState.config,
        setConfig: async (c: NetworkProxyConfig) => {
          diskState = { config: c, pendingRemoveVersions: diskState.pendingRemoveVersions.slice() };
        },
        clearConfig: async () => {
          diskState = { config: defaultNetworkProxyConfig(), pendingRemoveVersions: diskState.pendingRemoveVersions.slice() };
        },
        getState: () => ({
          config: diskState.config,
          pendingRemoveVersions: diskState.pendingRemoveVersions.slice()
        }),
        commitState: async (st: PersistedProxyState) => {
          diskState = {
            config: st.config,
            pendingRemoveVersions: st.pendingRemoveVersions.slice()
          };
          if (simulateCrashAfterCommit) {
            // Simulate abrupt process kill immediately after the single atomic Preferences commit
            // (so AssetStore removePasswordVersion never executes in this process)
            throw new Error('SIMULATED_PROCESS_EXIT_AFTER_COMMIT');
          }
        },
        savePassword: async (v: number, p: string) => {
          creds.set(v, p);
          if (simulateCrashAfterSavePass) {
            throw new Error('SIMULATED_PROCESS_EXIT_AFTER_WAL_SAVE_PASS');
          }
        },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async (v: number) => {
          creds.delete(v);
        },
        clearPasswordCache: () => {}
      });

      // 1. Normal initial save (v1)
      const p1 = new ProxyRoutingPolicy();
      p1.configureForTest(makeDriver());
      const v1 = await p1.saveConfig({
        enabled: true, protocol: 'https', host: 'a.example', port: 443,
        username: 'ua', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      }, 'passA');
      expect(creds.size).assertEqual(1);

      // 2. Case A: Replace A -> B, process crashes immediately AFTER atomic commit (before old v1 deleted)
      //    Verify v1 is ALREADY in diskState.pendingRemoveVersions!
      //    Note: commitState threw AFTER writing diskState to simulate sudden process death.
      let crashReplace = false;
      const pReplace = new ProxyRoutingPolicy();
      pReplace.configureForTest({
        getConfig: () => diskState.config,
        setConfig: async () => {},
        clearConfig: async () => {},
        getState: () => ({ config: diskState.config, pendingRemoveVersions: diskState.pendingRemoveVersions.slice() }),
        commitState: async (st: PersistedProxyState) => {
          diskState = { config: st.config, pendingRemoveVersions: st.pendingRemoveVersions.slice() };
          if (st.config.host === 'b.example') {
            simulateCrashAfterCommit = true;
          }
        },
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async () => {
          if (simulateCrashAfterCommit) {
            crashReplace = true;
            throw new Error('process killed before remove');
          }
        },
        clearPasswordCache: () => {}
      });
      await pReplace.saveConfig({
        enabled: true, protocol: 'https', host: 'b.example', port: 8443,
        username: 'ub', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      }, 'passB');
      expect(crashReplace).assertTrue();
      // Disk atomically recorded B as active AND v1 in pendingRemoveVersions!
      expect(diskState.config.host).assertEqual('b.example');
      expect(diskState.pendingRemoveVersions.includes(v1.credentialVersion)).assertTrue();
      expect(creds.size).assertEqual(2);

      // Restart process -> retry cleans v1, leaving ONLY B
      simulateCrashAfterCommit = false;
      const pRestart1 = new ProxyRoutingPolicy();
      pRestart1.configureForTest(makeDriver());
      await pRestart1.retryPendingCredentialCleanups();
      expect(creds.size).assertEqual(1);
      expect(diskState.pendingRemoveVersions.length).assertEqual(0);
      expect((await pRestart1.resolveActiveConfig()).password).assertEqual('passB');

      // 3. Case B: WAL crash between savePassword(vC) and commit -> restart cleans orphan vC, keeps B intact
      const vB = diskState.config.credentialVersion;
      const pWalCrash = new ProxyRoutingPolicy();
      pWalCrash.configureForTest({
        getConfig: () => diskState.config,
        setConfig: async () => {},
        clearConfig: async () => {},
        getState: () => ({ config: diskState.config, pendingRemoveVersions: diskState.pendingRemoveVersions.slice() }),
        commitState: async (st: PersistedProxyState) => {
          if (st.config.host === 'c.example') {
            throw new Error('process killed before commit');
          }
          diskState = { config: st.config, pendingRemoveVersions: st.pendingRemoveVersions.slice() };
        },
        savePassword: async (v: number, p: string) => { creds.set(v, p); },
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async () => { throw new Error('process dead'); },
        clearPasswordCache: () => {}
      });
      let walThrew = false;
      try {
        await pWalCrash.saveConfig({
          enabled: true, protocol: 'https', host: 'c.example', port: 443,
          username: 'uc', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, 'passC');
      } catch {
        walThrew = true;
      }
      expect(walThrew).assertTrue();
      expect(diskState.config.host).assertEqual('b.example');
      expect(diskState.pendingRemoveVersions.length).assertEqual(1);
      expect(creds.size).assertEqual(2);

      // Restart process -> cleans orphan vC, preserves B + passB
      const pRestart2 = new ProxyRoutingPolicy();
      pRestart2.configureForTest(makeDriver());
      await pRestart2.retryPendingCredentialCleanups();
      expect(creds.size).assertEqual(1);
      expect(diskState.config.credentialVersion).assertEqual(vB);
      expect((await pRestart2.resolveActiveConfig()).password).assertEqual('passB');

      // 4. Case C: Clear config, process crashes immediately AFTER atomic commit (before vB deleted)
      const pClearCrash = new ProxyRoutingPolicy();
      pClearCrash.configureForTest({
        getConfig: () => diskState.config,
        setConfig: async () => {},
        clearConfig: async () => {},
        getState: () => ({ config: diskState.config, pendingRemoveVersions: diskState.pendingRemoveVersions.slice() }),
        commitState: async (st: PersistedProxyState) => {
          diskState = { config: st.config, pendingRemoveVersions: st.pendingRemoveVersions.slice() };
        },
        savePassword: async () => {},
        loadPassword: async (v: number) => creds.get(v) ?? '',
        removePasswordVersion: async () => { throw new Error('process killed before clear remove'); },
        clearPasswordCache: () => {}
      });
      let clearCrashThrew = false;
      try {
        await pClearCrash.clearConfig();
      } catch {
        clearCrashThrew = true;
      }
      expect(clearCrashThrew).assertTrue();
      expect(diskState.config.enabled).assertFalse();
      expect(diskState.pendingRemoveVersions.includes(vB)).assertTrue();

      // Restart process -> cleans vB completely, 0 orphans!
      const pRestart3 = new ProxyRoutingPolicy();
      pRestart3.configureForTest(makeDriver());
      await pRestart3.retryPendingCredentialCleanups();
      expect(creds.size).assertEqual(0);
      expect(diskState.pendingRemoveVersions.length).assertEqual(0);
      logInfo('T45', 'PASS replaceCrash=cleaned walCrash=cleaned clearCrash=cleaned orphans=0');
    });

    // T46 (P0): Dedicated proxy Preferences file is isolated from concurrent hostPrefs flushes (upsertHost/setColorScheme)
    it('T46_dedicated_proxy_prefs_isolated_from_concurrent_host_prefs_flushes', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const proxyPrefsName = 'horca_proxy_test_t46_proxy_prefs';
      const hostPrefsName = 'horca_proxy_test_t46_host_prefs';
      const store = await HostStore.createIsolatedForTest(topAbility.context, proxyPrefsName, hostPrefsName);
      const credStore = new ProxyCredentialStore('horca_test_t46_pwd_v');
      const policy = new ProxyRoutingPolicy();
      policy.configureForTest({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => store.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => credStore.savePassword(v, p),
        loadPassword: (v: number) => credStore.loadPassword(v),
        removePasswordVersion: (v: number) => credStore.removeVersion(v),
        clearPasswordCache: () => credStore.clearMemoryCache()
      });

      let releaseCommitFail: (() => void) | null = null;
      try {
        // 1. Save Proxy A cleanly
        await policy.saveConfig({
          enabled: true, protocol: 'socks5', host: 'proxy-a.example', port: 1080,
          username: 'ua', hasPassword: true, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, 'passA46');

        // 2. Start saving Proxy B, pausing on the 2nd proxyPrefs flush (the actual commit flush after WAL)
        let flushCount = 0;
        store.setProxyFlushHookForTest(() => {
          flushCount += 1;
          if (flushCount === 2) {
            return new Promise<void>((_res, rej) => {
              releaseCommitFail = () => rej(new Error('simulated proxyPrefs commit flush failure'));
            });
          }
          return Promise.resolve();
        });

        let saveBFailed = false;
        const pSaveB = policy.saveConfig({
          enabled: true, protocol: 'https', host: 'proxy-b.example', port: 8443,
          username: 'ub', hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        }, 'passB46').catch(() => { saveBFailed = true; });
        await new Promise<void>((r) => setTimeout(r, 50));

        // 3. While Proxy B's commit flush is paused, execute concurrent hostPrefs flushes!
        await store.setColorScheme('light');
        await store.setNotificationsEnabled(false);

        // 4. Fail Proxy B's flush
        if (releaseCommitFail !== null) {
          (releaseCommitFail as () => void)();
        }
        await pSaveB;
        expect(saveBFailed).assertTrue();
        store.setProxyFlushHookForTest(null);

        // 5. Simulate restart by opening a fresh HostStore on the exact same prefs files
        const restartedStore = await HostStore.createIsolatedForTest(topAbility.context, proxyPrefsName, hostPrefsName);
        const restartedState = restartedStore.getNetworkProxyState();
        expect(restartedState.config.host).assertEqual('proxy-a.example');
        expect(restartedState.config.enabled).assertTrue();
        expect(restartedStore.getColorScheme()).assertEqual('light');
        const loadedPass = await credStore.loadPassword(restartedState.config.credentialVersion);
        expect(loadedPass).assertEqual('passA46');
        logInfo('T46', `PASS saveBFailed=${saveBFailed} restartedHost=${restartedState.config.host} passIntact=true`);
      } finally {
        store.setProxyFlushHookForTest(null);
        await policy.clearConfig().catch(() => {});
      }
    });

    // T47 (P0): Shared SOCKS5 connect reply parser rejects truncated 4-byte replies & validates full frames
    it('T47_socks5_reply_parser_rejects_truncated_and_validates_complete_frames', 0, () => {
      // Truncated 4-byte IPv4 reply must be 'incomplete' (must NOT report success)
      const truncV4 = new Uint8Array([0x05, 0x00, 0x00, 0x01]);
      expect(parseSocks5ConnectReply(truncV4).status).assertEqual('incomplete');

      // Complete 10-byte IPv4 reply -> ok
      const fullV4 = new Uint8Array([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0x04, 0x38]);
      const rV4 = parseSocks5ConnectReply(fullV4);
      expect(rV4.status).assertEqual('ok');
      expect(rV4.replyLen).assertEqual(10);

      // Truncated IPv6 (10 bytes instead of 22) -> incomplete; full 22 bytes -> ok
      const truncV6 = new Uint8Array([0x05, 0x00, 0x00, 0x04, 0, 0, 0, 0, 0, 0]);
      expect(parseSocks5ConnectReply(truncV6).status).assertEqual('incomplete');
      const fullV6 = new Uint8Array(22);
      fullV6[0] = 0x05;
      fullV6[1] = 0x00;
      fullV6[3] = 0x04;
      expect(parseSocks5ConnectReply(fullV6).status).assertEqual('ok');

      // Truncated DOMAIN reply -> incomplete; full DOMAIN reply -> ok
      const truncDom = new Uint8Array([0x05, 0x00, 0x00, 0x03, 4, 0x61, 0x62]);
      expect(parseSocks5ConnectReply(truncDom).status).assertEqual('incomplete');
      const fullDom = new Uint8Array([0x05, 0x00, 0x00, 0x03, 4, 0x74, 0x65, 0x73, 0x74, 0x01, 0xbb]);
      const rDom = parseSocks5ConnectReply(fullDom);
      expect(rDom.status).assertEqual('ok');
      expect(rDom.replyLen).assertEqual(11);

      // Non-zero REP -> rep_error; invalid VER / non-zero RSV / unknown ATYP -> protocol_error
      expect(parseSocks5ConnectReply(new Uint8Array([0x05, 0x05, 0x00, 0x01])).status).assertEqual('rep_error');
      expect(parseSocks5ConnectReply(new Uint8Array([0x04, 0x00, 0x00, 0x01])).status).assertEqual('protocol_error');
      expect(parseSocks5ConnectReply(new Uint8Array([0x05, 0x00, 0x01, 0x01, 127, 0, 0, 1, 0, 80])).status).assertEqual('protocol_error');
      expect(parseSocks5ConnectReply(new Uint8Array([0x05, 0x00, 0x00, 0x09])).status).assertEqual('protocol_error');

      // RFC 1929 SOCKS5 auth UTF-8 byte length <= 255 guard (both packet builder & form validation)
      const overPass = 'p'.repeat(256);
      const maxUser = 'u'.repeat(255);
      const maxPass = 'p'.repeat(255);
      const multiByteOver = '密'.repeat(86); // 86 * 3 = 258 UTF-8 bytes
      expect(buildSocks5AuthPacket('user', overPass) === null).assertTrue();
      expect(buildSocks5AuthPacket('user', multiByteOver) === null).assertTrue();
      const okAuth = buildSocks5AuthPacket(maxUser, maxPass);
      expect(okAuth !== null).assertTrue();
      expect(okAuth?.byteLength).assertEqual(3 + 255 + 255);
      expect(validateProxyInput(true, 'proxy.example', '1080', 'user', overPass, 'socks5').length > 0).assertTrue();
      expect(validateProxyInput(true, 'proxy.example', '1080', 'user', multiByteOver, 'socks5').length > 0).assertTrue();
      expect(validateProxyInput(true, 'proxy.example', '1080', maxUser, maxPass, 'socks5')).assertEqual('');
      logInfo('T47', 'PASS');
    });

    // T48 (P1): Legacy hostPrefs proxy keys migrate cleanly, survive corrupted new proxyPrefs, and never resurrect after valid migration
    it('T48_legacy_proxy_keys_migrated_and_deleted_from_host_prefs', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const suffix = `${Date.now()}`;
      const legacyHostPrefsName = `horca_proxy_test_t48_host_${suffix}`;
      const dedicatedProxyPrefsName = `horca_proxy_test_t48_proxy_${suffix}`;

      const legacyPrefs = await preferences.getPreferences(topAbility.context, legacyHostPrefsName);
      legacyPrefs.putSync('network_proxy_v1', JSON.stringify({
        enabled: true, protocol: 'socks5', host: 'legacy.example', port: 1080,
        username: 'olduser', hasPassword: false, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
      }));
      legacyPrefs.putSync('network_proxy_pending_remove_v1', JSON.stringify([42]));
      await legacyPrefs.flush();

      // 0. Corrupt new proxyPrefs (broken JSON & empty string) must NOT delete valid legacy keys; must repair from legacy!
      const corruptProxyPrefs = await preferences.getPreferences(topAbility.context, dedicatedProxyPrefsName);
      corruptProxyPrefs.putSync('network_proxy_state_v1', '{broken-json');
      await corruptProxyPrefs.flush();

      const storeCorrupt = await HostStore.createIsolatedForTest(topAbility.context, dedicatedProxyPrefsName, legacyHostPrefsName);
      const recovered = storeCorrupt.getNetworkProxyState();
      expect(recovered.config.host).assertEqual('legacy.example');
      expect(recovered.config.routingMode).assertEqual('always-relay');
      expect(recovered.pendingRemoveVersions.includes(42)).assertTrue();

      // Empty string in proxyPrefs also repairs from legacy instead of wiping legacy keys
      corruptProxyPrefs.putSync('network_proxy_state_v1', '');
      await corruptProxyPrefs.flush();
      const storeEmpty = await HostStore.createIsolatedForTest(topAbility.context, dedicatedProxyPrefsName, legacyHostPrefsName);
      await storeEmpty.migrateLegacyProxyKeysIfNeeded();
      // After successful repair commit, new proxyPrefs holds the valid migrated config and legacy keys are removed
      expect(storeEmpty.getNetworkProxyState().config.host).assertEqual('legacy.example');
      expect(legacyPrefs.hasSync('network_proxy_v1')).assertFalse();
      expect(legacyPrefs.hasSync('network_proxy_pending_remove_v1')).assertFalse();

      await storeEmpty.clearNetworkProxyConfig();
      // Even if dedicated proxyPrefs were reset/missing later, legacy config must NOT resurrect!
      const freshProxyPrefsName = `horca_proxy_test_t48_proxy_empty_${suffix}`;
      const freshStore = await HostStore.createIsolatedForTest(topAbility.context, freshProxyPrefsName, legacyHostPrefsName);
      const afterReset = freshStore.getNetworkProxyState();
      expect(afterReset.config.enabled).assertFalse();
      expect(afterReset.config.host).assertEqual('');
      expect(afterReset.pendingRemoveVersions.length).assertEqual(0);
      logInfo('T48', 'PASS corruptRepaired=true legacyMigratedAndDeleted=true noResurrection=true');
    });

    // T49 (P0): Valid JSON with incomplete/invalid proxy schema in proxyPrefs must NOT delete valid legacy keys
    it('T49_valid_json_with_corrupt_schema_preserves_legacy_proxy_and_keeps_explicit_disabled', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const suffix = `${Date.now()}`;
      const malformedPayloads: string[] = [
        '{"config":{}}',
        '{"config":[]}',
        '{"config":{"enabled":true}}',
        '{"config":{"enabled":true,"protocol":"socks5","host":"","port":0,"username":"","hasPassword":false,"credentialVersion":0,"routingMode":"smart","bypassHosts":[]},"pendingRemoveVersions":[]}',
        '{"config":{"enabled":true,"protocol":"socks5","host":"a.example","port":1080,"username":"u","hasPassword":true,"credentialVersion":0,"routingMode":"smart","bypassHosts":[]},"pendingRemoveVersions":[]}',
        '{"config":{"enabled":false,"protocol":"socks5","host":"","port":0,"username":"","hasPassword":false,"credentialVersion":99,"routingMode":"smart","bypassHosts":[]},"pendingRemoveVersions":[]}'
      ];

      for (let i = 0; i < malformedPayloads.length; i++) {
        const hostName = `horca_proxy_t49_host_${suffix}_${i}`;
        const proxyName = `horca_proxy_t49_proxy_${suffix}_${i}`;
        const hPrefs = await preferences.getPreferences(topAbility.context, hostName);
        hPrefs.putSync('network_proxy_v1', JSON.stringify({
          enabled: true, protocol: 'socks5', host: 'strict-legacy.example', port: 1080,
          username: 'u49', hasPassword: false, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        }));
        await hPrefs.flush();

        const pPrefs = await preferences.getPreferences(topAbility.context, proxyName);
        pPrefs.putSync('network_proxy_state_v1', malformedPayloads[i]);
        await pPrefs.flush();

        const store = await HostStore.createIsolatedForTest(topAbility.context, proxyName, hostName);
        // Must fall back to valid legacy strict proxy, NOT silently disable!
        const read = store.getNetworkProxyState();
        expect(read.config.enabled).assertTrue();
        expect(read.config.host).assertEqual('strict-legacy.example');
        expect(read.config.routingMode).assertEqual('always-relay');

        // Migration repairs proxyPrefs with legacy data and only then deletes legacy key
        await store.migrateLegacyProxyKeysIfNeeded();
        expect(store.getNetworkProxyState().config.host).assertEqual('strict-legacy.example');
        expect(hPrefs.hasSync('network_proxy_v1')).assertFalse();
      }

      // Explicitly saved disabled/cleared state MUST remain disabled and cleanly delete legacy key
      const hExplicit = await preferences.getPreferences(topAbility.context, `horca_proxy_t49_host_exp_${suffix}`);
      hExplicit.putSync('network_proxy_v1', JSON.stringify({
        enabled: true, protocol: 'http', host: 'old.example', port: 8080,
        username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      }));
      await hExplicit.flush();
      const pExplicit = await preferences.getPreferences(topAbility.context, `horca_proxy_t49_proxy_exp_${suffix}`);
      pExplicit.putSync('network_proxy_state_v1', JSON.stringify({
        config: defaultNetworkProxyConfig(),
        pendingRemoveVersions: []
      }));
      await pExplicit.flush();
      const storeExplicit = await HostStore.createIsolatedForTest(
        topAbility.context,
        `horca_proxy_t49_proxy_exp_${suffix}`,
        `horca_proxy_t49_host_exp_${suffix}`
      );
      await storeExplicit.migrateLegacyProxyKeysIfNeeded();
      expect(storeExplicit.getNetworkProxyState().config.enabled).assertFalse();
      expect(hExplicit.hasSync('network_proxy_v1')).assertFalse();
      logInfo('T49', `PASS malformedCases=${malformedPayloads.length} explicitDisabledPreserved=true`);
    });

    // T50 (P0): Clipboard plain-host/invalid-URI paste and clear-failure rollback/partial recovery all invalidate stale test results
    it('T50_clipboard_paste_and_clear_failure_recovery_invalidate_test_result', 0, () => {
      const base: ProxySettingsFormDraft = {
        enabledProxy: true,
        protocol: 'socks5',
        hostInput: 'sg-edge.myproxy.example',
        portInput: '1080',
        usernameInput: 'koradeck',
        passwordInput: 'secret',
        routingMode: 'smart',
        savedBypassHosts: [],
        hasSavedConfig: true,
        savedHostKey: 'socks5|sg-edge.myproxy.example|1080',
        passwordBoundHostKey: 'socks5|sg-edge.myproxy.example|1080',
        passwordClearedByHostChange: false,
        validationError: ''
      };

      // 1. Clipboard paste plain hostname -> must invalidate testResult AND clear old password bound to previous host
      const plainPaste = applyClipboardProxyText(base, 'new-host.example');
      expect(plainPaste.outcome).assertEqual('not-uri');
      expect(plainPaste.invalidateTestResult).assertTrue();
      expect(plainPaste.next.hostInput).assertEqual('new-host.example');
      expect(plainPaste.next.passwordInput).assertEqual('');
      expect(plainPaste.next.passwordClearedByHostChange).assertTrue();

      // 2. Clipboard paste invalid URI -> must invalidate testResult & surface error
      const invalidPaste = applyClipboardProxyText(base, 'socks5://bad.example:99999');
      expect(invalidPaste.outcome).assertEqual('invalid');
      expect(invalidPaste.invalidateTestResult).assertTrue();
      expect(invalidPaste.next.validationError.length > 0).assertTrue();

      // 3. Clear rollback failure -> restores committed config AND invalidates stale testResult
      const committedActive: ResolvedProxyConfig = {
        enabled: true, protocol: 'socks5', host: 'sg-edge.myproxy.example', port: 1080,
        username: 'koradeck', password: 'secret', credentialVersion: 123, routingMode: 'smart', bypassHosts: []
      };
      const rollbackRec = buildRecoveredProxyFormAfterClearFailure(committedActive, true, 'disk flush failed');
      expect(rollbackRec.invalidateTestResult).assertTrue();
      expect(rollbackRec.next.enabledProxy).assertTrue();
      expect(rollbackRec.next.hostInput).assertEqual('sg-edge.myproxy.example');
      expect(rollbackRec.next.validationError).assertEqual('清除代理配置失败，当前代理配置未变更，请重试。');

      // 4. Clear partial failure (config disabled, AssetStore remove pending) -> clears form, retains retry button, invalidates testResult
      const committedCleared: ResolvedProxyConfig = {
        enabled: false, protocol: 'socks5', host: '', port: 0,
        username: '', password: '', credentialVersion: 0, routingMode: 'smart', bypassHosts: []
      };
      const partialRec = buildRecoveredProxyFormAfterClearFailure(committedCleared, true, '已关闭代理配置，但安全凭据删除未完成，请重试清除。');
      expect(partialRec.invalidateTestResult).assertTrue();
      expect(partialRec.next.enabledProxy).assertFalse();
      expect(partialRec.next.hostInput).assertEqual('');
      expect(partialRec.next.hasSavedConfig).assertTrue();
      logInfo('T50', 'PASS plainPaste=invalidated invalidPaste=invalidated rollback=invalidated partial=invalidated');
    });

    // T51 (P1): RFC 1929 SOCKS5 auth subnegotiation reply enforces VER=0x01
    it('T51_socks5_auth_reply_parser_enforces_rfc1929_version_0x01', 0, () => {
      expect(parseSocks5AuthReply(new Uint8Array([0x01])).status).assertEqual('incomplete');
      expect(parseSocks5AuthReply(new Uint8Array([0x01, 0x00])).status).assertEqual('ok');
      expect(parseSocks5AuthReply(new Uint8Array([0x01, 0x01])).status).assertEqual('auth_failed');
      expect(parseSocks5AuthReply(new Uint8Array([0x05, 0x00])).status).assertEqual('protocol_error');
      expect(parseSocks5AuthReply(new Uint8Array([0x00, 0x00])).status).assertEqual('protocol_error');
      logInfo('T51', 'PASS');
    });

    // T52 (Release Gate): Disabling proxy preserves last committed config & credential with 0 credential writes/deletes
    it('T52_disable_preserves_last_committed_config_and_credential_across_restart', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const suffix = `${Date.now()}`;
      const proxyPrefsName = `horca_proxy_t52_proxy_${suffix}`;
      const credPrefix = `horca_test_t52_pwd_${suffix}_v`;
      const store1 = await HostStore.createIsolatedForTest(topAbility.context, proxyPrefsName);
      const credStore1 = new ProxyCredentialStore(credPrefix);
      let savePassCalls = 0;
      let removePassCalls = 0;
      let commitCalls = 0;

      const makeDriver = (s: HostStore, cs: ProxyCredentialStore): ProxyPersistenceDriver => ({
        getConfig: () => s.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => s.setNetworkProxyConfig(c),
        clearConfig: () => s.clearNetworkProxyConfig(),
        getState: () => s.getNetworkProxyState(),
        commitState: async (st: PersistedProxyState) => {
          commitCalls += 1;
          await s.commitNetworkProxyState(st);
        },
        savePassword: async (v: number, p: string) => {
          savePassCalls += 1;
          await cs.savePassword(v, p);
        },
        loadPassword: (v: number) => cs.loadPassword(v),
        removePasswordVersion: async (v: number) => {
          removePassCalls += 1;
          await cs.removeVersion(v);
        },
        clearPasswordCache: () => cs.clearMemoryCache()
      });

      const policy1 = new ProxyRoutingPolicy();
      policy1.configureForTest(makeDriver(store1, credStore1));
      let notifyCount = 0;
      const listener = (): void => { notifyCount += 1; };
      policy1.addConfigListener(listener);

      try {
        // 1. Save Proxy A with password & custom bypassHosts
        const savedA = await policy1.saveConfig({
          enabled: true, protocol: 'https', host: 'proxy-a.example', port: 8443,
          username: 'alice', hasPassword: true, credentialVersion: 0,
          routingMode: 'always-relay', bypassHosts: ['corp.internal']
        }, 'secretA52');
        const epochAfterA = policy1.getConfigEpoch();
        savePassCalls = 0;
        removePassCalls = 0;
        commitCalls = 0;
        notifyCount = 0;

        // 2. Disable with mutated invalid draft (host changed to invalid URI, username cleared, password empty)
        const disabled = await policy1.saveConfig({
          enabled: false, protocol: 'http', host: 'https://bad:pass@', port: 0,
          username: '', hasPassword: false, credentialVersion: 0,
          routingMode: 'smart', bypassHosts: []
        }, '');

        // Must commit ONCE, touch 0 credentials, notify ONCE, increment epoch ONCE, preserve ALL A fields except enabled
        expect(commitCalls).assertEqual(1);
        expect(savePassCalls).assertEqual(0);
        expect(removePassCalls).assertEqual(0);
        expect(notifyCount).assertEqual(1);
        expect(policy1.getConfigEpoch()).assertEqual(epochAfterA + 1);
        expect(disabled.enabled).assertFalse();
        expect(disabled.protocol).assertEqual('https');
        expect(disabled.host).assertEqual('proxy-a.example');
        expect(disabled.port).assertEqual(8443);
        expect(disabled.username).assertEqual('alice');
        expect(disabled.hasPassword).assertTrue();
        expect(disabled.credentialVersion).assertEqual(savedA.credentialVersion);
        expect(disabled.routingMode).assertEqual('always-relay');
        expect(disabled.bypassHosts.length).assertEqual(1);
        expect(disabled.bypassHosts[0]).assertEqual('corp.internal');

        // 3. Fresh store & policy instance (simulated restart) re-reads identical disabled A + intact password
        const store2 = await HostStore.createIsolatedForTest(topAbility.context, proxyPrefsName);
        const credStore2 = new ProxyCredentialStore(credPrefix);
        const policy2 = new ProxyRoutingPolicy();
        policy2.configureForTest(makeDriver(store2, credStore2));
        const reloaded = await policy2.resolveActiveConfig();
        expect(reloaded.enabled).assertFalse();
        expect(reloaded.host).assertEqual('proxy-a.example');
        expect(reloaded.port).assertEqual(8443);
        expect(reloaded.username).assertEqual('alice');
        expect(reloaded.credentialVersion).assertEqual(savedA.credentialVersion);
        expect(reloaded.password).assertEqual('secretA52');

        // 4. Re-enabling works, and explicit clearConfig deletes the credential cleanly
        const reEnabled = await policy2.saveConfig({
          enabled: true, protocol: reloaded.protocol, host: reloaded.host, port: reloaded.port,
          username: reloaded.username, hasPassword: true, credentialVersion: 0,
          routingMode: reloaded.routingMode, bypassHosts: reloaded.bypassHosts
        }, reloaded.password);
        expect(reEnabled.enabled).assertTrue();
        expect((await policy2.resolveActiveConfig()).password).assertEqual('secretA52');

        await policy2.clearConfig();
        expect(policy2.getConfig().enabled).assertFalse();
        expect(policy2.getConfig().host).assertEqual('');
        expect(await credStore2.loadPassword(reEnabled.credentialVersion)).assertEqual('');
        logInfo('T52', 'PASS disableCredOps=0 restartedIntact=true reEnableAndClear=ok');
      } finally {
        policy1.removeConfigListener(listener);
        await policy1.clearConfig().catch(() => {});
      }
    });

    // T53 (Release Gate): Disabling when already disabled or never configured is a pure no-op
    it('T53_repeated_disable_when_unconfigured_or_disabled_is_noop', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const suffix = `${Date.now()}`;
      const store = await HostStore.createIsolatedForTest(topAbility.context, `horca_proxy_t53_proxy_${suffix}`);
      const credStore = new ProxyCredentialStore(`horca_test_t53_pwd_${suffix}_v`);
      let commitCalls = 0;
      let notifyCount = 0;

      const policy = new ProxyRoutingPolicy();
      policy.configureForTest({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: async (st: PersistedProxyState) => {
          commitCalls += 1;
          await store.commitNetworkProxyState(st);
        },
        savePassword: (v: number, p: string) => credStore.savePassword(v, p),
        loadPassword: (v: number) => credStore.loadPassword(v),
        removePasswordVersion: (v: number) => credStore.removeVersion(v),
        clearPasswordCache: () => credStore.clearMemoryCache()
      });
      const listener = (): void => { notifyCount += 1; };
      policy.addConfigListener(listener);

      try {
        // 1. Never configured -> saveConfig(enabled=false) must be pure no-op
        const epoch0 = policy.getConfigEpoch();
        const r0 = await policy.saveConfig({
          enabled: false, protocol: 'http', host: 'draft.example', port: 8080,
          username: 'u', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, '');
        expect(commitCalls).assertEqual(0);
        expect(notifyCount).assertEqual(0);
        expect(policy.getConfigEpoch()).assertEqual(epoch0);
        expect(r0.host).assertEqual('');

        // 2. Save no-auth proxy -> disable once -> disable AGAIN (must be no-op on 2nd disable!)
        await policy.saveConfig({
          enabled: true, protocol: 'http', host: 'noauth.example', port: 8080,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, '');
        commitCalls = 0;
        notifyCount = 0;
        const epochBeforeFirstDisable = policy.getConfigEpoch();
        await policy.saveConfig({
          enabled: false, protocol: 'socks5', host: 'ignored.example', port: 1080,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        }, '');
        expect(commitCalls).assertEqual(1);
        expect(notifyCount).assertEqual(1);
        expect(policy.getConfigEpoch()).assertEqual(epochBeforeFirstDisable + 1);

        // Repeat disable -> 0 writes, 0 epoch bump, 0 listener calls, host remains noauth.example
        commitCalls = 0;
        notifyCount = 0;
        const epochAfterFirstDisable = policy.getConfigEpoch();
        const r2 = await policy.saveConfig({
          enabled: false, protocol: 'https', host: 'ignored2.example', port: 443,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, '');
        expect(commitCalls).assertEqual(0);
        expect(notifyCount).assertEqual(0);
        expect(policy.getConfigEpoch()).assertEqual(epochAfterFirstDisable);
        expect(r2.host).assertEqual('noauth.example');
        expect(r2.enabled).assertFalse();
        logInfo('T53', 'PASS unconfiguredNoop=true repeatDisableNoop=true');
      } finally {
        policy.removeConfigListener(listener);
        await policy.clearConfig().catch(() => {});
      }
    });

    // T54 (Release Gate): Page load-phase & credential-read-failure guards prevent overwriting credentials while allowing safe disable/clear and recovery
    it('T54_page_load_and_credential_failure_guards_protect_credentials_and_allow_safe_disable', 0, async () => {
      const topAbility = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
      const suffix = `${Date.now()}`;
      const store = await HostStore.createIsolatedForTest(topAbility.context, `horca_proxy_t54_proxy_${suffix}`);
      const credStore = new ProxyCredentialStore(`horca_test_t54_pwd_${suffix}_v`);
      let failMode: 'none' | 'throw' | 'empty' = 'none';

      const policy = new ProxyRoutingPolicy();
      policy.configureForTest({
        getConfig: () => store.getNetworkProxyConfig(),
        setConfig: (c: NetworkProxyConfig) => store.setNetworkProxyConfig(c),
        clearConfig: () => store.clearNetworkProxyConfig(),
        getState: () => store.getNetworkProxyState(),
        commitState: (st: PersistedProxyState) => store.commitNetworkProxyState(st),
        savePassword: (v: number, p: string) => credStore.savePassword(v, p),
        loadPassword: async (v: number) => {
          if (failMode === 'throw') {
            throw new Error('simulated AssetStore read error');
          }
          if (failMode === 'empty') {
            return '';
          }
          return credStore.loadPassword(v);
        },
        removePasswordVersion: (v: number) => credStore.removeVersion(v),
        clearPasswordCache: () => credStore.clearMemoryCache()
      });

      try {
        // 1. Save enabled password-protected proxy
        const saved = await policy.saveConfig({
          enabled: true, protocol: 'socks5', host: 'guard.example', port: 1080,
          username: 'u54', hasPassword: true, credentialVersion: 0, routingMode: 'always-relay', bypassHosts: []
        }, 'secret54');

        // 2. While loading: ALL write/edit/test/clear actions are locked (cannot submit default empty form)
        const loadingCaps = computeProxyPageCapabilities('loading', false, false, false, false);
        expect(loadingCaps.canToggleSwitch).assertFalse();
        expect(loadingCaps.canEditForm).assertFalse();
        expect(loadingCaps.canRunTest).assertFalse();
        expect(loadingCaps.canSave).assertFalse();
        expect(loadingCaps.canClear).assertFalse();
        expect(loadingCaps.allowAutoTest).assertFalse();

        // 3. Credential load returns empty string despite hasPassword=true -> enters cred-error
        failMode = 'empty';
        const cfgSnap = policy.getConfig();
        const emptyResolved = await policy.resolveActiveConfig();
        const phaseEmpty = evaluateProxyPageLoadPhase(cfgSnap, emptyResolved.password, false);
        expect(phaseEmpty).assertEqual('cred-error');

        // In cred-error with enabled config: cannot edit/test/autoTest/save(enabled=true), CAN toggle OFF & save(enabled=false) & clear
        const credErrEnabledCaps = computeProxyPageCapabilities(phaseEmpty, cfgSnap.enabled, true, true, false);
        expect(credErrEnabledCaps.canEditForm).assertFalse();
        expect(credErrEnabledCaps.canRunTest).assertFalse();
        expect(credErrEnabledCaps.allowAutoTest).assertFalse();
        expect(credErrEnabledCaps.canSave).assertFalse();
        expect(credErrEnabledCaps.canToggleSwitch).assertTrue();
        expect(credErrEnabledCaps.canClear).assertTrue();

        // Toggling switch OFF enables Save for safe disable without touching credentials
        const credErrDisableCaps = computeProxyPageCapabilities(phaseEmpty, cfgSnap.enabled, false, true, false);
        expect(credErrDisableCaps.canSave).assertTrue();
        const safelyDisabled = await policy.saveConfig({
          enabled: false, protocol: 'socks5', host: '', port: 0,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, '');
        expect(safelyDisabled.enabled).assertFalse();
        expect(safelyDisabled.host).assertEqual('guard.example');
        expect(safelyDisabled.credentialVersion).assertEqual(saved.credentialVersion);

        // 4. Credential load throws -> also enters cred-error; config load error -> config-error locks EVERYTHING
        failMode = 'throw';
        let threwOnResolve = false;
        try {
          await policy.resolveActiveConfig();
        } catch {
          threwOnResolve = true;
        }
        expect(threwOnResolve).assertTrue();
        expect(evaluateProxyPageLoadPhase(policy.getConfig(), null, true)).assertEqual('cred-error');
        expect(evaluateProxyPageLoadPhase(null, null, true)).assertEqual('config-error');
        const cfgErrCaps = computeProxyPageCapabilities('config-error', false, false, true, false);
        expect(cfgErrCaps.canToggleSwitch).assertFalse();
        expect(cfgErrCaps.canSave).assertFalse();
        expect(cfgErrCaps.canClear).assertFalse();

        // 5. Recovery: AssetStore recovers -> re-entering loads ready with original password intact
        failMode = 'none';
        const recovered = await policy.resolveActiveConfig();
        const phaseReady = evaluateProxyPageLoadPhase(policy.getConfig(), recovered.password, false);
        expect(phaseReady).assertEqual('ready');
        expect(recovered.password).assertEqual('secret54');

        // 6. Normal no-auth proxy (hasPassword=false, password='') cleanly loads as ready
        await policy.saveConfig({
          enabled: true, protocol: 'http', host: 'noauth54.example', port: 8080,
          username: '', hasPassword: false, credentialVersion: 0, routingMode: 'smart', bypassHosts: []
        }, '');
        const noAuthResolved = await policy.resolveActiveConfig();
        expect(evaluateProxyPageLoadPhase(policy.getConfig(), noAuthResolved.password, false)).assertEqual('ready');
        logInfo('T54', 'PASS loadingLocked=true credErrorProtected=true safeDisablePreserved=true recovered=true');
      } finally {
        failMode = 'none';
        await policy.clearConfig().catch(() => {});
      }
    });
  });
}
