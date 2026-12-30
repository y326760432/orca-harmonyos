# KoraDeck（HarmonyOS）自定义网络代理设计方案（v3）

- **目标分支**：`1.0.2`
- **适用工程**：`orca-harmonyos`（兼容 SDK `26.0.0`，目标 SDK `26.0.1`）
- **状态**：**设计评审已通过（Phase 0 模拟器实测已完成）**；正在推进 **Phase 1 交互原型审核** 与 **Phase 0.5 边界补测**（UI 改动严格遵循 `AGENTS.md`）

---

## 1. 背景与目标

### 1.1 问题背景
KoraDeck（HarmonyOS 客户端）与桌面端 Orca 的连接存在多种路径：
1. **局域网 / Tailscale 直连**：手机与电脑在同一局域网或私有组网内，直接连接 `ws://` / `wss://` 私有地址。
2. **Cloud Relay 云中继**：手机在蜂窝网络或跨网环境时，通过 `relay.cellUrl` 建立 `wss://.../v1/connect/<relayHostId>` 通道。
3. **公网直连主机（无 Relay）**：部分用户将电脑端直接暴露在公网域名/IP 的 `wss://` / `ws://` 上进行连接。
4. **会话外链资源**：聊天 Markdown 中的外链图片与内嵌 WebView 引用外部资源。

在部分受限网络环境下，Cloud Relay、公网主机或外链资源可能无法直连，但普通用户通常不知道何时需要开启代理；如果全局强制走代理，又会导致局域网电脑无法直连。

### 1.2 设计目标
1. **协议覆盖**：支持用户填写自己的海外代理，目标覆盖 **HTTP**、**HTTPS**、**SOCKS5**（含无认证与用户名/密码认证）；其中 HTTPS 与 SOCKS5 的底层传输方案先经 **Phase 0 真机/模拟器预研验证** 后锁定最终实现。
2. **智能分流（用户低心智负担）**：
   - 局域网 / Tailscale / 本机等私网目标**永远直连**；
   - 默认采用「**智能分流**」：公网中继与公网目标优先直连，直连失败或超时后自动启用代理兜底，无需反复手动开关。
3. **失败闭环引导**：未开启代理和已开启代理但代理失效的场景均有清晰错误分类与快捷处理入口；配对失败去设置代理后支持平滑恢复（并妥善处理邀请码过期）。
4. **不破坏现有协议与兼容性**：保持 `RpcConnectionSnapshot.activePath` 枚举不变、确保首次扫码配对的一次性 `inviteToken` 不因并发竞速被误消费。
5. **清晰的安全边界与凭据保护**：明确区分 E2EE、外层 TLS 与明文传输边界，代理密码与普通配置分离并使用系统安全存储保护。

---

## 2. 应用网络出口完整盘点

对照当前 `1.0.2` 分支代码，应用内所有网络出口共 **4 类**（特别注意：聊天图片展示与保存到相册当前走的是两条独立链路）：

| 编号 | 类别 | 源码位置 | 当前传输方式 | 现状问题与改造目标 |
| --- | --- | --- | --- | --- |
| 1 | **核心 RPC 通道** | `entry/src/main/ets/transport/rpc/OrcaRpcClient.ets`<br>`entry/src/main/ets/pages/PairPage.ets` | `@kit.NetworkKit` `webSocket`（`ws://` / `wss://`） | 聊天、终端、文件传输、WebBundle 拉取、通知、配对全部复用此通道；改造为接入代理路由与安全竞速策略 |
| 2 | **聊天外链图片展示** | `entry/src/main/ets/services/ImagePreviewCache.ets:319`<br>`entry/src/main/ets/components/MarkdownView.ets:274` | `getCachedUri()` 对 `http(s)://` 直接透传原 URL 给 ArkUI `Image()` | **易遗漏出口**：ArkUI `Image()` 不走应用内 `http.createHttp()` 的单请求代理参数；改造为统一受控下载并落盘缓存为 `file://...` |
| 3 | **外链图片保存到相册** | `entry/src/main/ets/services/ImagePreviewCache.ets:712` | `@kit.NetworkKit` `http.createHttp()` | 改造为与出口 2 共用同一套受控下载与本地缓存链路，避免「保存成功但展示失败」的不一致体验 |
| 4 | **内嵌 WebView** | `entry/src/main/ets/components/InlineWebVisualCard.ets`<br>`entry/src/main/ets/pages/FilePreviewPage.ets`<br>`entry/src/main/ets/pages/DocumentPreviewPage.ets`<br>`entry/src/main/ets/pages/HostWebShellPage.ets` | `@kit.ArkWeb` (`Web` 组件) | 主体资源由虚拟本地域名拦截；外部 CDN/图片通过 `webview.ProxyController` 管理（需遵守其应用全局生效与异步回调特性） |

### 2.1 外链图片统一受控下载链路（解决出口 2 与 3 割裂）

```text
Markdown 外链图片 URL (http:// 或 https://)
        │
        ▼
ImagePreviewCache.ensureRemoteImageCached(context, url)
        │
        ├── 命中内存/磁盘缓存 ──► 返回 file://<cachePath>
        │
        └── 未命中 ──► ProxyRoutingPolicy 决策（私网直连 / 公网按策略直连或走代理）
                            │
                            ▼
                      受控 HTTP 下载（大小上限、超时、Content-Type 校验）
                            │
                            ▼
                      写入 cacheDir/orca-chat-images/
                            │
                            ▼
                      返回 file://... 供 ArkUI Image() 展示与相册保存共用
```

约束细节：
- 单张外链图片下载增加大小上限（如 `20 MiB`）与连接/读取超时，防止异常大文件耗尽内存或磁盘；
- `ImagePreviewCache.getCachedUri()` 仅同步返回已落盘的 `file://`；未缓存的外链图片由 `MarkdownView` 触发异步下载占位并在完成后刷新为 `file://`；
- 私有网段图片 URL 始终直连，绝不发往海外代理。

---

## 3. HarmonyOS SDK 能力核对与 Phase 0 技术预研

### 3.1 本机 SDK（26.0.0 / 26.0.1）与模拟器实测能力矩阵

> **实测环境**：Mate 90 Pro 模拟器（`OpenHarmony-7.0.0.130`，API 26）+ PC 端独立 HTTP / HTTPS / SOCKS5 靶场 + `ohosTest` Hypium 仪器测试。结果严格按 **PASS**（明确功能断言通过）、**OBSERVED**（能力探测记录现象）、**UNSUPPORTED**（确认平台原生限制）三类标注。

| 用例 | 分类 | 验证能力 | 模拟器实测结果 | 对架构的关键影响 |
| --- | --- | --- | --- | --- |
| **T1A** | **PASS** | 原生 `webSocket` + 无账密 HTTP 代理 | 44 ms，`wss://mock-relay.test:18102` 远程域名建连并回声通过 | 无账密 HTTP 代理可直接走系统原生 `webSocket` |
| **T1B** | **UNSUPPORTED** | 原生 `webSocket` + **带账密 HTTP 代理** | 靶场证实 `hasAuth=false`（原生 `webSocket` 忽略了 `HttpProxy.username/password`，代理返回 407 报 `ws.error: 200`） | **重大发现**：带账密 HTTP 代理不可直走原生 `webSocket`，必须经本地桥接注入 `Proxy-Authorization` |
| **T1D** | **PASS** | 本地桥接 → 带账密 HTTP 代理（`wss://`） | 100 ms，`hasAuth=true, authOk=true`，回声通过 | 本地桥接可补齐原生 `webSocket` 缺失的 HTTP 代理账密认证 |
| **T1C** | **OBSERVED** | 原生 `webSocket` 错误密码探测 | 捕获 `ws.error: 200`（因原生本就不发账密，**不能**替代桥接密码错误分类验证，已在 Phase 0.5 补列 T8） | 桥接层的 407 / SOCKS5 认证失败分类必须在 T8 单独断言 |
| **T2** | **PASS** | `webSocket` `proxy: 'no-proxy'` 绕过应用代理 | `proxyHits=0, wsHits=1`，局域网回声通过 | 即使开启系统/应用级代理，局域网直连仍可 100% 绕过 |
| **T3A** | **PASS** / **OBSERVED** | 本地桥接 → 带账密 SOCKS5（`wss://` + 远程 DNS）及本地鉴权探测 | 118 ms，`atyp=DOMAIN`, `target=mock-relay.test:18102`；同时观测到 **`webSocket` 不会向 `127.0.0.1` 桥接发送 `Proxy-Authorization`**（`matched=0, missing=1`） | ① SOCKS5 远程域名解析生效；② 桥接对 `webSocket` 不能依赖 `Proxy-Authorization` 鉴权，需采用「随机端口 + 精确 `host:port` 临时租约白名单 + 私网拦截」 |
| **T3B** | **PASS** | 本地桥接 → SOCKS5 3 路并发与大包传输 | 3 路并发 `wss://` + 150 条文本 + 1.5 MB 二进制（双向 ~3.17 MB），耗时 1.44~1.78 s，`peakTunnels=3, activeAfter=0`（注：串行回显未覆盖慢消费者持续积压，已在 Phase 0.5 补列 T10） | 并发与连接回收基本稳定，生产版需补齐有界队列与背压控制 |
| **T4A** | **PASS** | 本地桥接 → 带账密 HTTPS 代理（**TLS-in-TLS** `wss://`） | 95 ms，`httpsProxyAuth=true`，回声通过 | **核心避坑**：`TLSSocket.on('message')` 返回的 `message` 并非原生 `ArrayBuffer`（直接传 `TCPSocketConnection.send()` 报 `401 Parameter error`），须归一化拷贝为原生 `ArrayBuffer` |
| **T4B** | **PASS** | `http.request` → 本地桥接 → 带账密 HTTPS 代理（图片下载） | 200 OK，68 B PNG，`httpPassedLocalAuth=1` | 证实 `http` 模块可正常传递本地 `Proxy-Authorization` 令牌 |
| **T5A** | **PASS** | 原生 `http.request({ usingSocks5Proxy })` + `PROXY_MODE` | 200 OK，`atyp=DOMAIN` | 外链图片走 SOCKS5 可直走原生 `usingSocks5Proxy` |
| **T5B** | **OBSERVED** | `TCPSocket` 收发 SOCKS5 握手后再 `constructTLSSocketInstance` | `UPGRADE_SUCCEEDED_EVEN_AFTER_DATA` | 仅作平台能力观察记录，不作为当前主架构依赖 |
| **T6** | **OBSERVED** | `ArkWeb` `ProxyController` API 与 `user:pass@` 探测 | `applyProxyOverride` / `removeProxyOverride` 回调正常；`insertProxyRule('http://user:pass@...')` 超时未生效（**尚未验证真实网页流量路由**，已在 Phase 0.5 T15 与 Phase 5 覆盖） | ArkWeb 维持 P1 优先级，不阻塞核心 RPC 链路 |
| **T7** | **PASS** | `@kit.AssetStoreKit` 密码 CRUD | `add / query / update / remove` 通过，删除后再查返回 `24000002:The asset is not found.`（后续单测需显式断言 `err.code === 24000002`） | 正式采用 `AssetStoreKit` 隔离保存代理密码 |

### 3.2 定稿后的生产传输架构与桥接工程约束

1. **按协议与通道的精确路由表**：
   - **私有/局域网目标**：`webSocket` 显式 `'no-proxy'`、`http` 显式 `usingProxy: false`、`ArkWeb` 加入 bypass 规则。
   - **无账密 HTTP 代理**：`webSocket` 直走原生 `HttpProxy`、`http` 直走原生 `usingProxy`、`ArkWeb` 直走 `insertProxyRule('http://host:port')`。
   - **带账密 HTTP 代理 / HTTPS 代理 / SOCKS5 代理**：
     - `webSocket`（含 `wss://` 及公网 `ws://`）：走按需启停的 **`LocalProxyBridge`（`127.0.0.1:<随机端口>`）**；
     - `http` 图片下载：走 SOCKS5 时直走原生 `usingSocks5Proxy`（`PROXY_MODE`）；走带账密 HTTP 时直走原生 `usingProxy`；走 HTTPS 代理时走 `LocalProxyBridge` 并**继续启用已验证可行的本地 `Proxy-Authorization` 令牌校验**；
     - **支持非 `CONNECT` 请求**：生产版 `LocalProxyBridge` 除 `CONNECT` 外，同时补齐明文 HTTP 请求转发与公网 `ws://` 转发（PoC 版对非 `CONNECT` 返回 `405` 仅限验证阶段，正式实现需按协议补齐）；
     - **IPv6 兼容**：上游拨号根据主机字面量动态设置 `family: isIpv6 ? 2 : 1`（不得写死 `family: 1`），SOCKS5 对 IPv6 字面量支持 `ATYP=0x04`，域名使用 `ATYP=0x03`。
     - **TLS 缓冲区归一化**：转发 `TLSSocket.on('message')` 数据前必须通过 `toGenuineArrayBuffer()` 拷贝为原生 `ArrayBuffer`。
2. **生产版 `LocalProxyBridge` 流量背压、超时与资源上限（严禁直接照搬 PoC）**：

| 控制项 | 生产初始阈值 | 触发后行为 |
| --- | --- | --- |
| 单连接待发送队列上限 | `4 MiB` | 拒绝继续无限堆积；主动关闭该隧道并向上层上报背压/断流错误触发受控重连 |
| 全局待发送队列上限 | `16 MiB` | 暂停接收或拒绝新增隧道；若无法实施有效流控，则主动关闭发生数据积压的对应隧道并上报背压错误。**严禁丢弃部分字节后继续复用该连接**（避免破坏连续 TLS/WebSocket 字节流） |
| 握手前 `pendingFromClient` 上限 | `64 KiB` | 超过立即关闭连接 |
| 本地请求头读取超时 | `5 s` | 关闭半开连接，释放计数 |
| 上游代理协议握手超时 | `8 s` | 关闭上游连接并向本地返回可区分的 `502` / `407` 状态 |
| 最大并发隧道数 / 未完成握手数 | `12` / `6` | 超限直接拒绝（`503`）并释放资源 |
| 无活跃隧道自动关闭桥接 | `30 s` | 自动停止 `TCPSocketServer` 释放端口，下次拨号按需重启 |

3. **本地环回桥接安全边界（明示局限并收紧）**：
   - **客观事实**：仅靠 `127.0.0.1` + 随机端口无法在操作系统层证明连接发起方必定是当前进程（`webSocket` 无法向 `127.0.0.1` 发送本地认证头）。
   - **生产加固措施**：
     1. **精确 `host:port` 临时租约白名单**：每次 RPC 拨号前临时登记目标 `host:port` 租约，连接建立/结束或超时后立即撤销租约，绝不只按宽泛域名长期放行；
     2. **`http` 图片通道保留本地令牌鉴权**：经 T4B 证实 `http.createHttp()` 可传 `Proxy-Authorization`，本地桥接对 HTTP 图片下载保持随机令牌校验；
     3. **禁止私网/回环目标转发**：桥接层二次校验目标 `host`，一律拒绝 `127.0.0.1` 及 4.2 所列私网/内网目标；
     4. **远程 DNS 边界声明**：在远程 DNS 模式下，客户端仅能对目标域名与已知私网规则做前置拦截，最终域名解析由用户配置的海外代理执行，客户端无法单方面保证远端不会将公网域名解析到内网 IP（这是所有远程 DNS 代理的固有边界）；
     5. **与 ArkWeb 隔离**：ArkWeb 若需请求动态第三方 CDN，**绝不放宽 RPC 桥接的精确白名单**；ArkWeb 仅在无账密代理时直接使用 `ProxyController` 原生规则，或在 Phase 5 单独评估隔离的只读公网转发策略。

---

## 4. 连接、配对与智能分流策略

### 4.1 保持 `activePath` 兼容，新增独立代理状态

现有多处业务强依赖 `activePath === 'relay'`（如 `PairPage.ets:266` 的中继凭据更新校验、`PairPage.ets:406`、`NativeChatPage.ets:2868`、`NativeHostPage.ets:1513`、`MobileWebShellBridge.ets:300`）。因此**严禁修改 `activePath` 枚举**，改为在 `RpcConnectionSnapshot` 中增加正交字段：

```ts
export interface RpcConnectionSnapshot {
  state: ConnectionState;
  reconnectAttempt: number;
  lastConnectedAt: number | null;
  lastInboundAt: number | null;
  generation: number;
  activePath: 'lan' | 'tailscale' | 'relay';
  endpointScope: 'private' | 'public';
  viaProxy: boolean;
  proxyProtocol?: ProxyProtocol;
}
```

- `MobileWebShellBridge.ets` 仍透传原 `activePath`，向后完全兼容；
- 原生 UI（连接状态徽标、配对确认页、诊断日志）通过 `activePath` + `viaProxy` 组合展示（如 `Cloud Relay（代理）`），不会误判为局域网，也不会跳过配对校验。

### 4.2 私有地址与直连目标识别规则

以下目标在任何代理模式下均**强制直连**（`webSocket` 显式 `'no-proxy'`，`http` 显式 `usingProxy: false`，`ArkWeb` 加入 bypass）：

1. **私有 / 特殊 IP 网段**：
   - IPv4：`127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`100.64.0.0/10`（Tailscale / CGNAT）、`169.254.0.0/16`
   - IPv6：`::1`、`fc00::/7`（ULA）、`fe80::/10`（Link-Local）
2. **本机 / 内网 / Tailscale 域名**：
   - `localhost`、`*.localhost`
   - `*.local`、`*.lan`、`*.home.arpa`、`*.internal`、`*.invalid`（覆盖所有 ArkWeb 虚拟本地域名）
   - `*.ts.net`（Tailscale MagicDNS 域名）
   - 不含 `.` 的单标签主机名（如 `mac-studio`、`workstation`，局域网 / MagicDNS 短主机名）
3. **预留用户直连排除名单**（数据模型预留 `bypassHosts: string[]`，满足自定义内网后缀如 `*.corp.example.com` 场景；UI 放在高级折叠区或后续按需开放）。

### 4.3 代理工作模式与系统代理关系

明确区分三种网络状态，避免“关闭自定义代理”与“系统代理”语义混淆：

| 状态 | 私有/局域网目标 | 公网目标（Relay / 公网直连主机 / 外链图片） | 代理故障时行为 |
| --- | --- | --- | --- |
| **自定义代理关闭（默认）** | 维持系统默认（局域网直连，与 1.0.1 一致） | 跟随系统网络设置（含系统 Wi-Fi 代理 / VPN） | 无自定义代理介入 |
| **自定义代理开启 · 智能分流（推荐）** | 永远强制直连（`no-proxy`） | 直连优先，直连失败或超时后自动切换自定义代理；缓存当前网络下的有效路径 | 若自定义代理不可用，仍允许直连通道胜出，同时记录代理异常供状态提示 |
| **自定义代理开启 · 公网始终走代理** | 永远强制直连（`no-proxy`） | 公网中继、公网直连主机与外链图片直接经自定义代理发起 | **禁止静默回退为公网直连**；明确报代理失败并引导检查代理设置或切换模式 |

> **最高优先级规则：所有连接候选必须先独立执行目标地址分类，再决定是否参与竞速与代理策略**
> 覆盖全部 4 种 `host.endpoint` × `relay` 组合（同时新增 `endpointScope: 'private' | 'public'`，避免公网直连主机在 UI 中被误标为「局域网」）：
>
> | 主机 `endpoint` | `relay` | 智能分流（`smart`） | 公网与中继始终走代理（`always-relay`） |
> | --- | --- | --- | --- |
> | 私网 | 无 | 私网直连（`no-proxy`） | 私网直连（`no-proxy`） |
> | 私网 | 有 | 私网直连优先，Relay 直连→代理自动兜底 | 私网直连 + Relay 代理 |
> | 公网 | 无 | 公网直连优先，代理自动兜底 | 公网直接走代理 |
> | 公网 | 有 | 两个公网候选均各自直连优先、代理兜底 | **两个公网候选均直接经代理**（绝不出现公网直连） |

### 4.4 首次扫码配对 vs 已配对设备重连（避免破坏一次性 `inviteToken`）

`PairPage.ets:159-168` 在首次扫码配对时会将 `offer.relay.inviteToken` 临时放入 `relay.resumeToken`（并带有 `resumeExpiresAt`），且 `OrcaRpcClient.ets:486` 在 WebSocket `open` 后会立即发送 `relay-auth`。由于目前无法确认 Relay 服务端是否允许同一 `inviteToken` 并发认证，必须区分两种场景：

| 场景 | 识别方式 | Relay 连接与认证策略 |
| --- | --- | --- |
| **首次配对** | 持有一次性 `inviteToken`（来自 `PairingOffer` / 未注册设备密钥前） | **严禁并发提交 `relay-auth`**：<br>- `smart` 模式：先尝局域网直连（0ms）→ 350ms 后发起 Relay 直连；**仅当 Relay 直连明确失败或建连超时并关闭后**，才发起 Relay 代理连接；或者两条连接竞速 TCP/WS `open`，通过互斥锁只允许**先 `open` 的唯一一条**发送 `relay-auth` 并立即取消另一条。<br>- `always-relay` 模式：局域网直连与「仅 Relay 代理」竞速，不发起 Relay 直连，天然单发 `relay-auth`。 |
| **已配对设备重连** | 已持有持久化 `resumeToken` 与 Ed25519 设备密钥 | 默认同样采用「**单发认证门控（先 `open` 者发送 `relay-auth`）**」或串行回退；仅在 Phase 0 / 联调确认 Relay 服务端允许同一 `resumeToken` 并发握手后，才可放开双路完整 E2EE 并发竞速。 |
| **凭据明确拒绝** | 服务端返回明确的凭据/鉴权错误码（如 `invalid_credential`、`expired`、`unauthorized`、`forbidden`、`auth-failed`） | **立即终止代理回退与自动重连**，提示用户重新扫码/重新配对。<br>**注意**：现有 `OrcaRpcClient.ets:540` 在服务端未带 `code` 时会回退为通用 `relay_rejected`，**不可将未知原因的 `relay_rejected` 一律判为凭据失效**，避免把中继临时故障误判为需要重扫。 |
| **网络层失败/超时** | DNS 失败、TCP/TLS 建连超时、WebSocket 升级失败、连接重置 | 按下方阶段表决定是否自动通过代理重试。 |

**首次配对分阶段代理回退矩阵（处理“已发送 `inviteToken` 但结果未知”边界）**：

| 失败发生阶段 | 是否允许自动经代理重试 | 失败后处理 |
| --- | --- | --- |
| DNS 解析失败 / TCP 建连失败 / TLS 握手超时 / WebSocket 升级失败 | ✅ 允许 | 立即关闭原连接并切代理重拨（此时 `inviteToken` 尚未发出） |
| 尚未发送 `relay-auth` 即断开 | ✅ 允许 | 切代理重拨，零重复消费风险 |
| **已发送 `relay-auth` 但未收到响应即断连** | ❌ 默认不自动重复提交（服务端未确认支持重复消费前，**优先引导重新扫码**） | 重试计数绑定到 `pendingOffer` 全生命周期（含从代理设置页返回），避免 4.4 与 6.2 规则叠加造成二次提交同一 `inviteToken` |
| 服务端明确返回凭据无效/过期 | ❌ 禁止 | 立即停止并引导重新扫码 |

### 4.5 分离时序指标（消除原设计 2 秒矛盾）

以 `smart` 模式为例，明确区分「触发耗时」与「建连完成耗时」：

- `T_direct_headstart = 350 ms`：局域网/Tailscale 领先探测窗口；
- `T_relay_proxy_trigger = 1500 ms`：Relay 直连启动后的等待阈值（即：若局域网未赢，最早在 `t = 350 ms` 启动 Relay 直连；若 Relay 直连快速失败，`< 100 ms` 内立即启动代理；若 Relay 直连静默黑洞超时，在 `t = 1850 ms` 触发代理拨号）；
- `T_attempt_timeout = 12000 ms`：单条代理连接超时（沿用 `CONNECT_TIMEOUT_MS`）；
- **验收指标拆分**：
  1. **代理触发响应**：Relay 直连明确失败后 `< 100 ms` 内触发代理；直连黑洞场景 `≤ 2.0 s` 触发代理拨号；
  2. **整体建连耗时**：取决于用户海外代理及目标 Relay 的实际网络 RTT，不作脱离网络环境的绝对 2 秒建连承诺。

### 4.6 网络偏好缓存粒度与失效条件

- 缓存键：`networkFingerprint + ':' + hostId`（其中 `networkFingerprint` 基于当前默认网络 `netHandle.netId` 及承载类型 `WIFI / CELLULAR` 生成，避免把蜂窝网结论错用到家庭 Wi-Fi，或把公司 Wi-Fi 错用到家庭 Wi-Fi）；
- 通过 `connection.createNetConnection()` 监听 `netAvailable` / `netCapabilitiesChange` / `netLost`：发生网络切换时**立即清空缓存**；
- 缓存有效期：`30 分钟`；
- 用户修改、关闭或清除代理配置时**立即清空缓存**；
- 命中「当前网络下代理优先」缓存时：下一次重连直接跳过 `1500 ms` 直连等待，立即启动代理通道（局域网直连仍保持 0ms 并行探测，确保回到局域网时仍能切回局域网）。

### 4.7 ArkWeb 代理策略（单独定义，不与智能分流冲突）

由于 `webview.ProxyController.applyProxyOverride` 是**进程内所有 `Web` 组件共享**且**异步回调生效**，与 RPC 的单连接分流模型不同，明确如下规则：
- **`always-relay` 模式**：应用启动及保存配置时调用 `applyProxyOverride`，注入自定义代理与 4.2 全量私网/虚拟本地域名 bypass 规则；
- **`smart` 模式**：默认**不**提前覆盖 ArkWeb 全局代理（保持系统默认直连，遵守“优先直连”承诺）；仅当当前网络已被确认为「Relay 直连不通且代理生效」时，按需同步开启 ArkWeb 代理覆盖（并在切网或恢复直连时调用 `removeProxyOverride` 撤销）；
- **加载等待**：每次调用 `applyProxyOverride` / `removeProxyOverride` 均在回调触发后更新内部就绪标记，避免首次打开 WebView 出现竞态；
- **Phase 5 兼容边界与强制代理降级规则**：ArkWeb 保持 **P1** 优先级（优先保障核心 RPC 与聊天图片链路）。若最终某类代理（如带账密代理）暂不支持 ArkWeb，按以下策略执行，确保符合用户预期：
  - **自定义代理关闭**：保持系统默认行为；
  - **智能分流**：允许按系统默认方式加载，并在设置页注明兼容性说明；
  - **公网与中继始终走代理**：**阻止未经代理的公网资源加载**，展示明确提示（本地虚拟资源继续正常加载）。

### 4.8 代理配置变更与现有连接生命周期

现有 `HostSessionManager.ets:570` 在 `ensureConnected()` 中会直接复用已建立的 `this.activeRpc`。为避免用户修改或关闭代理后流量仍沿用旧隧道，规定配置变更回调 `HostSessionManager.onProxyConfigChanged(prev, next)` 的精确行为：

| 配置变更操作 | 对现有活跃连接 / 正在拨号任务的处理 | 对桥接、凭据与缓存的处理 |
| --- | --- | --- |
| 开启智能代理，当前处于局域网直连（`activePath !== 'relay'` 且私有地址） | **保持连接不断开** | 清空网络偏好缓存 |
| 修改代理协议 / 地址 / 端口 / 账密，且当前连接 `viaProxy === true` | **立即断开旧连接并按新配置重连** | 停止旧 `LocalProxyBridge`、更新 `AssetStore` 密码、清空缓存、递增 `generation` 取消旧拨号 |
| 关闭自定义代理，且当前连接 `viaProxy === true` | **立即断开旧代理连接**，按系统默认网络重连 | 停止 `LocalProxyBridge`、撤销 ArkWeb 代理覆盖、清空缓存 |
| 切换为「公网与中继始终走代理」，且当前为公网直连（`viaProxy === false` 且非私网） | **断开现有公网直连，切经代理重连** | 清空缓存，同步 ArkWeb 代理覆盖 |
| 清除代理配置 | 若当前 `viaProxy === true` 则断开并按系统默认重连 | 停止 `LocalProxyBridge`、**删除 Preferences 与 `AssetStore` 密码**、撤销 ArkWeb 覆盖、清空缓存 |
| 修改配置时存在正在进行的拨号（`inFlightPromise` / 竞速中，含 `HostSessionManager`、`PairPage`、`HostWebShellPage` 各自持有的 RPC 实例） | **保存正在拨号的 RPC 实例引用，主动调用 `disconnect()` 取消旧连接及所有竞速任务**、清空 `inFlightPromise`、递增 `connectionGeneration`，最后再按新配置重新拨号 | 立即释放旧桥接租约白名单与旧临时隧道 |

---

## 5. 数据模型与安全设计

### 5.1 传输安全边界（明确区分保护范围）

| 数据 / 流量类型 | 是否受 Orca E2EE v2 保护 | 实际保护机制与暴露面说明 |
| --- | --- | --- |
| 聊天消息、终端输入输出、RPC 文件传输、WebBundle | ✅ 是 | 端到端加密（X25519 + XSalsa20-Poly1305）+ 主机公钥固定，代理不可读、不可篡改 |
| Relay 外层 `relay-auth` 凭据 | ❌ 否（在 E2EE 握手前） | 依赖外层 `wss://` TLS 保护；**要求经公网代理连接的 Relay 必须使用 `wss://`**（拒绝明文 `ws://` Relay 经公网代理传输） |
| 外链 HTTPS 图片 / 外链 HTTPS 页面资源 | ❌ 否（非 Orca 协议） | 由目标站点的 HTTPS TLS 保护，代理仅可见目标域名、端口与流量大小/时序 |
| 外链明文 HTTP 图片 | ❌ 否 | 代理可见明文内容与请求头 |
| 代理服务器用户名与密码 | ❌ 否 | **明文代理认证风险**：普通 HTTP Basic（RFC 7617）与 SOCKS5 账密认证（RFC 1929）在设备到代理之间不加密；仅 HTTPS 代理在设备到代理段具备 TLS 加密 |
| 目标域名、端口、连接时间与流量特征 | ❌ 否 | 代理服务器可见 |

### 5.2 配置与凭据分离存储

普通配置保存在 `HostStore.ets`（Preferences，键名 `network_proxy_v1`），**不包含密码**：

```ts
export type ProxyProtocol = 'http' | 'https' | 'socks5';
export type ProxyRoutingMode = 'smart' | 'always-relay';

export interface NetworkProxyConfig {
  enabled: boolean;
  protocol: ProxyProtocol;
  host: string;
  port: number;
  username: string;
  hasPassword: boolean;          // 仅标记是否配置了密码，真实密码不写入 Preferences
  routingMode: ProxyRoutingMode;
  bypassHosts: string[];         // 预留自定义直连排除名单
}
```

敏感凭据存储策略（新增 `ProxyCredentialStore.ets`）：
- 使用 HarmonyOS **`@kit.AssetStoreKit` (`asset`)** 持久化代理密码（按固定 alias 存储，`ACCESSIBILITY_DEVICE_FIRST_UNLOCKED` 以支持后台保活重连）；
- 若极少数环境不支持 `AssetStoreKit`，通过 `@kit.UniversalKeystoreKit`（HUKS）密钥加密后再落盘，**绝不以明文写入 Preferences**；
- 清除代理配置或清空密码字段时，**同步删除 `AssetStore` 中的关联凭据**；
- **配置与凭据的事务一致性**：
  - `NetworkProxyConfig` 增加 `credentialVersion`（或按版本化 alias 写入 `AssetStore`）：先写新凭据 → 再提交 Preferences（带新 `credentialVersion`）→ 提交成功后再删旧版本凭据；若任一步失败则回滚，绝不出现「新代理地址 + 旧代理密码」错配；
  - **更换代理服务器地址（`host` / `port` 变化）时**：若用户未重新输入密码，**默认清空旧密码并提示重新填写**，防止误将旧代理的密码发往新服务器；
- 日志规范：`hilog`、连接日志及错误上报中**严禁打印**代理密码、`Proxy-Authorization` 请求头或含账密的完整代理 URI。

### 5.3 快捷粘贴解析与校验
- 支持粘贴：`http://host:port`、`https://host:port`、`socks5://user:pass@host:port`、`socks5h://user:pass@host:port`（归一化为 `socks5`）、`host:port`、`[ipv6]:port`；
- 校验规则：`host` 非空且无空白/控制字符；`port` 为 `1 ~ 65535` 整数；用户名与密码必须同时填写或同时留空；
- **风险提示**：当用户选择了 `HTTP` 或 `SOCKS5` 且填写了用户名密码时，在身份验证区域下方展示一行温和的安全提示：`HTTP / SOCKS5 代理的账号密码在传输中不加密，建议优先使用 HTTPS 代理或可信网络`。

### 5.4 结构化错误分类（`ProxyErrorCode`）

统一区分以下 6 类错误，供连接层、测试层与 UI 层共用：
1. `proxy_unreachable`：无法连接到代理服务器（地址/端口不通或超时）
2. `proxy_auth_failed`：代理身份验证失败（HTTP 407 / SOCKS5 auth status != 0）
3. `proxy_protocol_error`：代理协议不匹配或握手异常（如填成 HTTPS 实际为 HTTP）
4. `target_unreachable_via_proxy`：代理已连通，但目标中继/服务器不可达或超时
5. `credential_rejected`：目标中继或主机明确拒绝业务凭据（需重新配对，不归咎于代理）
6. `direct_network_unreachable`：未启用代理时直连与中继均超时/不可达

---

## 6. UI 与交互设计（供 Phase 1 原型审核）

视觉沿用 `prototype/horca/DESIGN.md`（浅色/深色、320px ~ 430px 宽度、石墨黑/雾白激活色与玻璃分组卡片）。

### 6.1 入口与失败闭环引导
1. **设置页主入口**：「设置 → 通用 → 网络代理」
   - 摘要文案：`未开启` / `智能 · SOCKS5` / `始终走代理 · HTTPS`（绝不展示账号密码）。
2. **未开启代理时的失败引导**：
   - 在 `PairPage` 配对失败与 `NativeChatPage` 连接失败/离线卡中，若当前未开启代理且错误为 `direct_network_unreachable`，显示轻按钮 **「无法连接？配置网络代理」**。
3. **已开启代理但代理失效时的引导**：
   - 在配对/连接失败提示中，根据 `ProxyErrorCode` 精确告知原因：
     - `proxy_unreachable` →「无法连接到代理服务器，请检查地址与端口」
     - `proxy_auth_failed` →「代理用户名或密码错误，请检查凭据」
     - `target_unreachable_via_proxy` →「代理已连通，但中继服务器仍不可达」
   - 提供快捷操作：**「检查代理设置」** 与 **「重新测试」**。
   - 若在 `smart` 模式下代理异常但当前网络已恢复直连，连接保持正常，仅在代理设置页内展示最近一次代理健康状态提示（如「上次代理探测异常，当前已自动直连」）。

### 6.2 配对失败跳去设置代理后的恢复机制

针对当前 `PairPage.ets:352` 会清空 `codeInput` 且失败后会 `closePairingConnection()` 的实现，设计临时配对上下文管理：
- 进入 `PairPage` 扫码或手动配对时，在组件内存态保留 `pendingOffer: PairingOffer | null` 与 `pendingEndpoint: string`（**仅存内存，不写磁盘**）；
- 从配对失败引导点击「配置网络代理」/「检查代理设置」跳往 `ProxySettingsPage` 时，保留该临时上下文，不清空；
- 从 `ProxySettingsPage` 保存返回 `PairPage` 时：
  1. 检查 `pendingOffer.relay?.inviteExpiresAt` 是否已过期（预留 5 秒安全余量）；
  2. **未过期**：自动用新代理配置重新发起一次配对连接；
  3. **已过期**（或重试时服务端返回 `credential_rejected`）：明确提示「新代理配置已保存，但当前配对码已过期，请重新扫码」，直接给出「重新扫码」主按钮；
- 用户主动返回首页或配对成功后，立即释放内存中的 `pendingOffer`。

### 6.3 「网络代理」配置页与分层测试反馈
1. **总开关卡片**：`启用自定义代理`（Switch），副标题说明局域网始终直连。
2. **代理服务器分组**：
   - 协议分段选择：`HTTP` | `HTTPS` | `SOCKS5`
   - 服务器地址（支持粘贴完整代理 URI 自动拆解）+ 端口
   - 身份验证（选填）：用户名、密码（`InputType.Password`）；`HTTP`/`SOCKS5` 填账密时显示明文认证安全提示
3. **分流策略分组**：
   - `智能分流（推荐）`：局域网始终直连，中继与公网优先直连、不通时自动走代理
   - `公网与中继始终走代理`：局域网始终直连，中继与公网直接经代理连接（代理不可用时不静默回退公网直连）
4. **分层「测试连接」结果卡片**：
   不以单一“成功/失败”笼统带过，逐项展示探测步骤与耗时：
   ```text
   网络代理测试
   ✓ 代理服务器连接成功
   ✓ 身份验证成功（或：无需身份验证）
   ✓ 中继 WebSocket 连接成功（有已配对主机时直接探测 Relay 通道；无主机时标注「基础公网隧道连通」）
   连接耗时 186 ms
   提示：实际电脑在线与配对状态需在连接主机后确认
   ```
5. **底部操作**：`测试连接`（次按钮）、`保存`（主按钮）、`清除代理配置`（仅已有配置时显示，二次确认后同时清除 Preferences 与 AssetStore 密码）。

### 6.4 原型必须覆盖的状态清单
| 类别 | 审核状态 |
| --- | --- |
| 基础配置 | 默认关闭态、开启并自动解析粘贴链接、表单校验失败（空地址/非法端口/半填账密）、`HTTP`/`SOCKS5` 账密风险提示 |
| 连通性测试 | 测试中（禁用重复提交）、分层全部成功（含 Relay 实测与无主机基础探测两种文案）、代理不可达、账密错误、代理可达但中继不可达 |
| 失败引导与恢复 | 未开代理连接失败引导、已开代理失败（不可达/鉴权失败/中继不可达）引导、配对失败跳转设置后自动恢复、配对码已过期提示重扫、当前网络恢复直连提示 |
| 配置管理 | 设置页摘要更新、关闭开关保留配置、清除代理配置二次确认 |

---

## 7. 分阶段实施路线（技术预研前置）

遵循 `AGENTS.md` 规范，同时将高风险技术验证前置到 **Phase 0**：

| 阶段 | 优先级 | 核心工作内容 | 产出与准出标准 |
| --- | --- | --- | --- |
| **Phase 0：技术预研（PoC）** | P0（已完成） | 模拟器完成 13 项技术验证（T1A~T7），核实原生 `webSocket` 不支持 HTTP 代理账密、`TLSSocket` 缓冲区归一化、本地桥接 SOCKS5/HTTPS（TLS-in-TLS）、`usingSocks5Proxy` 及 `AssetStoreKit` | ✅ **已完成**（结果按 PASS/OBSERVED/UNSUPPORTED 归类，见 3.1 & 3.2） |
| **Phase 0.5：稳定性与边界补测** | P0（生产桥接落地前完成） | 补齐 9 项针对性验证：**P0**：T8 经桥接错误代理密码错误分类、T9 代理黑洞握手超时、T10 慢接收端大文件背压内存峰值、T11 连续建连/断开 100 次资源释放、T12 HTTPS 代理/目标证书错误、T13 拒绝未登记目标与私网目标；**P1**：T14 明文 HTTP 图片与公网 `ws://` 经桥接、T15 ArkWeb 真实加载公网/私网页面、T16 IPv6 代理与 IPv6 目标 | 全部 P0 用例明确断言通过（含 `T7` 显式断言 `24000002`）后再合入生产桥接 |
| **Phase 1：交互原型与审核** | P0（下一步） | 更新 `prototype/`（设置页入口、代理配置页、分层测试卡片、未开/已开代理失败引导、配对返回与过期态）与 `prototype/README.md`，覆盖深浅色及 320/390px 宽度 | 提交需求方审核并获得通过结论 |
| **Phase 2：配置、安全存储与路由核心** | P0 | 实现 `ProxyConfig.ets`（含 URI 解析与校验）、`ProxyCredentialStore.ets`（`AssetStoreKit`）、`ProxyRoutingPolicy.ets`（私网/MagicDNS/公网直连主机/网络指纹缓存）、`ProxyError.ets`、更新 `HostStore.ets` | 单元测试覆盖全部解析、私网匹配、缓存失效、错误分类与密码擦除逻辑 |
| **Phase 3：RPC 代理传输与配对改造** | P0 | 按 Phase 0 结论实现代理传输层、`ProxyTester.ets`、改造 `OrcaRpcClient.ets`（保留 `activePath` + 新增 `viaProxy`/`proxyProtocol`、首次配对单发 `relay-auth`、正常重连策略）、改造 `SettingsPage.ets` / `ProxySettingsPage.ets` / `PairPage.ets` / `NativeChatPage.ets` | 核心需求闭环：Cloud Relay 稳定走用户代理，局域网永远直连，E2EE 与首次扫码配对回归通过 |
| **Phase 4：统一外链图片下载与缓存** | P1 | 改造 `ImagePreviewCache.ets` 与 `MarkdownView.ets`，外链图片统一经受控下载走代理路由落盘为 `file://...` 供展示与相册保存共用 | 聊天图片展示与相册保存使用同一套代理策略，外链图片在受限网络下可正常显示 |
| **Phase 5：ArkWeb 代理适配** | P1 | 在 `EntryAbility.ets` 与代理保存/切网回调中接入 `webview.ProxyController.applyProxyOverride` / `removeProxyOverride`，遵守 `smart` 与 `always-relay` 语义及回调等待 | 内嵌 WebView 外链资源代理表现与文档一致，虚拟本地域名与私网不受影响 |
| **Phase 6：真机稳定性与合规验收** | P0 | 真机弱网、Wi-Fi/5G 切换、后台保活、长连接稳定性、凭据安全（无明文日志/卸载清理）与华为应用市场合规自查 | DevEco 签名构建通过，真机验收记录归档至 `prototype/README.md` |
