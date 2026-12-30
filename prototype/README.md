# HOrca · HarmonyOS 静态交互原型

**已审核 · 视频预览（本地主机视频播放与保存）**　[三屏对照](index.html?view=video-preview) · [会话入口](horca.html?theme=dark&videoReview=demo#chat/mac/codex) · [视频播放页](horca.html?theme=dark&videoReview=demo#preview/mac/codex/videoMain) · [审核步骤](#视频预览)

**已审核 · 模型与思考强度选择**　[三屏对照](index.html?view=models) · [支持思考强度](horca.html?theme=light&start=models&modelReview=codex#chat/mac/codex) · [新建会话选思考](horca.html?theme=light&start=create&newModel=deepseek-v4-pro#chat/mac/codex) · [审核步骤](#模型与思考强度选择)

**已审核 · 代码预览默认横滚**　[三屏对照](index.html?view=code-preview) · [默认横滚（浅色）](horca.html?theme=light#preview/mac/codex/code) · [默认横滚（深色）](horca.html?theme=dark#preview/mac/codex/code) · [审核步骤](#代码预览默认横滚)

**已审核 · 网络代理（1.0.2，含收尾关闭保留配置与读取保护）**　[收尾三屏对照](index.html?view=proxy-release) · [完整代理三屏](index.html?view=proxy) · [审核步骤](#网络代理)

**已审核 · 聊天任务链接**　[交互原型](item-link.html) · [审核步骤](#聊天任务链接)

**待审核 · Bots 标题栏 v3**　[三屏对照](index.html?view=bots) · [审核步骤](#bots)

**通知跳转回归预览**　[三屏对照](index.html?view=notification) · [检查步骤](#通知跳转)

**已审核 · 扫码配对后直达新会话**　[三屏对照](index.html?view=pair) · [审核步骤](#扫码配对后直达新会话)

**已审核 · 平铺模型列表**　[三屏对照](index.html?view=models) · [审核步骤](#平铺模型列表)

**待审核 · 上架前的隐私与协议**　[三屏对照](index.html?view=privacy) · [首次使用](first-run.html?start=privacy) · [设置与撤回](horca.html?theme=light#settings) · [审核步骤](horca/DESIGN.md#隐私与协议待审核) · [应用市场预览](../appgallery/preview.html)

**已审核 · 隐藏与恢复**　[三屏对照](index.html?view=hidden) · [从抽屉开始](horca.html?theme=light&start=drawer&hidden=demo#chat/mac/chinese-greeting) · [审核步骤](#隐藏与恢复)

**视觉与交互已通过审核 · 品牌与启动**　[三屏对照](index.html?view=brand) · [从启动页体验](first-run.html) · [浅色图](horca/brand-light.png) · [深色图](horca/brand-dark.png) · [审核步骤](horca/DESIGN.md#品牌与启动视觉与交互已审核通过)

**石墨黑版已通过审核**　打开 [HOrca 设计预览](index.html)，在同一屏对照空会话、配对主机和设置。顶部切换页面分组和深浅色，刷新图标重置当前分组的预览。窄屏可横滑，点每张图下的名称可单独打开。预览工具栏仅用于本次审核。

[浅色总览](horca/preview-light.png) · [深色总览](horca/preview-dark.png) · [单屏入口](horca.html?start=welcome) · [设计规范、审核步骤与鸿蒙可行性](horca/DESIGN.md)

原型中的配对、通知、账号和会话均使用示例数据。`ORCA-DEMO` 仅用于浏览器中的模拟配对。原生版本的实测范围见[真机对照记录](horca/DESIGN.md#真机对照记录)。

## 视频预览

打开[视频预览三屏对照](index.html?view=video-preview)（顶部可切换浅色/深色），对照会话视频入口、视频播放页与缓冲/失败状态。支持桌面主机工作区内及跨目录已授权绝对路径的常见视频格式（`.mp4`、`.mov`、`.m4v`、`.webm`、`.mkv`、`.3gp`、`.avi`），通过分段读取缓存到本机并支持应用内播放、倍速、进度拖动、横屏全屏、保存到相册及保存为本地文件。

| 状态 | 审核入口与步骤 |
| --- | --- |
| 会话视频入口（行内链接 + 独立卡片） | 打开[会话视频入口（深色）](horca.html?theme=dark&videoReview=demo#chat/mac/codex)或[浅色](horca.html?theme=light&videoReview=demo#chat/mac/codex)，核对列表中的行内视频链接（如 `美元指数_5分钟科普_横屏16比9_v01.mp4`、`第1章_开场与定义_00-43_横屏_v01.mp4`）与独立视频卡片（靛紫色播放图标、格式/大小/时长信息、右侧 `…` 快捷操作按钮）。点链接或卡片进入播放页；点卡片右侧 `…` 直接打开「视频操作」弹层。 |
| 正常播放与控制（首次缓冲 + 二次秒开） | 从会话点开主成片（或直接打开[视频播放页](horca.html?theme=dark&videoReview=demo#preview/mac/codex/videoMain)），核对首次分段缓冲进度条后自动进入暗色剧场播放界面；核对点击画面隐藏/显示浮层顶栏与底栏、播放/暂停、拖动进度条跳转时间、静音切换、倍速循环（`0.75x / 1.0x / 1.25x / 1.5x / 2.0x`）及「横屏 / 竖屏」切换；返回会话再次点开同一视频，核对命中本地缓存直接播放。 |
| 保存到相册 / 保存为本地文件 / 系统预览 | 在视频播放页点右上角 `…`，核对底部弹层按应用浅/深色主题展示视频信息与三项操作：「保存到相册」（显示保存中加载态与成功提示）、「保存为本地文件」（打开保存位置选择器）、「使用系统预览」。 |
| 加载/缓冲中 | 打开[加载中态](horca.html?theme=dark&videoReview=loading#preview/mac/codex/videoMain)，核对居中毛玻璃进度卡、百分比与已读取大小（`12.6 MB / 30.0 MB · 42%`）及「取消」返回入口。 |
| 空态（0 字节视频） | 打开[空视频文件](horca.html?theme=dark&videoReview=empty#preview/mac/codex/videoEmpty)，核对提示「视频文件为空」与「返回」按钮，且不显示右上角操作按钮。 |
| 读取失败与重试 | 打开[读取失败](horca.html?theme=dark&videoReview=error#preview/mac/codex/videoMain)，核对显示「无法读取视频」、中断说明及「重试」「复制路径」按钮；点击「重试」核对进入缓冲进度并恢复正常播放。 |
| 文件不存在 | 打开[文件不存在](horca.html?theme=dark&videoReview=missing#preview/mac/codex/videoMain)，核对显示「找不到视频文件」及「重试」「复制路径」按钮。 |
| 格式/编码不支持降级 | 打开[编码不支持降级](horca.html?theme=dark&videoReview=unsupported#preview/mac/codex/videoUnsupported)，核对已缓存原文件时提示「暂不支持应用内播放此视频」，提供「使用系统预览」「保存为本地文件」及右上角 `…` 入口。 |
| 保存失败重试 | 打开[保存失败态](horca.html?theme=light&videoReview=save-error#preview/mac/codex/videoMain)，点右上角 `…` 分别测试「保存到相册」与「保存为本地文件」，核对首次保存给出明确失败反馈且保留重试入口，再次点击恢复成功。 |

### ArkTS 交付验证

- 需求方已审核通过[视频预览三屏原型](index.html?view=video-preview)及全状态审核截图（会话行内链接与独立视频卡片、暗色剧场播放页、进度拖动/倍速/静音/横屏切换、分段缓冲进度卡、空态、读取失败重试、文件不存在、编码不支持降级及深浅色视频操作弹层）。
- 已新增 [ic_document_video.png](../entry/src/main/resources/base/media/ic_document_video.png)、[VideoTransferService.ets](../entry/src/main/ets/services/VideoTransferService.ets)、[VideoFileActions.ets](../entry/src/main/ets/components/VideoFileActions.ets)、[VideoPreviewPage.ets](../entry/src/main/ets/pages/VideoPreviewPage.ets)，并更新 [FilePreviewService.ets](../entry/src/main/ets/services/FilePreviewService.ets)、[DocumentFormatIcon.ets](../entry/src/main/ets/components/DocumentFormatIcon.ets)、[MarkdownView.ets](../entry/src/main/ets/components/MarkdownView.ets)、[NativeChatPage.ets](../entry/src/main/ets/pages/NativeChatPage.ets)、[FilePreviewPage.ets](../entry/src/main/ets/pages/FilePreviewPage.ets) 与 [main_pages.json](../entry/src/main/resources/base/profile/main_pages.json)。
- DevEco Studio（HarmonyOS SDK 26.0.1）`hvigorw assembleHap` 零错误构建通过，并在临时构建副本中沿用原调试签名（指纹 `C39C53CC...`）签名打包为 `1.0.2`（`1000002`），已通过 `hdc` 覆盖安装至真机 `8BBUT26A29050040` 并成功拉起前台（保留原有配对与偏好设置），仓库内未改动签名配置。已核实桌面端主机对跨工作区绝对路径大视频的分段读取协议（`files.resolveTerminalPath` → `files.statTerminalArtifact` → `files.readTerminalArtifactChunk`）；真机点开视频播放、进度拖动、倍速、横屏及保存到相册/本地文件可直接在手机实测。

## 模型与思考强度选择

打开[模型与思考三屏对照](index.html?view=models)（顶部可切换浅色/深色），对照支持思考强度的模型弹层、不支持思考强度的极简弹层与新建会话预选思考强度三种形态。

| 状态 | 审核入口与步骤 |
| --- | --- |
| 支持思考强度（正常态） | 打开[Codex 模型（浅色）](horca.html?theme=light&start=models&modelReview=codex#chat/mac/codex)（或[深色](horca.html?theme=dark&start=models&modelReview=codex#chat/mac/codex)），核对标题统一为「模型」、无右上角取消/关闭按钮；顶部为紧凑的鸿蒙风玻璃卡片包裹的 **`20vp InSet` 内嵌胶囊渐变进度条**（天青 → 鸿蒙蓝 → 靛蓝流体渐变、白色内嵌圆珠、轨内微刻度点、右侧紧凑档位微光徽章，无多余提示文案），下方英文档位刻度（`Low / Medium / High / XHigh`，优先透传桌面端原始标签）铺满整行，整体高度克制不挤占模型列表；模型列表每行之间有清晰分割线。拖动进度条或点下方刻度均实时响应（真机触发鸿蒙线性马达刻度震感），松手/点击后立即生效并自动收起弹层；切支持思考的模型留在弹层内刷新刻度，切不支持思考的模型直接收起并隐藏强度后缀。 |
| 不支持思考强度（自动隐藏） | 打开[DSH 模型列表](horca.html?theme=light&start=models&modelReview=dsh#chat/mac/codex)，核对标题为「模型」，不显示思考强度区域，点选模型后直接关闭弹层。 |
| 新建会话联动 | 打开[新建会话（预选思考模型）](horca.html?theme=light&start=create&newModel=deepseek-v4-pro#chat/mac/codex)，核对「模型」下方出现「思考强度」一行；点入可选择 `Low / Medium / High` 并返回显示所选档位；切换模型为不支持思考的 `DeepSeek-V4.1-Flash`，核对「思考强度」行自动隐藏；选回 `DeepSeek-V4-Pro` 并点「开始会话」，核对进入草稿页底部胶囊保留所选模型与思考强度。 |
| 加载中 | 打开[加载中](horca.html?start=models&modelReview=codex&scenario=model-loading#chat/mac/codex)，核对加载期间隐藏思考强度区，读完后自动展示思考强度与模型列表。 |
| 空列表 | 打开[空列表](horca.html?start=models&modelReview=codex&scenario=model-empty#chat/mac/codex)，核对提示使用桌面端默认配置且不显示思考强度区。 |
| 切换失败（模型 / 思考强度） | 分别打开[切换模型失败](horca.html?start=models&modelReview=codex&scenario=model-error#chat/mac/codex)与[切换思考强度失败](horca.html?start=models&modelReview=codex&scenario=effort-error#chat/mac/codex)，点选其他模型或强度档位，核对弹出失败提示、保留原选中态且弹层保持打开以便重试。 |

### ArkTS 交付验证

- 需求方已确认[模型与思考三屏原型](index.html?view=models)（统一标题「模型」、去掉右上角取消/关闭按钮、紧凑鸿蒙风 `20vp InSet` 内嵌胶囊渐变进度条 + 原生线性马达刻度震动、模型列表细分割线、选支持思考的模型留弹层、选定思考强度后自动收起、新建会话联动）。
- 已更新 [OrcaModels.ets](../entry/src/main/ets/services/OrcaModels.ets)、[OrcaNativeService.ets](../entry/src/main/ets/services/OrcaNativeService.ets) 和 [NativeChatPage.ets](../entry/src/main/ets/pages/NativeChatPage.ets)：解析 `agentSession.options` / `agentSession.modelCatalog` 的思考强度配置与选项键，提供通用 `setSessionOption` 下发，打通已有会话实时切换（切模型后自动回刷服务端权威档位）、草稿首条消息预选应用、切 Agent 透传以及新建会话「思考强度」行。
- DevEco Studio（HarmonyOS SDK 26.0.1）编译并签名打包通过（`entry-default-signed.hap`，零错误），并已通过 `hdc` 安装至真机 `VYG-AL00`（`62T0225B18049052`）完成实机交互与视觉验收。

## 代码预览默认横滚

打开[代码预览三屏对照](index.html?view=code-preview)（顶部可切换浅色/深色），对照默认横滚、手动切换行与对话内 Markdown 代码块三种场景。代码预览页默认不自动折行，横向滚动时左侧行号列保持固定；去掉页面缩放控件与双指缩放手势，信息栏保持简洁。

| 状态 | 审核入口与步骤 |
| --- | --- |
| 默认横滚与固定行号（正常态） | 打开[代码预览（浅色）](horca.html?theme=light#preview/mac/codex/code)或[深色](horca.html?theme=dark#preview/mac/codex/code)，核对默认不自动折行、右上角按钮显示「换行」、信息栏仅显示语言标签/行数与「定位 L18–L22」（无缩放控件）；横向滑动第 18–22 行超长代码，核对左侧行号列固定不随代码滚走、高亮行与行号对齐；点「定位 L18–L22」核对能平滑滚至目标行。 |
| 手动切换自动换行 | 点右上角「换行」（或打开[换行态](horca.html?theme=light&codeWrap=1#preview/mac/codex/code)），核对切换为自动折行且右上角按钮变为「横滚」；再次点击切回默认横滚。 |
| 对话内 Markdown 代码块 | 打开[会话内容](horca.html?theme=light#chat/mac/codex)，核对消息里的 ArkTS 代码块保持单行不折行且可横向滚动。 |
| 空态 | 打开[空代码文件](horca.html?theme=light#preview/mac/codex/emptyCode)，核对信息栏显示 `0 行`，正文居中显示「文件为空」。 |
| 加载态 | 打开[读取中](horca.html?theme=light&codeState=loading#preview/mac/codex/code)，核对居中加载动画与「正在读取文件内容...」，顶部仅保留返回按钮。 |
| 失败态 | 打开[读取失败](horca.html?theme=dark#preview/mac/codex/missing)，核对显示「无法打开文件预览」、错误详情以及「重试」「复制路径」按钮，点击「重试」可重新进入加载态。 |

### ArkTS 交付验证

- 需求方已确认[代码预览三屏原型](index.html?view=code-preview)（移除缩放控件与双指缩放手势，仅保留默认横滚与固定行号）。
- 已更新 [FilePreviewPage.ets](../entry/src/main/ets/pages/FilePreviewPage.ets)（默认不换行横滚、左侧行号列固定、横滚模式目标行定位、保留右上角换行切换）和 [MarkdownView.ets](../entry/src/main/ets/components/MarkdownView.ets)（对话内 Markdown 代码块逐行单行渲染 + 横向滚动）。
- DevEco Studio（HarmonyOS SDK 26.0.1）编译签名打包通过（`entry-default-signed.hap`），并已通过 `hdc` 安装至真机 `VYG-AL00`（`62T0225B18049052`）。

## 网络代理

打开[网络代理三屏对照](index.html?view=proxy)（可在顶部切换浅色/深色），或从[设置页](horca.html?theme=light&proxy=off#settings)进入「通用 → 网络代理」。支持 HTTP、HTTPS、SOCKS5 三种协议与智能分流/强制代理模式，所有状态均在浏览器内模拟。

| 状态 | 审核入口与步骤 |
| --- | --- |
| 默认关闭态 | 打开[设置入口](horca.html?theme=light&proxy=off#settings)，核对「网络代理」右侧显示「未开启」；点入[代理配置页](horca.html?theme=light&proxy=off#proxy)，核对总开关关闭、表单弱化只读，开启开关后表单恢复可编辑。 |
| 开启、协议切换与粘贴解析 | 打开[已填示例](horca.html?theme=light&proxy=demo#proxy)，点「粘贴链接示例」或直接粘贴 `socks5://user:pass@host:port`，核对自动识别协议/地址/端口/账密并弹出提示；切换 `HTTP` / `SOCKS5` 与 `HTTPS`，核对明文认证安全提示显隐；修改服务器地址，核对自动清空旧密码并提示防止误发。 |
| 表单校验失败 | 打开[校验失败态](horca.html?theme=light&proxy=validation#proxy)，点「保存」或「测试连接」，核对空地址、非法端口与半填账密的行内错误提示。 |
| 测试中 | 打开[测试中态](horca.html?theme=light&proxy=test-loading#proxy)，核对加载进度与禁用重复提交。 |
| 分层测试成功 | 打开[含中继实测](horca.html?theme=light&proxy=test-ok#proxy)与[未配对主机](horca.html?theme=dark&proxy=test-ok-nohost#proxy)，核对「代理服务器 → 身份验证 → 中继/基础隧道」三步对勾、耗时与「实际电脑在线状态需配对/连接后确认」提示。 |
| 测试失败（分原因） | 分别打开[代理不可达](horca.html?theme=light&proxy=test-unreachable#proxy)、[账密错误](horca.html?theme=dark&proxy=test-auth-error#proxy)、[代理通但中继不可达](horca.html?theme=dark&proxy=test-target-error#proxy)，核对错误停在对应步骤及错误类型。 |
| 智能分流恢复直连 | 打开[已恢复直连提示](horca.html?theme=light&proxy=direct-recovered#proxy)，核对顶部状态条提示「上次代理探测超时，当前 Wi-Fi 已恢复直连」。 |
| 清除配置 | 在[已填示例](horca.html?theme=light&proxy=demo#proxy)底部点「清除代理配置」，核对二次确认弹层；点「清除」后核对开关关闭、表单清空、设置页摘要恢复「未开启」。 |
| 关闭保留配置 | 打开[已配置](horca.html?theme=light&proxy=demo#proxy)，修改服务器地址（或填半组账密/非法地址），关掉「启用自定义代理」核对开关下方提示「关闭并保存后，将保留上次保存的配置，本次编辑不会保存。」；再打开开关核对未保存编辑仍在；再次关闭并点「保存」返回设置页，核对摘要为「未开启」，重新点入「网络代理」核对仍显示上次保存的 `sg-edge.myproxy.example`、`1080`、`koradeck` 及掩码密码（非废弃草稿）。另打开[未配置](horca.html?theme=light&proxy=off#proxy)直接以关闭状态点「保存」，核对直接返回且不产生空记录。 |
| 加载中锁定 | 打开[加载中态](horca.html?theme=light&proxy=loading#proxy)核对左上角返回可用，开关、表单、粘贴、测试、保存、清除均锁定；返回设置页再次点入「网络代理」（或直接打开[加载完成后恢复](horca.html?theme=light&proxy=loading-ready#proxy)）核对约 0.8–0.9 s 加载完成后恢复原有编辑与保存能力。 |
| 凭据读取失败 | 打开[凭据读取失败](horca.html?theme=light&proxy=cred-error#proxy)，核对顶部显示「未能读取代理密码，请返回后重试。已保存的配置未更改。」；核对表单、粘贴、测试及启用态「保存」均禁用；关掉开关核对「保存」变为可用，保存后安全关闭代理且原配置保留；保留二次确认「清除代理配置」入口；返回设置页重进核对恢复读取。 |
| 配置读取失败 | 打开[配置读取失败](horca.html?theme=dark&proxy=config-error#proxy)，核对显示「未能读取代理配置，请返回后重试。已保存的配置未更改。」且开关、表单、测试、保存、清除均禁止写入；允许左上角返回并重进恢复。 |
| 存储异常与凭据重试反馈 | 分别打开[旧凭据延迟清理](horca.html?theme=light&proxy=save-deferred-cleanup#proxy)（点「保存」核对「旧凭据将稍后重试清理」提示）、[清除写盘失败回滚](horca.html?theme=light&proxy=clear-failed#proxy)（点「清除代理配置」→「清除」，核对开关与服务器保持原生效态并显示「清除代理配置失败，当前代理配置未变更，请重试。」）、[凭据删除未完成](horca.html?theme=dark&proxy=clear-partial-cred#proxy)（首次点「清除」核对关闭代理并提示「已关闭代理配置，但安全凭据删除未完成，请重试清除。」，再次点「清除代理配置」重试成功）。 |
| 未开代理连接失败引导 | 打开[离线未配代理](horca.html?theme=light&scenario=offline&proxy=offline-unconfigured)，核对「无法连接？配置网络代理」入口；点击进入代理页开启并保存后，核对返回并恢复在线。 |
| 已开代理失效引导 | 分别打开[代理鉴权失败](horca.html?theme=dark&scenario=offline&proxy=offline-proxy-auth)、[代理不可达](horca.html?theme=light&scenario=offline&proxy=offline-proxy-unreachable)、[中继不可达](horca.html?theme=dark&scenario=offline&proxy=offline-target-error)，核对精确原因卡片及「检查代理设置」「重新测试」快捷入口。 |
| 配对失败 → 配代理 → 恢复 / 过期 | 打开[配对失败可恢复](horca.html?theme=light&scenario=empty&pairing=error&proxy=pair-recover#pair)，点「无法连接？配置网络代理」→ 粘贴示例并保存，核对返回配对页自动完成连接；打开[配对码已过期](horca.html?theme=dark&scenario=empty&pairing=error&proxy=pair-expired#pair)，同样保存返回后，核对不循环重试并提示「配对码已过期，请重新扫码」。 |

### ArkTS 交付验证

- 需求方已审核通过[网络代理三屏原型](index.html?view=proxy)、[代理收尾三屏原型](index.html?view=proxy-release)及设计方案 `docs/network-proxy-design.md`（v3）与收尾任务书 `docs/network-proxy-release-task.md`。
- DevEco Studio（HarmonyOS SDK 26.0.1）构建通过：主应用 `entry-default-unsigned.hap` 与测试包 `entry-ohosTest-unsigned.hap` 均零错误编译打包（未配置签名）。
- Phase 0.5 与收尾生产测试套件 `ProxyProductionSuite` 在 HarmonyOS 7.0.0（API 26，Mate 90 Pro 模拟器）上运行 **49 项用例全部通过（49/49 PASS，耗时 16.9 s）**：
  - 真实模拟代理网络传输与系统能力测试（U1、T7–T31、T36–T37、T41、T44、T46、T48–T49、T52–T54）：覆盖独立代理 Preferences、AssetStoreKit 真实读写删、本地桥接 HTTP/HTTPS/SOCKS5/IPv6/背压/证书校验/超时释放、关闭保留原配置与凭据（关闭期间凭据增删 0 次，重启完整恢复）、重复关闭无操作、以及加载中锁定与凭据读取失败保护。
  - 模拟依赖测试（T32–T35、T38–T40、T42–T43、T45、T47、T50–T51）：覆盖 Preferences 写盘故障回滚、AssetStore 删除失败重试、13 处崩溃/WAL 恢复、ArkWeb 过期撤销、剪贴板与清除失败测试结果失效、RFC 1928/1929 报文解析。
- 在 Mate 90 Pro 模拟器上运行实际应用逐项核对了「设置 → 网络代理」全流程：未配置态直接关闭保存返回「未开启」且不产生空配置；开启并保存带密码的 SOCKS5 代理后设置页刷新为「智能 · SOCKS5」；重进修改地址为非法链接 `https://bad:pass@` 并关闭开关，核对开关下方显示「关闭并保存后，将保留上次保存的配置，本次编辑不会保存。」、重开开关未保存草稿仍在、再次关闭并保存成功返回「未开启」、重进仍保留上次保存的 `10.0.2.2:18206` 与 `orca`。
- **已知单独记录与未验证项**：异步粘贴与测试回调交错未纳入本轮改动范围（单独记录）；真机签名包、国内真实网络环境下的海外中继长连、Wi-Fi/蜂窝切换与后台长时间挂起恢复待真机验收阶段进一步验证。

## 平铺模型列表

打开[模型选择](index.html?view=models)，对照 DSH 和 Codex。模型名左对齐，DSH 保留区分账号的后缀。模型行共享弹层背景，右侧勾选表示当前使用的模型。

| 状态 | 审核步骤 |
| --- | --- |
| 正常 | 点另一个模型，核对弹层关闭、输入栏显示新名称。再次打开时核对新模型已勾选。 |
| 切换失败 | 从第三屏点另一个模型，核对失败提示和原有勾选。弹层保持打开，可再次选择。 |
| [加载中](horca.html?start=models&modelReview=dsh&scenario=model-loading#chat/mac/codex) | 看到读取提示，随后显示模型名称。 |
| [空列表](horca.html?start=models&modelReview=dsh&scenario=model-empty#chat/mac/codex) | 看到桌面默认配置提示。 |

### ArkTS 交付验证

- 需求方确认了[平铺列表原型](index.html?view=models)。从会话输入栏打开模型选择，在 320 px 宽度核对了 DSH 和 Codex 的名称、选中状态、切换、加载和空列表。
- DevEco 构建通过。以模拟连接执行编译生成的列表和切换逻辑，核对了直接切换和失败时保留当前模型。用桌面端的操作编号校验验证了新请求，并确认两个 DSH 账号的模型标识均完整传递。
- 用与手机已安装版本匹配的调试签名覆盖安装 KoraDeck 1.0.1，覆盖前后的主机配对与应用偏好一致。以深色模式打开真机的「会话输入栏 → 模型选择」，确认 DSH 和 Codex 均只显示模型名称、共享弹层背景，并在当前项右侧显示勾选。用临时 DSH 会话点选 DeepSeek-V4-Pro (DeepSeek) 和 DeepSeek-V4.1-Flash (DeepSeek Account)，桌面主机均保存了所选模型。核对勾选后恢复测试会话的初始模型、清理空测试会话，再回到原演示会话。

## Excel、PDF、Word 预览与保存

打开[文档预览与保存原型](index.html?view=files)。点文件名进入 KoraDeck 的预览页，右上角「…」→「保存为本地文件」会打开系统文件选择器。保存或取消后回到当前预览位置。会话文件卡片的「…」也可以直接保存。Excel（`.xlsx`、`.xls`）、PDF（`.pdf`）和 Word（`.docx`、`.doc`）共用这套交互，原型使用示例内容。

| 状态 | 审核步骤 |
| --- | --- |
| 正常预览 | 从[示例会话](horca.html?fileDownload=demo#chat/mac/codex)分别点 Excel、PDF、Word 文件名，核对切换工作表、滚动翻页、阅读正文。关闭后核对原会话。 |
| 保存到手机 | 从 Excel、PDF 或 Word 预览页点右上角「…」→「保存为本地文件」，核对原文件名和后缀。确认或取消后，检查工作表、页码或正文位置仍与之前一致。会话卡片的保存入口回到会话。 |
| [读取中](horca.html?fileDownload=loading#preview/mac/codex/reportPdf) | 核对「正在读取原文件…」。 |
| [读取失败](horca.html?fileDownload=error#preview/mac/codex/reportDocx) | 点「重试」，核对读完后直接显示正文。 |
| [文件不存在](horca.html?fileDownload=missing#preview/mac/codex/reportPdf) | 点「重试」，若主机仍找不到文件，继续显示「找不到文件」。 |
| [空工作表](horca.html?fileDownload=empty#preview/mac/codex/workbook) | 核对空表提示。右上角仍可保存。 |
| [无法渲染文档](horca.html?fileDownload=unsupported#preview/mac/codex/reportDocx) | 已读取到原文件时，右上角和提示页均可打开保存入口。 |
| [保存失败](horca.html?fileDownload=save-error#preview/mac/codex/reportPdf) | 从右上角打开保存位置。失败后可换位置或再次点「保存」。 |

### 文件格式图标

打开[示例会话](horca.html?fileDownload=demo#chat/mac/codex)，核对三种文件卡片。Excel 显示绿色表格，Word 显示蓝色 W，PDF 显示红色 PDF。分别点卡片右侧的「…」或进入预览后点「…」，文件操作面板会显示与卡片相同的格式图标。需求方已确认图标样式。原型已在 320 px 浅色与 390 px 深色下核对。鸿蒙端两处共用同一个图标组件，三项资源均已通过 DevEco 构建并打包。

### ArkTS 交付验证

- 需求方确认了[带右上角操作按钮的文档原型](index.html?view=files)。鸿蒙实现保留预览页和会话卡片的保存入口。PDF 用原生 PdfView，Excel 和 Word 使用应用内的离线预览。旧版 `.doc` 在应用内显示正文，可从菜单使用系统预览查看原版式。保存通过系统文件选择器写出原始文件。
- DevEco 构建通过。实际打包的 Web 资源已在手机宽度的浏览器中验证真实销售 Excel 的六张工作表、`.xls`、`.docx` 和 `.doc`。另用带柱状图、折线图和饼图的工作簿核对了图形、标签与图例。模拟主机验证了工作区、已授权绝对路径及会话附件的分段读取和原件保存，覆盖文件变化及不完整数据。
- 在编译生成的代码中核对了真实会话 Excel 链接的卡片和路由、PDF 控制器生命周期，以及保存后保留预览状态。用原签名覆盖安装 KoraDeck 1.0.1 后，核对了配对和应用偏好。真机打开销售报告演示会话中的原 Excel，确认 ArkWeb 显示工作表数据且右上角「保存为本地文件」能打开系统文件选择器。真机文件写入、PDF 和 Word 预览待自测。

## 扫码配对后直达新会话

在「扫码配对」里点「模拟扫码成功」，确认主机后点「确认并连接」。配对成功后进入刚配对主机的「新会话」，使用默认分组。发送第一条消息时才创建会话。

| 状态 | 审核步骤 |
| --- | --- |
| 有历史会话 | 配对后检查标题为「新会话」、消息区域为空。打开会话抽屉，点一条历史会话，确认仍可主动打开。 |
| 无历史会话 | 用第二屏配对，确认仍能进入可输入的新会话。 |
| 正在连接 | 点「确认并连接」后，按钮显示「正在连接…」，等待期间保持在确认页。 |
| 配对失败 | 用第三屏配对，确认停留在确认页并显示「重新扫码」。 |

### ArkTS 交付验证

- 需求方已确认[扫码配对原型](index.html?view=pair)。ArkTS 复用现有的新会话草稿入口。
- DevEco 构建通过。用模拟连接执行编译生成的配对和会话路由代码，核对首次扫码有历史和无历史、页面跳转失败后重试、配对失败、已配对主机重扫和手动配对。首次扫码成功后停在空白草稿，历史会话仍可从抽屉打开。手机上的实际扫码路径待验证。

## Bots

打开抽屉，在「新建会话」下点「Bots」。子项在同一滚动区内缩进显示，再点「Bots」可收起。点任一有主会话的 Bot，抽屉收起并进入该主机上的对应主会话。

| 审核场景 | 操作与预期 |
| --- | --- |
| [默认收起](horca.html?theme=light&start=drawer#chat/mac/codex) · [展开](horca.html?theme=light&start=bots#chat/mac/codex) | 展开后点「项目审阅」，一步进入主会话。重新打开抽屉，核对高亮的 Bot 及折叠动作。 |
| 主会话与普通会话的新增入口 | 「项目审阅」主会话的右上角隐藏新增按钮，抽屉内的「新建会话」仍可用。通过抽屉切回「核对文件预览交互」，点右上角新增按钮，核对草稿属于 `orca-harmonyos`。 |
| Bot 标题栏 | 点「项目审阅」，第一行是 Bot 名称，第二行显示主机状态、主机名称和「主聊天」。切回普通会话时，第二行右侧显示所属分组。[独立聊天示例](horca.html?review=bot-side#chat/mac/codex)用第二行显示实际会话名。 |
| 暂无主会话 | 「周报助手」显示行内提示，点按时留在抽屉。 |
| 切换主机 | 展开时点抽屉顶部的主机名，切到 DESKTOP-ORCA，只显示该主机的「构建助手」和「项目审阅」。点击同名的「项目审阅」，核对不同的主会话。 |
| [加载](horca.html?theme=light&start=bots&bots=loading#chat/mac/codex) · [空态](horca.html?theme=light&start=bots&bots=empty#chat/mac/codex) · [未启用](horca.html?theme=light&start=bots&bots=disabled#chat/mac/codex) | 加载结束后显示列表。另两个场景在树内显示状态，可点「刷新」。 |
| [读取失败](horca.html?theme=dark&start=bots&bots=error#chat/mac/codex) · [离线](horca.html?theme=dark&start=bots&bots=offline#chat/mac/codex) | 树内显示提示，点「重试」恢复示例列表。 |
| [长列表](horca.html?theme=dark&start=bots&bots=long#chat/mac/codex) | 在同一个抽屉滚动区滑到「项目助手 24」，点击进入其主会话。 |

### 1.0.1 弹层版历史验证

- 需求方已确认当时的 Bots 弹层原型。原生入口为「会话抽屉 → Bots → Bot → 主会话或历史会话」。浏览器已核对主会话、历史会话、主机切换、加载、空态和失败重试，以及 320 px 的深色布局。
- 通过 Mac-Studio 的配对连接调用 `bots.list`、`bots.chats` 和 `agentSession.subscribe`，核对一条主会话及一条不在抽屉的历史会话。两条订阅都返回所选会话的 ID，工作区使用 `folder:<folderWorkspaceId>`。验证期间未向实际 Bot 发送消息。[Orca Mobile 文档](https://orca.dev/docs/mobile) · [Bots 快速入门](https://orca.dev/docs/bots)
- 用模拟连接执行 ArkTS 的弹层和导航逻辑，核对加载、空态、未启用、离线、失败重试、读取期间切换主机、同名会话，以及切换会话时旧消息的重试。
- DevEco SDK 已编译 `com.yegeng.horca` 的 `1.0.1`（`1000001`）未签名 HAP。真机已连上，DevEco 自动签名因无法获取团队信息而失败。用已有调试签名将相同源码以旧包名并装，验证了安装和启动。该应用使用独立的配对数据，Bots 真机点按路径尚未核对。随后切回原包名的 `1.0.0`，确认原版中已有主机在线且可见原会话记录。

## 聊天任务链接

打开[交互原型](item-link.html)，用页顶「原型场景」切换样例。点击会话中的「审核卡片验收进度」，在详情中核对编号、Bot、主机、标题、状态和说明。点左上角返回，或用浏览器后退回到同一条消息。

- 「进行中的任务」和「任务没有说明」分别检查任务内容与说明空态。
- 「加载后显示任务」「读取失败后重试」和「主机离线」检查反馈及恢复。
- 「当前 Bot 无法查看此任务」「旧宿主」和「普通会话」检查桌面查看提示及返回路径。
- 任务详情只读。原型使用示例数据，页顶的场景选择器仅用于审核。

## 滑到会话底部

打开[浅色长会话](horca.html?theme=light&start=chat-history#chat/mac/codex)或[深色长会话](horca.html?theme=dark&start=chat-history#chat/mac/codex)。检查输入栏上方居中的向下箭头，点按后应平滑滑到最后一条消息并隐藏。往上翻看历史消息时，箭头再次出现。也可手动滑到底部，核对同样的隐藏效果。

在[空白新会话](horca.html?theme=light#chat/mac/welcome)、[短会话](horca.html?theme=light#chat/mac/running)和[加载失败](horca.html?theme=light#chat/mac/failed)检查箭头隐藏。失败页点「重试」可查看原有加载态和短回复。

在[长表格会话](horca.html?theme=light&start=chat-history#chat/mac/markdown-table)复核间距调整。核对 Agent 卡片左右两侧留白一致，宽表格仍可横向滚动。输入卡片顶部压紧后，悬浮箭头与卡片之间留有独立间距。

## Markdown 表格全屏预览

打开[浅色会话](horca.html?theme=light&start=chat-history#chat/mac/markdown-table)或[深色会话](horca.html?theme=dark&start=chat-history#chat/mac/markdown-table)，分别点两张表格右上角的展开图标。预览页标题为「表格」，正文显示所选的一张表。核对单元格换行、加粗和链接，并横滑四列表格查看备注。返回后核对会话的纵向位置和宽表格的横向位置。

表格内容来自当前消息，打开时直接展示。[表格已不可用](horca.html?theme=light#preview/mac/markdown-table/table-missing)可从预览页返回原会话。

## Codex 异步提问

打开[选项提问](horca.html?theme=light#chat/mac/async-question)或[深色版](horca.html?theme=dark#chat/mac/async-question)。在会话输入框先留一段草稿，再在上方提问卡选择一项或自行填写答案。「提交」立即可用。点击后进入发送状态，保留选择并禁用重复提交。回答送达后进入会话记录，卡片收起，输入框里的草稿仍可编辑。

用[多题示例](horca.html?asyncAsk=multiple#chat/mac/async-question)检查点选第一题后，「提交」可用并显示剩余题数。第二题只提供输入框，留空点「提交」时焦点会移到该题。[排队送达](horca.html?asyncDelivery=queued#chat/mac/async-question)可查看等待提示。[发送失败](horca.html?asyncDelivery=error#chat/mac/async-question)首次提交会失败，保留回答，点击「重试」后可成功。[无待回答问题](horca.html?asyncAsk=empty#chat/mac/async-question)直接显示常规会话。

「提交」修正版已获确认。鸿蒙调试包已编译签名并覆盖安装。在真机的 Mac-Studio Codex 测试会话中，收到一道单选题和一道自填题。点选第一题后「提交」可用，点击会聚焦未答的第二题。填写并提交后，答案进入会话，提问卡收起，普通输入框保留草稿。重启 HOrca 后答案仍在，提问卡未再出现。等待送达、发送失败和重试另用协议回归验证。

## 通知跳转

点模拟通知「orca-harmonyos - Codex 已完成」。以通知附带的会话标识定位 `Chinese Greeting`，PC 工作区名和最近打开的会话只用于展示。验证时让「鹈鹕蹬车海边动画」作为最近会话，复现触发错误跳转的条件。

| 审核场景 | 预期结果 |
| --- | --- |
| [后台点开](horca.html?theme=light&review=notification#chat/mac/terminal) | 点击通知后从动画会话切到 `Chinese Greeting`，直接显示回复。 |
| [冷启动或尚未同步](horca.html?theme=light&review=notification&delivery=cold#chat/mac/terminal) | 点击通知后直接显示 `Chinese Greeting` 的标题和同步状态，加载完成后显示回复。 |
| [连接失败与重试](horca.html?theme=dark&review=notification&delivery=offline#chat/mac/terminal) | 保留 `Chinese Greeting` 的标题，展示现有的连接失败提示。点「重试」后打开同一个目标会话。 |

Mac 的真实通知事件将会话 ID 放在 `structuredOrigin.sessionId`。旧解析遗漏了该字段，导致有效通知按无会话 ID 的路径处理。用真实通知结构和 ArkTS 路由代码复现了旧行为，并验证修正后会话即使从抽屉隐藏，也能按 ID 打开。ArkTS 构建与旧包名调试包签名校验通过，真机离线期间未安装验证。

## 隐藏与恢复

在抽屉的「分组」标题右侧点「已隐藏」，查看当前主机在本机上的隐藏记录。面板可切换「分组」和「会话」，各自显示直接隐藏的条目数量。分组显示工作树，会话显示所属分组。保留现有的长按交互，也可用右键或 `Shift+F10` 打开菜单。

| 审核场景 | 路径与预期 |
| --- | --- |
| 取消隐藏分组 | [抽屉](horca.html?theme=light&start=drawer&hidden=demo#chat/mac/chinese-greeting) → 已隐藏 → `orca-harmonyos` → 取消隐藏。面板保留，计数减一并提示成功。关闭后检查分组已展开，`Chinese Greeting` 在分组内，单独隐藏的「整理构建产物」仍在隐藏会话列表。 |
| 取消隐藏会话 | [隐藏的会话](horca.html?theme=light&start=hidden&hidden=demo&tab=sessions#chat/mac/chinese-greeting) → 整理构建产物 → 取消隐藏。若所属分组仍隐藏，会话回到「最近」，面板给出对应提示。恢复分组后，会话也可从分组打开。 |
| 从抽屉隐藏 | 长按可见分组 → 隐藏分组 → 取消或确认。确认后分组进入「已隐藏」，分组下可见的会话继续留在「最近」。长按任一可见会话 → 隐藏会话，该会话从「最近」和分组同时移出，当前已打开的对话可以继续使用。 |
| 空态 | [没有隐藏记录](horca.html?theme=light&start=hidden&hidden=empty#chat/mac/codex)，分别查看「分组」和「会话」。也可通过逐条取消隐藏到达空态，入口继续保留。 |
| 加载与读取失败 | [加载](horca.html?theme=light&start=hidden&hidden=loading#chat/mac/chinese-greeting)自动进入列表。[读取失败](horca.html?theme=light&start=hidden&hidden=read-error#chat/mac/chinese-greeting)中点「重试」，查看进度和恢复后的列表。 |
| 保存失败 | [取消隐藏失败](horca.html?theme=dark&start=hidden&hidden=restore-error#chat/mac/chinese-greeting)中首次点击会失败，条目和计数保留。在同一行点「重试」后恢复。 |
| 主机范围与离线 | 从抽屉切换主机后再次打开「已隐藏」，检查不同主机各自的记录。[离线](horca.html?theme=dark&start=hidden&hidden=demo&scenario=offline#chat/mac/chinese-greeting)时也可查看并恢复本机保存的隐藏状态。 |

隐藏只影响手机抽屉和分组选择，PC 上的项目和会话照常显示。取消隐藏保留原有归属、置顶和会话顺序。原型中的状态在页面内模拟。

### ArkTS 交付验证

- 需求方确认了[交互原型](index.html?view=hidden)并授权开始实现。原生入口为「会话抽屉 → 分组旁的已隐藏」，隐藏操作沿用抽屉长按菜单。
- 用现有 `hiddenGroupIds` 格式验证旧分组直接进入面板。执行分组与会话各自的隐藏、恢复，检查所属分组仍隐藏时会话回到「最近」。验证了主机隔离、缓存中的分组条目、重载持久化、终端会话标识、保存失败回滚与重试，以及保存期间的置顶更新。这些路径执行了 ArkTS 的分组与存储逻辑，Preferences 使用测试替身。
- 首次实现时，DevEco SDK 编译了当前包名的未签名 HAP，并在隔离目录生成了通过签名校验的旧包名 `com.stablyai.orca.harmony` 调试 HAP。当时真机离线。
- 切换标签按已审核原型恢复为 14 vp，已用原签名覆盖安装。浏览器核对了浅色列表的两项切换、深色会话空态和读取失败状态。[隐藏与恢复原型](index.html?view=hidden)
- 在真机上进入「已隐藏」，复现了「取消隐藏」按钮直角，以及切到「会话」后标题更新、列表仍停在分组的问题。按已审核原型修正按钮的 15 vp 圆角，让列表和计数随选项及数据刷新。修复包已通过 DevEco 构建和签名验证，并用 Mac 调试签名重新安装到真机。已核对首次启动页，重新配对后可核对原生抽屉。

## 历史原型

打开 [V1](index-v1.html) 或 [V2](index-v2.html) 可对照原有布局。桌面浏览器以手机尺寸显示，窄屏会填满视口。原型使用本地 HTML、CSS 和 JavaScript，Agent 品牌图标内嵌在原型中。配对、数据同步、远端项目、Agent 回复和相机使用示例数据，选择本地文件时可以查看待发送状态与图片预览。

## V2 会话首页与抽屉

打开 [index-v2.html](index-v2.html)。启动时直接进入所选主机最近更新的会话。标题栏显示当前会话、主机和分组，左上角用于打开抽屉。也可以从左边缘右滑打开，左滑抽屉、点遮罩或按 `Esc` 关闭。

| 审核路径 | 操作 |
| --- | --- |
| 抽屉 → 新建会话 | 打开「新建会话」弹层，分组预选 `~（默认分组）`，Agent 和模型取当前主机的 Orca 默认值。可修改三项，切换 Agent 时自动填入该 Agent 的默认模型。点「开始会话」进入空白会话，首次发送后会话出现在「最近」和所选分组下。关闭弹层可回到抽屉。 |
| 会话标题栏 → 主机或分组 | 打开「任务运行设置」。首次发送前可以更换主机、选择或新建分组，也可以选 Agent。切换主机后回到该主机的默认分组，已输入的消息保留。 |
| 任务运行设置 → 分组 → 新建分组 | 输入名称即可创建并选中。检查空名称、同名反馈和取消返回。 |
| 发送首条消息 → 再点标题栏主机或分组 | 主机和分组仅供查看。直接发送会归入默认分组，也可测试选好分组后发送。 |
| 会话标题栏 → 气泡加号 | 直接进入空白会话，预选当前会话的主机和分组。 |
| [智感握姿](index-v2.html?grip=right#chat/mac/codex) | 用页面顶部的「模拟握姿」切换。右手时从右侧打开抽屉，新建会话在左侧。左手、双手和未识别时从左侧打开抽屉，新建会话在右侧。沿对应屏幕边缘向内滑打开，向外滑或点遮罩关闭。抽屉打开时切换握姿，关闭后才换边。换边时抽屉按钮和新建会话按钮各自滑到对侧（约 0.6 秒，经过标题胶囊时缩小变淡），标题胶囊位置变化时一起平移；系统开启减少动态效果时改为淡入。 |
| 会话标题胶囊右侧 → 呼吸灯与完成对勾 | 发送消息或进入 `#chat/mac/running`：执行中观察绿色光晕由内向外亮起，再缓慢收拢变暗，约 2.25 秒一轮。加 `?theme=light` 检查浅色，系统开启减少动态效果时检查静态光晕。点呼吸灯模拟完成，绿色对勾停留约 1.8 秒后淡出；点停止按钮则直接收起。对照 `#chat/mac/codex` 空闲和 `#chat/mac/failed` 失败状态，失败后点「重试」检查加载状态。 |
| 抽屉 → 主机名称 | 在底部设备列表看到联机状态和当前选中项。切换主机后，最近会话和分组同步切换。配对和移除已配对主机也从这里进入。 |
| 抽屉 → 最近 | 默认显示五条。点「查看更多」在抽屉内展开，点会话关闭抽屉并进入。长按或 `Shift+F10` 可置顶、重命名和删除，删除原生对话需要确认。 |
| 抽屉 → 分组 | 点分组展开会话，长按可新建会话、置顶、重命名、移除分组。移除后会话留在最近列表。用分组右侧的 `+` 添加关联主机目录的分组。 |
| `?scenario=empty`、`?scenario=no-sessions`、`?scenario=offline` | 分别体验未配对、主机没有会话和离线重连。 |
| `?scenario=session-action-error`、`?theme=light` | 检查会话改名或删除失败的反馈，也可以检查浅色抽屉。 |

握姿审核可组合 `?grip=right&scenario=empty`、`?grip=right&scenario=no-sessions` 或 `?grip=right&scenario=offline`。检查未配对和无会话时的入口，离线时点「重新连接」查看加载态并确认按钮位于对应侧。

[新建会话审核](index-v2.html#chat/mac/codex)从抽屉的「新建会话」进入。Mac-Studio 示例预填 Codex 和 Codex Mini，[Windows 示例](index-v2.html#chat/windows/codex)预填 Antigravity 和 Gemini 3 Pro，两个示例都预填 `~（默认分组）`。分别检查[模型加载](index-v2.html?scenario=new-session-loading#chat/mac/codex)、[读取失败与重试](index-v2.html?scenario=new-session-error#chat/mac/codex)、[无可选模型](index-v2.html?scenario=model-empty#chat/mac/codex)。无可选模型时可用桌面默认配置新建。

在[浅色原型](index-v2.html?theme=light#chat/mac/codex)中，「开始会话」和主机选择中的「配对主机」都使用黑色主按钮配色。切到深色主题，两处按钮的配色也一致。加载和读取失败时，「开始会话」处于禁用状态。

[Markdown 表格审核（浅色）](index-v2.html?theme=light#chat/mac/markdown-table)和[深色](index-v2.html?theme=dark#chat/mac/markdown-table)使用相同的早报示例。检查两列表格的名称与价格之间的手动换行、长文本自动折行、表头与内容对齐。点「示例资料与核对说明」打开文件预览，再返回会话。横滑四列表格查看备注换行、长编号和空单元格。示例涵盖 `<br >`、`<br/>`、`<br />` 和 `<br>` 四种写法。

### 主机重连与恢复会话

打开[恢复会话审核](index-v2.html?review=resume#chat/mac/codex)。顶部的两个按钮用于模拟连接状态。

- 在会话里输入未发送的文字。点「模拟回前台」，观察主机转为连接中再恢复在线，标题、消息和未发送文字都保留。
- 点「模拟重连失败」，确认主机离线后仍能查看原会话。再点「模拟回前台」重试，确认恢复在线后仍在原会话。
- 在[主机图标同步审核](index-v2.html?review=connection#chat/mac/codex)模拟重连失败，核对图标从黄色变为红色。然后点「模拟回前台」，核对连接成功后图标立即变绿，此时会话内容仍在同步。
- 从抽屉切到 Windows 主机，首次访问打开最近更新的会话。另选一条，再切回 Mac-Studio，确认恢复上次停留的会话。再次切到 Windows，确认也能恢复它上次打开的会话。
- 确认删除当前原生会话后才打开最近更新的会话。[无会话](index-v2.html?review=resume&scenario=no-sessions)的主机重连后仍显示「暂无会话」。

[设置页](index-v2.html?grip=right#settings)中，主题下方是「智感握姿」开关，默认打开。在右手握姿下关闭开关并返回会话，抽屉按钮和新建会话按钮滑回默认位置。重新开启后恢复跟随握姿。[不支持握姿的设备](index-v2.html?grip=unsupported#settings)上，查看同一行的禁用开关。

在[设置页](index-v2.html?notify=ungranted#settings)检查通知和缓存的标题与控件。初次进入时没有说明段落。点击「发送测试通知」后拒绝授权，检查失败提示。点击「清除本地缓存」检查完成提示。

在 P30 上核对了 WorkBuddy 的左侧抽屉、主机选择、分组和长按菜单，以及空白会话的运行设置和已有消息会话的只读状态。V2 使用 Orca 主题和示例数据。配对、移除主机及关联主机目录沿用 Orca 操作。会话和分组的示例变更在当前页面打开期间有效。

### Agent 账号用量

打开[设置](index-v2.html?theme=light#settings)，点「用量统计」，核对主机名、用量百分比、重置时间和余额。所有已配置账号在各自的提供商分组内逐条列出，当前使用的账号带「当前」标记。滚动到列表顶部后下拉，看到「松开刷新」再松手，检查刷新中的提示。桌面可以用鼠标向下拖动，或将焦点移到列表后按 Enter。

对照设置页和用量统计页左上角的圆形光感返回按钮。滑到用量列表最底部，核对「更新于 yyyy-MM-dd HH:mm」。离线时显示上次成功读取数据的时间。

另外可直接查看[加载](index-v2.html?usage=loading#usage)、[空态](index-v2.html?usage=empty#usage)、[读取失败与重试](index-v2.html?usage=error#usage)和[主机离线时的快照](index-v2.html?usage=offline#usage)。仓库入口使用示例数据。

点 Codex 或 Antigravity 的备用账号右侧「切换」，观察切换中、当前账号标记和额度状态。Codex 的选择用于新会话，Antigravity 的选择对应主机的 agy 登录。[切换失败示例](index-v2.html?usage=switch-error#usage)中，首次切换失败，原账号继续显示「当前」，再点「重试」可检查恢复。

## V1 页面入口

默认从已配对的主机列表进入。下方地址中的片段可以直接附在 `index-v1.html` 后面，用于定位审核页面。

| 审核入口 | 操作步骤 |
| --- | --- |
| `#hosts` | 打开主机。左滑主机卡片露出删除按钮，桌面可用鼠标横拖或在按钮获焦时按左方向键。 |
| `?scenario=empty#hosts` | 体验未配对空态。点击配对，输入 `ORCA-DEMO` 或用「扫码配对」填入示例，再连接并配对。输入其他内容可检查配对失败与握手日志。 |
| `?scenario=offline#workspace/mac` | 检查主机连接失败、重新连接与连接日志。 |
| `#workspace/mac` | 搜索项目或会话，切换全部、对话、终端及进行中，展开工作区。「原生对话」和「终端对话」以文字显示。Codex、Antigravity 等 Agent 以各自的图标标识，鼠标悬停可查看名称。用「+ 项目」检查已有目录、新建项目、克隆仓库和目录选择，用「+ 新建」切换 Agent 并进入新会话。 |
| `#workspace/mac` 会话管理 | 点击会话行进入对话，长按该行打开「重命名」「删除会话」「标记未读」。删除适用于原生对话，需要二次确认。终端支持重命名与标记未读。键盘聚焦会话行后可用 `Shift+F10` 打开菜单，按 `Esc` 或点击遮罩关闭。打开未读会话会自动标为已读，「全部已读」会清除当前主机的未读标记。 |
| `?scenario=session-action-error#workspace/mac` | 长按会话行，检查重命名、删除和未读同步失败的反馈。重命名或删除失败后，可以留在原弹层重试。 |
| `#workspace/windows` | 在新增项目中点「浏览」，检查 Windows 盘符、目录逐级进入、搜索与路径回填。 |
| `#chat/mac/codex` | 向上滚动以加载更早消息、展开执行过程和单步详情。点击图片可全屏预览，点击文件或 Markdown 链接可打开文件预览。底部输入栏采用 WorkBuddy 圆角卡片样式：左侧可点声波图标切到「按住说话」语音胶囊态（按住体验实时识别悬浮条、上滑取消、松开发送，点左侧键盘图标切回文字态），原生对话支持点 `⚡ 模型名 ⌄` 打开模型选择弹层，右侧保留 `+` 附件和圆形发送/停止按钮。可试 `?theme=light#chat/mac/codex` 检查浅色效果。 |
| `?voice=denied#chat/mac/codex`、`?voice=empty#chat/mac/codex` | 检查首次麦克风授权弹层与拒绝提示，以及未识别到语音内容时的空态提示。 |
| `?scenario=model-error#chat/mac/codex`、`?scenario=model-empty#chat/mac/codex` | 检查模型切换失败反馈与当前 Agent 未上报模型列表时的空态提示。 |
| `#chat/mac/review` | 检查批准或拒绝、单题点选即提交，以及多题、多选、自定义回答与提交状态。 |
| `#chat/mac/running`、`#chat/mac/failed` | 分别检查 Agent 进行中和停止，以及会话同步失败和重试。 |
| `#chat/mac/terminal` | 在对话和原始终端之间切换，操作快捷键并发送指令。 |
| `#preview/mac/codex/readme` | 切换 Markdown 渲染和源码（源码模式带语法高亮）。由文档内链接进入 HTML 或代码预览，检查语言标识、行号分隔栏、语法高亮（深色/浅色主题）、源码切换、换行、横滚、定位、高亮、复制和返回。 |
| `#preview/mac/codex/code` | 直接检查 ArkTS 代码预览样式、语法高亮（注释/关键字/装饰器/类型/函数/字符串/数字）、`L18–L22` 高亮行定位与换行/横滚模式；可加 `?theme=light#preview/mac/codex/code` 检查浅色模式。 |
| `#preview/mac/codex/missing` | 检查文件读取失败、重试和复制路径。 |
| `#settings` | 切换深色和浅色主题，检查「任务通知与后台提醒」和本地缓存操作反馈。通知开关关闭后，后台保活开关禁用并记住原选择。 |
| `?notify=ungranted#settings` | 从未授权状态开始。点击「未授权」或「授权通知权限」体验允许和拒绝。在授权前点「发送测试通知」也会询问权限，拒绝后可查看失败提示。 |
| `?theme=light&notify=granted#settings` | 从已授权的浅色设置页开始。点「发送测试通知」查看顶部模拟横幅，点击横幅或等待数秒关闭。应用内推送开关关闭时也能测试已授权的系统通知。 |

界面以当前工作区中的 `entry/src/main/ets/pages/` 和 `theme/AppTheme.ets` 为准，结合 `截图/` 核对布局。原型覆盖当前可达的原生页面。系统状态栏、手势条、系统选择器、通知授权和横幅在浏览器中模拟。主机和会话中的修改在当次页面打开期间有效，主题与通知设置会按浏览器能力保存。带 `notify` 参数的审核入口使用独立的示例状态。

后续涉及界面或交互的需求，依照 [仓库审核流程](../AGENTS.md) 先更新这里的原型并送审。审核通过后再实现 ArkTS，并按上表中受影响的步骤比对。
