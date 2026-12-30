import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { HostStore } from '../../storage/HostStore';
import { ProxyErrorCode, ResolvedProxyConfig } from './ProxyConfig';
import { classifyEndpointScope, extractEndpointTarget, isIpv6Literal } from './ProxyRoutingPolicy';
import {
  buildSocks5AuthPacket,
  buildSocks5ConnectPacket,
  parseSocks5AuthReply,
  parseSocks5ConnectReply,
  ResolvedSocketEndpoint,
  resolveProxyHostForSocket,
  toGenuineArrayBuffer
} from './LocalProxyBridge';

const TAG = 'ProxyTester';

export interface ProxyTestStep {
  ok: boolean;
  label: string;
}

export interface ProxyTestResult {
  ok: boolean;
  latencyMs: number;
  hasRelayTarget: boolean;
  errorCode?: ProxyErrorCode;
  steps: ProxyTestStep[];
  summaryNote: string;
}

const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');
const base64Helper = new util.Base64Helper();
const TEST_TIMEOUT_MS = 8000;

function encodeUtf8(str: string): Uint8Array {
  return textEncoder.encodeInto(str);
}

function decodeUtf8(bytes: Uint8Array): string {
  return textDecoder.decodeToString(bytes);
}

function encodeBase64(str: string): string {
  return base64Helper.encodeToStringSync(encodeUtf8(str));
}

function concatUint8(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.byteLength + b.byteLength);
  out.set(a, 0);
  out.set(b, a.byteLength);
  return out;
}

function sliceToArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const out = new ArrayBuffer(bytes.byteLength);
  new Uint8Array(out).set(bytes);
  return out;
}

function findHeaderEnd(buf: Uint8Array): number {
  for (let i = 0; i <= buf.byteLength - 4; i++) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

interface ProbeTarget {
  host: string;
  port: number;
  isRelay: boolean;
}

function resolveProbeTarget(bypassHosts: string[], overrideHost?: string, overridePort?: number): ProbeTarget {
  if (overrideHost && overrideHost.length > 0 && overridePort && overridePort > 0) {
    return { host: overrideHost, port: overridePort, isRelay: true };
  }
  try {
    const hosts = HostStore.getInstance().getHosts();
    for (let i = 0; i < hosts.length; i++) {
      const relay = hosts[i].relay;
      if (relay && relay.cellUrl && relay.cellUrl.trim().length > 0) {
        if (classifyEndpointScope(relay.cellUrl, bypassHosts) !== 'public') {
          continue;
        }
        const parsed = extractEndpointTarget(relay.cellUrl);
        if (parsed) {
          return { host: parsed.host, port: parsed.port, isRelay: true };
        }
      }
    }
  } catch {
    // HostStore may not be initialized in isolated tests
  }
  return { host: 'cloudflare.com', port: 443, isRelay: false };
}

/**
 * Layered proxy connectivity probe:
 * Step 1: Proxy server TCP/TLS connect
 * Step 2: Proxy authentication
 * Step 3: Target tunnel establishment (paired public Relay or fallback public HTTPS target)
 */
export class ProxyTester {
  static async test(
    config: ResolvedProxyConfig,
    overrideTargetHost?: string,
    overrideTargetPort?: number,
    caPem?: string
  ): Promise<ProxyTestResult> {
    const target = resolveProbeTarget(config.bypassHosts, overrideTargetHost, overrideTargetPort);
    const startMs = Date.now();
    const hasAuth = config.username.trim().length > 0;
    const authLabel = hasAuth ? '身份验证成功' : '无需身份验证';
    const targetLabel = target.isRelay ? '中继服务器隧道连通' : '基础公网隧道连通';

    if (config.protocol === 'socks5') {
      return ProxyTester.testSocks5(config, target, startMs, targetLabel);
    }
    if (config.protocol === 'http') {
      return ProxyTester.testHttpConnect(config, target, startMs, authLabel, targetLabel, false, caPem);
    }
    return ProxyTester.testHttpConnect(config, target, startMs, authLabel, targetLabel, true, caPem);
  }

  private static testHttpConnect(
    config: ResolvedProxyConfig,
    target: ProbeTarget,
    startMs: number,
    authLabel: string,
    targetLabel: string,
    isHttpsProxy: boolean,
    caPem?: string
  ): Promise<ProxyTestResult> {
    return new Promise<ProxyTestResult>((resolve) => {
      let settled = false;
      let connectedProxy = false;
      let rxBuf = new Uint8Array(0);
      const family = isIpv6Literal(config.host) ? 2 : 1;
      const targetAuthority = `${isIpv6Literal(target.host) ? `[${target.host}]` : target.host}:${target.port}`;

      let tcp: socket.TCPSocket | null = null;
      let tlsSock: socket.TLSSocket | null = null;
      let closeGraceTimer: number = -1;

      const finish = (res: ProxyTestResult): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        if (closeGraceTimer >= 0) {
          clearTimeout(closeGraceTimer);
          closeGraceTimer = -1;
        }
        if (tcp) {
          try {
            tcp.off('message');
            tcp.off('close');
            tcp.off('error');
            tcp.close().catch(() => {});
          } catch {
            // ignore
          }
        }
        if (tlsSock) {
          try {
            tlsSock.off('message');
            tlsSock.off('close');
            tlsSock.off('error');
            tlsSock.close().catch(() => {});
          } catch {
            // ignore
          }
        }
        resolve(res);
      };

      const failConnect = (code: ProxyErrorCode, msg: string): void => {
        finish({
          ok: false,
          latencyMs: Date.now() - startMs,
          hasRelayTarget: target.isRelay,
          errorCode: code,
          steps: [{ ok: false, label: msg }],
          summaryNote: `错误类型：${code}`
        });
      };

      const handleResponseChunk = (raw: ArrayBuffer): void => {
        rxBuf = concatUint8(rxBuf, new Uint8Array(toGenuineArrayBuffer(raw)));
        const headerEnd = findHeaderEnd(rxBuf);
        if (headerEnd < 0) {
          return;
        }
        const firstLine = (decodeUtf8(rxBuf.subarray(0, headerEnd)).split('\r\n')[0] ?? '').trim();
        const m = /^HTTP\/\d\.\d\s+(\d{3})/.exec(firstLine);
        const status = m ? parseInt(m[1], 10) : 0;
        const elapsed = Date.now() - startMs;

        if (status === 200) {
          finish({
            ok: true,
            latencyMs: elapsed,
            hasRelayTarget: target.isRelay,
            steps: [
              { ok: true, label: '代理服务器连接成功' },
              { ok: true, label: authLabel },
              { ok: true, label: targetLabel }
            ],
            summaryNote: target.isRelay
              ? `连接耗时 ${elapsed} ms · 实际电脑在线与配对状态需在连接主机后确认`
              : `连接耗时 ${elapsed} ms · 实际中继兼容性与电脑在线状态需配对后确认`
          });
          return;
        }
        if (status === 407) {
          finish({
            ok: false,
            latencyMs: elapsed,
            hasRelayTarget: target.isRelay,
            errorCode: 'proxy_auth_failed',
            steps: [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: '代理身份验证失败（用户名或密码错误）' }
            ],
            summaryNote: '错误类型：proxy_auth_failed'
          });
          return;
        }
        if (status === 502 || status === 503 || status === 504 || status === 403) {
          finish({
            ok: false,
            latencyMs: elapsed,
            hasRelayTarget: target.isRelay,
            errorCode: 'target_unreachable_via_proxy',
            steps: [
              { ok: true, label: '代理服务器连接成功' },
              { ok: true, label: authLabel },
              { ok: false, label: target.isRelay ? '中继服务器经代理仍不可达或超时' : '目标公网服务器经代理不可达' }
            ],
            summaryNote: '错误类型：target_unreachable_via_proxy'
          });
          return;
        }
        failConnect('proxy_protocol_error', `代理协议响应异常（${firstLine || '未知响应'}）`);
      };

      const timer = setTimeout(() => {
        if (!connectedProxy) {
          failConnect('proxy_unreachable', '连接代理服务器超时，请检查地址、端口或当前网络');
        } else {
          finish({
            ok: false,
            latencyMs: Date.now() - startMs,
            hasRelayTarget: target.isRelay,
            errorCode: 'target_unreachable_via_proxy',
            steps: [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: '等待代理隧道响应超时' }
            ],
            summaryNote: '错误类型：target_unreachable_via_proxy'
          });
        }
      }, TEST_TIMEOUT_MS);

      let connectReq = `CONNECT ${targetAuthority} HTTP/1.1\r\nHost: ${targetAuthority}\r\n`;
      if (config.username.trim().length > 0) {
        const basic = encodeBase64(`${config.username.trim()}:${config.password}`);
        connectReq += `Proxy-Authorization: Basic ${basic}\r\n`;
      }
      connectReq += '\r\n';

      const scheduleCloseFail = (msg: string): void => {
        if (settled || closeGraceTimer >= 0) {
          return;
        }
        closeGraceTimer = setTimeout(() => {
          closeGraceTimer = -1;
          failConnect('proxy_unreachable', msg);
        }, 40);
      };

      if (!isHttpsProxy) {
        tcp = socket.constructTCPSocketInstance();
        tcp.on('message', (info: socket.SocketMessageInfo) => handleResponseChunk(info.message));
        tcp.on('close', () => scheduleCloseFail('代理服务器在握手阶段断开连接'));
        tcp.on('error', () => failConnect('proxy_unreachable', '无法连接到代理服务器（请检查地址与端口）'));
        resolveProxyHostForSocket(config.host).then((resolved: ResolvedSocketEndpoint) => {
          if (settled) {
            return Promise.resolve();
          }
          return tcp!.connect({
            address: { address: resolved.address, port: config.port, family: resolved.family },
            timeout: TEST_TIMEOUT_MS
          });
        }).then(() => {
          if (settled) {
            return Promise.resolve();
          }
          connectedProxy = true;
          return tcp!.send({ data: sliceToArrayBuffer(encodeUtf8(connectReq)) });
        }).catch((err: BusinessError) => {
          hilog.warn(0xFF00, TAG, 'HTTP proxy connect failed: code=%{public}d msg=%{public}s', err?.code ?? 0, err?.message ?? '');
          failConnect('proxy_unreachable', '无法连接到代理服务器（请检查地址、端口或网络）');
        });
      } else {
        tlsSock = socket.constructTLSSocketInstance();
        let resolvedEndpoint: ResolvedSocketEndpoint = { address: config.host.trim(), family };
        resolveProxyHostForSocket(config.host, 'tls').then((ep: ResolvedSocketEndpoint) => {
          resolvedEndpoint = ep;
          if (settled) {
            return Promise.resolve();
          }
          const bindAddr = ep.family === 2 ? '::' : '0.0.0.0';
          return tlsSock!.bind({ address: bindAddr, port: 0, family: ep.family });
        }).then(() => {
          if (settled) {
            return Promise.resolve();
          }
          tlsSock!.on('message', (info: socket.SocketMessageInfo) => handleResponseChunk(info.message));
          tlsSock!.on('close', () => scheduleCloseFail('HTTPS 代理在握手阶段断开连接'));
          tlsSock!.on('error', (err: BusinessError) => {
            const codeNum = err?.code ?? 0;
            hilog.warn(0xFF00, TAG, 'HTTPS proxy socket error: code=%{public}d msg=%{public}s', codeNum, err?.message ?? '');
            if (!connectedProxy) {
              // connect() promise rejection carries the exact NetStack/TLS BusinessError code (e.g. 2303505)
              return;
            }
            const isTls = (codeNum >= 2303500 && codeNum <= 2303599) || (codeNum >= 2303100 && codeNum <= 2303199);
            failConnect(
              isTls ? 'proxy_protocol_error' : 'proxy_unreachable',
              isTls ? 'HTTPS 代理 TLS 证书或协议校验失败' : '无法连接到 HTTPS 代理服务器'
            );
          });
          const secureOptions: socket.TLSSecureOptions = caPem ? { ca: [caPem] } : {};
          return tlsSock!.connect({
            address: { address: resolvedEndpoint.address, port: config.port, family: resolvedEndpoint.family },
            secureOptions
          });
        }).then(() => {
          if (settled) {
            return Promise.resolve();
          }
          connectedProxy = true;
          return tlsSock!.send(connectReq);
        }).catch((err: BusinessError) => {
          const codeNum = err?.code ?? 0;
          hilog.warn(0xFF00, TAG, 'HTTPS proxy connect failed: code=%{public}d msg=%{public}s', codeNum, err?.message ?? '');
          const isTls = (codeNum >= 2303500 && codeNum <= 2303599) || (codeNum >= 2303100 && codeNum <= 2303199);
          failConnect(
            isTls ? 'proxy_protocol_error' : 'proxy_unreachable',
            isTls ? 'HTTPS 代理 TLS 握手失败，请确认协议与证书' : '无法连接到 HTTPS 代理服务器'
          );
        });
      }
    });
  }

  private static testSocks5(
    config: ResolvedProxyConfig,
    target: ProbeTarget,
    startMs: number,
    targetLabel: string
  ): Promise<ProxyTestResult> {
    return new Promise<ProxyTestResult>((resolve) => {
      const tcp = socket.constructTCPSocketInstance();
      let settled = false;
      let connectedProxy = false;
      let step: 'method' | 'auth' | 'connect' = 'method';
      let rxBuf = new Uint8Array(0);
      const hasAuth = config.username.trim().length > 0;
      let negotiatedAuthLabel = hasAuth ? '身份验证成功' : '服务器无需身份验证';
      const family = isIpv6Literal(config.host) ? 2 : 1;
      let closeGraceTimer: number = -1;

      const finish = (res: ProxyTestResult): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        if (closeGraceTimer >= 0) {
          clearTimeout(closeGraceTimer);
          closeGraceTimer = -1;
        }
        try {
          tcp.off('message');
          tcp.off('close');
          tcp.off('error');
          tcp.close().catch(() => {});
        } catch {
          // ignore
        }
        resolve(res);
      };

      const fail = (code: ProxyErrorCode, steps: ProxyTestStep[]): void => {
        finish({
          ok: false,
          latencyMs: Date.now() - startMs,
          hasRelayTarget: target.isRelay,
          errorCode: code,
          steps,
          summaryNote: `错误类型：${code}`
        });
      };

      const timer = setTimeout(() => {
        if (!connectedProxy) {
          fail('proxy_unreachable', [{ ok: false, label: '连接 SOCKS5 代理超时，请检查地址与端口' }]);
        } else if (step === 'connect') {
          fail('target_unreachable_via_proxy', [
            { ok: true, label: '代理服务器连接成功' },
            { ok: true, label: negotiatedAuthLabel },
            { ok: false, label: '代理已连通，但目标服务器连接超时' }
          ]);
        } else {
          fail('proxy_protocol_error', [
            { ok: true, label: '代理服务器连接成功' },
            { ok: false, label: 'SOCKS5 握手超时，请确认协议类型是否正确' }
          ]);
        }
      }, TEST_TIMEOUT_MS);

      const sendConnect = (): void => {
        const req = buildSocks5ConnectPacket(target.host, target.port);
        if (!req) {
          fail('proxy_protocol_error', [
            { ok: true, label: '代理服务器连接成功' },
            { ok: true, label: negotiatedAuthLabel },
            { ok: false, label: '目标域名过长，无法发起 SOCKS5 请求' }
          ]);
          return;
        }
        step = 'connect';
        tcp.send({ data: sliceToArrayBuffer(req) }).catch(() => {
          fail('proxy_unreachable', [{ ok: false, label: 'SOCKS5 发送连接请求失败' }]);
        });
      };

      tcp.on('message', (info: socket.SocketMessageInfo) => {
        if (settled) {
          return;
        }
        rxBuf = concatUint8(rxBuf, new Uint8Array(toGenuineArrayBuffer(info.message)));
        if (step === 'method') {
          if (rxBuf.byteLength < 2) {
            return;
          }
          const ver = rxBuf[0];
          const method = rxBuf[1];
          rxBuf = rxBuf.subarray(2);
          if (ver !== 0x05) {
            fail('proxy_protocol_error', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: '非 SOCKS5 协议响应，请检查协议类型' }
            ]);
            return;
          }
          if (method === 0xff) {
            fail('proxy_auth_failed', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: 'SOCKS5 代理需要用户名与密码认证' }
            ]);
            return;
          }
          if (method === 0x02) {
            const auth = buildSocks5AuthPacket(config.username.trim(), config.password);
            if (!auth) {
              fail('proxy_auth_failed', [
                { ok: true, label: '代理服务器连接成功' },
                { ok: false, label: 'SOCKS5 用户名或密码长度超出协议限制（最多 255 字节）' }
              ]);
              return;
            }
            negotiatedAuthLabel = '身份验证成功';
            step = 'auth';
            tcp.send({ data: sliceToArrayBuffer(auth) }).catch(() => {
              fail('proxy_unreachable', [{ ok: false, label: 'SOCKS5 发送认证失败' }]);
            });
            return;
          }
          if (method === 0x00) {
            negotiatedAuthLabel = hasAuth ? '服务器未要求验证账号密码' : '服务器无需身份验证';
            sendConnect();
            return;
          }
          fail('proxy_protocol_error', [
            { ok: true, label: '代理服务器连接成功' },
            { ok: false, label: `SOCKS5 返回不支持的认证方式 (${method})` }
          ]);
          return;
        }

        if (step === 'auth') {
          const authReply = parseSocks5AuthReply(rxBuf);
          if (authReply.status === 'incomplete') {
            return;
          }
          rxBuf = rxBuf.subarray(2);
          if (authReply.status === 'protocol_error') {
            fail('proxy_protocol_error', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: `SOCKS5 认证响应协议版本异常 (${authReply.ver})` }
            ]);
            return;
          }
          if (authReply.status === 'auth_failed') {
            fail('proxy_auth_failed', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: false, label: '代理身份验证失败（用户名或密码错误）' }
            ]);
            return;
          }
          sendConnect();
          return;
        }

        if (step === 'connect') {
          const parsed = parseSocks5ConnectReply(rxBuf);
          if (parsed.status === 'incomplete') {
            return;
          }
          const elapsed = Date.now() - startMs;
          if (parsed.status === 'rep_error') {
            fail('target_unreachable_via_proxy', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: true, label: negotiatedAuthLabel },
              { ok: false, label: target.isRelay ? '中继服务器经代理仍不可达或超时' : '目标公网服务器经代理不可达' }
            ]);
            return;
          }
          if (parsed.status === 'protocol_error') {
            fail('proxy_protocol_error', [
              { ok: true, label: '代理服务器连接成功' },
              { ok: true, label: negotiatedAuthLabel },
              { ok: false, label: `SOCKS5 响应协议或地址类型异常 (${parsed.atyp})` }
            ]);
            return;
          }
          finish({
            ok: true,
            latencyMs: elapsed,
            hasRelayTarget: target.isRelay,
            steps: [
              { ok: true, label: '代理服务器连接成功' },
              { ok: true, label: negotiatedAuthLabel },
              { ok: true, label: targetLabel }
            ],
            summaryNote: target.isRelay
              ? `连接耗时 ${elapsed} ms · 实际电脑在线与配对状态需在连接主机后确认`
              : `连接耗时 ${elapsed} ms · 实际中继兼容性与电脑在线状态需配对后确认`
          });
        }
      });

      tcp.on('close', () => {
        if (settled || closeGraceTimer >= 0) {
          return;
        }
        // Grace window allows any already-buffered auth/status reply frame to be dispatched before reporting close.
        closeGraceTimer = setTimeout(() => {
          closeGraceTimer = -1;
          fail('proxy_unreachable', [{ ok: false, label: 'SOCKS5 代理在握手阶段断开连接' }]);
        }, 40);
      });
      tcp.on('error', () => {
        fail('proxy_unreachable', [{ ok: false, label: '无法连接到代理服务器（请检查地址、端口或当前网络）' }]);
      });

      resolveProxyHostForSocket(config.host).then((resolved: ResolvedSocketEndpoint) => {
        if (settled) {
          return Promise.resolve();
        }
        return tcp.connect({
          address: { address: resolved.address, port: config.port, family: resolved.family },
          timeout: TEST_TIMEOUT_MS
        });
      }).then(() => {
        if (settled) {
          return Promise.resolve();
        }
        connectedProxy = true;
        const greeting = hasAuth ? new Uint8Array([0x05, 0x02, 0x00, 0x02]) : new Uint8Array([0x05, 0x01, 0x00]);
        return tcp.send({ data: sliceToArrayBuffer(greeting) });
      }).catch((err: BusinessError) => {
        hilog.warn(0xFF00, TAG, 'SOCKS5 proxy connect failed: code=%{public}d msg=%{public}s', err?.code ?? 0, err?.message ?? '');
        fail('proxy_unreachable', [{ ok: false, label: '无法连接到代理服务器（请检查地址、端口或当前网络）' }]);
      });
    });
  }
}
