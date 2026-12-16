<p align="center">
  <img src="prototype/horca/mark-1024.png" width="96" height="96" alt="HOrca 虎鲸图标">
</p>

<h1 align="center">HOrca</h1>

<p align="center">
  在 HarmonyOS 手机上继续电脑端的 Orca 开发会话
</p>

<p align="center">
  <a href="#配对电脑">配对电脑</a> ·
  <a href="#从源码运行">从源码运行</a> ·
  <a href="#源码导览">源码导览</a> ·
  <a href="prototype/README.md">交互原型</a>
</p>

<p align="center">
  <a href="appgallery/phone/01-welcome.png"><img src="appgallery/phone/01-welcome.png" width="24%" alt="HOrca 浅色新会话欢迎页"></a>
  <a href="appgallery/phone/02-drawer.png"><img src="appgallery/phone/02-drawer.png" width="24%" alt="按最近会话和项目分组浏览任务"></a>
  <a href="appgallery/phone/03-chat.png"><img src="appgallery/phone/03-chat.png" width="24%" alt="深色会话中的图片和文件附件"></a>
  <a href="appgallery/phone/04-pair.png"><img src="appgallery/phone/04-pair.png" width="24%" alt="扫码或输入配对码连接电脑"></a>
</p>

<p align="center"><sub>界面预览使用示例数据，点击图片可查看大图。</sub></p>

HOrca 是为 HarmonyOS 手机独立开发的第三方 [Orca](https://github.com/stablyai/orca) 客户端，未获 Orca 官方授权。开发任务在你配对的电脑上运行，手机用来查看进度、补充指令和确认操作。

- **继续会话**　从最近记录或项目分组找到上次的对话，也可以切换主机、新建会话。
- **查看结果**　阅读 Markdown 和代码，放大图片，打开会话中的文件附件。
- **跟进任务**　开启任务提醒，在任务完成或需要确认时收到通知。

## 配对电脑

先在电脑上运行 Orca，配置好要使用的开发助手，并保持电脑在线。如果手机上还没有 HOrca，可以先[从源码运行](#从源码运行)。

1. 在电脑端 Orca 打开 **Settings → Mobile**，显示配对二维码。
2. 在手机上打开 HOrca，选择 **配对主机 → 扫码配对**。
3. 核对电脑名称，点击 **确认并连接**。连接成功后，从侧边栏打开已有会话，或选择 **新建会话**。

**无法扫码时**，在手机或模拟器上选择 **输入配对码**，填入电脑端显示的配对码或粘贴配对链接，再点击 **连接主机**。

> 配对码和链接包含连接凭据，请勿公开分享。消息和附件会发往配对电脑，连接可能经过第三方中继。电脑端使用的模型服务由你在 Orca 中配置。

## 从源码运行

用 DevEco Studio 打开仓库根目录。项目采用 ArkTS 和 ArkUI，面向 HarmonyOS 手机。[工程配置](build-profile.json5)中的兼容 SDK 为 `26.0.0`，目标 SDK 为 `26.0.1`。

1. 在 DevEco Studio 中配置调试签名。当前包名为 `com.yegeng.horca`。
2. 连接已开启 USB 调试的手机，或在 **Tools → Device Manager** 中启动手机模拟器。
3. 选择目标设备并点击 **Run**，安装后按上面的步骤配对。

如果终端已能运行 `hvigorw`，也可以在仓库根目录构建。

```sh
# 调试版 HAP
hvigorw assembleHap -p product=default -p buildMode=debug

# 发布版 APP
hvigorw assembleApp -p product=default -p buildMode=release
```

仓库不包含签名材料。未签名的构建产物不能直接安装或提交应用市场。

<details>
<summary>模拟器连接不上电脑？</summary>

在「输入配对码」页面展开「自定义连接地址」，填写模拟器可访问的 WebSocket 地址，例如 `ws://192.168.1.10:6768`。请替换为电脑实际监听的地址和端口。模拟器里的 `127.0.0.1` 指向模拟器自身。如果服务只监听电脑的回环地址，仅修改手机端地址无法建立直连。

</details>

## 源码导览

| 模块 | 入口 | 职责 |
| --- | --- | --- |
| 原生会话 | [NativeChatPage](entry/src/main/ets/pages/NativeChatPage.ets) · [FilePreviewPage](entry/src/main/ets/pages/FilePreviewPage.ets) | 会话列表、消息交互与附件预览 |
| 主机配对 | [PairPage](entry/src/main/ets/pages/PairPage.ets) · [PairingParser](entry/src/main/ets/transport/pairing/PairingParser.ets) | 扫码、手动输入与 `orca://pair` 链接解析 |
| 连接与加密 | [OrcaRpcClient](entry/src/main/ets/transport/rpc/OrcaRpcClient.ets) · [E2EEv2Session](entry/src/main/ets/transport/crypto/E2EEv2Session.ets) | 主机直连与中继、设备认证、Orca E2EE v2 加密会话 |
| 网页工作区 | [WebBundleManager](entry/src/main/ets/transport/web_bundle/WebBundleManager.ets) · [MobileWebShellBridge](entry/src/main/ets/bridge/MobileWebShellBridge.ets) | 从电脑拉取、校验与缓存网页资源，连接 ArkWeb 和原生能力 |
| 设置与通知 | [SettingsPage](entry/src/main/ets/pages/SettingsPage.ets) · [LocalNotificationService](entry/src/main/ets/services/LocalNotificationService.ets) | 外观、缓存管理、任务提醒和后台监听 |

## 参与开发

在本地浏览器打开 [`prototype/index.html`](prototype/index.html) 即可体验示例会话和模拟配对，无需连接电脑端 Orca。修改界面或交互前，先更新原型，审核通过后再实现 ArkTS 页面。

[原型使用说明](prototype/README.md) · [视觉规范与真机记录](prototype/horca/DESIGN.md) · [协作流程](AGENTS.md) · [应用市场准备清单](appgallery/README.md)
