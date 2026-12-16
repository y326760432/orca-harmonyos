# HOrca

HOrca 是为 HarmonyOS 独立开发的第三方 Orca 客户端，未获 Orca 官方授权。使用 ArkTS 原生页面和 ArkWeb 工作区，与用户配对的电脑通信。

[应用市场准备清单](appgallery/README.md) · [商店素材预览](appgallery/preview.html) · [隐私与协议审核原型](prototype/index.html?view=privacy)

## UI 原型与审核

在浏览器打开 [静态交互原型](prototype/index.html)，或参考 [原型审核入口与操作说明](prototype/README.md)。涉及 UI 或交互的改动，先更新原型并审核，审核通过后再实现 ArkTS。详见 [仓库协作规则](AGENTS.md)。

## 已实现的核心能力

- **配对与深链 (`orca://pair`)**：支持华为 Scan Kit 扫码（真机）、剪贴板一键粘贴、自定义 Endpoint（模拟器联调）、Ed25519 设备密钥注册（`pairing.registerDeviceKey`）与 Ticket 交换降级（`pairing.exchangeTicket`）。
- **端到端加密传输（Orca E2EE v2）**：完整实现 `e2ee_hello` / `e2ee_ready` / Transcript SHA-256 / HKDF-SHA256 密钥派生 / 单调 64-bit Counter / XSalsa20-Poly1305 加解密 / `0x7a` Gzip 压缩帧解压。
- **官方 Mobile Web Shell (`h/[hostId]`)**：支持 `mobileWeb.bundle.manifest` 校验 `buildId`、`mobileWeb.bundle.range`（含 gzip）与 `mobileWeb.bundle.chunk` 并发拉取、SHA-256 校验与沙箱持久化缓存；通过 `ArkWeb` 私有源拦截 + CSP 沙箱 + `window.orcaBridge` JS Bridge 与桌面端 `orcad` 实时交互。
- **原生外层页面**：主机列表（[Index.ets](entry/src/main/ets/pages/Index.ets)）、配对与实时握手日志（[PairPage.ets](entry/src/main/ets/pages/PairPage.ets)）、主机工作区容器（[HostWebShellPage.ets](entry/src/main/ets/pages/HostWebShellPage.ets)）、设置与缓存管理（[SettingsPage.ets](entry/src/main/ets/pages/SettingsPage.ets)）。

## 快速联调指南

### 1. 模拟器联调（先跑通）

1. 用 **DevEco Studio** 打开本项目目录。
2. 在菜单栏打开 **Tools → Device Manager**，下载并创建一个 HarmonyOS Phone 模拟器并启动。
3. 在 **File → Project Structure → Project → Signing Configs** 勾选 **Automatically generate signature**（自动生成调试签名）。
4. 点击顶部绿色 **Run (▶)** 将应用安装到模拟器。
5. 在 Mac 桌面端 Orca 中打开 **Settings → Mobile**，复制配对码或 `orca://pair?code=...` 链接。
6. 在模拟器 Orca 中点击 **+ 配对**，粘贴配对码；如果桌面端监听的是 `127.0.0.1:6768`，可在「自定义 Endpoint」填写宿主机局域网 IP（如 `ws://192.168.3.29:6768`）或模拟器宿主机地址，点击 **连接并配对** 即可进入完整工作区。

### 2. 真机联调（华为手机）

1. 手机开启开发者选项与 USB 调试，连上 Mac 后确认 `hdc list targets` 显示设备。
2. 手机与 Mac 连在同一局域网（或 Tailscale）。
3. 在 DevEco Studio 选择真机点击 **Run** 安装。
4. 打开手机上的 Orca，点击 **+ 配对 → 扫码配对 (真机)**，直接扫桌面端 Orca 的二维码即可自动完成 E2EE v2 握手与密钥绑定。

### 命令行构建

```bash
hvigorw assembleHap --no-daemon
```
