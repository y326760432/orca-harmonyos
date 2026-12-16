# HOrca 隐私声明填报底稿

用于核对开发者中心表单和实际实现。此文件不是生效的隐私声明。请使用[双协议预览](../prototype/index.html?view=privacy)阅读文案，并对照[原型审核步骤](../prototype/horca/DESIGN.md#隐私与协议待审核)验收。

首发仅面向中国大陆手机用户。工程包名为 `com.yegeng.horca`。隐私权利请求和客服反馈均使用 326760432@qq.com。开发者公开署名和生效日期待确认。

## 没有域名时

发布地区含中国大陆的 HarmonyOS 手机应用，可使用[华为隐私声明托管](https://developer.huawei.com/consumer/cn/doc/app/agc-help-privacy-policy-overview-0000002316881805/)。进入应用管理，选择应用 → 分发 → 更多服务 → 协议服务 → 新建协议，简体中文先建「隐私政策」，再按需要配置「用户协议」。在版本信息的「隐私声明」中选择隐私托管并关联已创建的版本。托管解决声明发布，APP 备案单独处理。

按[配置说明](https://developer.huawei.com/consumer/cn/doc/app/agc-help-privacy-policy-app-0000002282162168/)逐段填写。采用标准化托管时，由系统展示首次授权弹窗，移除应用重复弹窗，设置页通过 AppGallery Kit 查询托管链接，详见[华为托管 FAQ](https://developer.huawei.com/consumer/cn/doc/App/agc-help-privacy-policy-faq-0000002342315628/)。调试包接受的草稿不能作为正式授权。

## 逐项核对

| 功能和时机 | 处理的信息、去向及控制 | 实现定位 |
| --- | --- | --- |
| 首次启动 | 本地读取外观与同意记录。当前版本标记为 draft-1，主页面和服务在确认后启动。检查冷启动、通知、配对链接及重新打开应用在同意前的行为。 | EntryAbility、FirstRunPage、HostStore |
| 主机配对、重连 | 系统扫码支持二维码及相册选图，也可输入、粘贴或接收配对链接。手机保存主机名称、地址、最近连接时间、凭据、设备标识与中继配置。移除主机删除本机主机记录及关联抽屉元数据。核实电脑侧撤销配对的操作。 | PairPage、HostStore、NativeChatPage、V2DrawerStore |
| 开发会话 | 消息、项目上下文、操作指令和选中的附件送到电脑。电脑返回任务状态、回复、工作区文件和可用账号用量。可能经过第三方中继，电脑还可能调用用户配置的模型服务。列明实际中继提供者、服务地区、传输目的、日志保留和模型接收范围。 | OrcaRpcClient、AgentUsageService、FileTransferService |
| 缓存和网页 | 本地保存偏好、分组、工作区存储、图片、临时上传和网页资源。设置中的清除缓存针对图片、上传暂存与网页资源目录，不能声称会清除全部工作区数据。网页桥可请求剪贴板读写，需核实入口、用户触发与授权范围。外部图片和链接可能发出网络请求。 | SettingsPage、MobileWebShellBridge、ImagePreviewCache、WebBundleManager |
| 语音输入 | 麦克风按需请求，拒绝仍可打字。当前使用[系统离线识别](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/hms-ai-speechrecognizer/)（online 取 1），识别结束后非空文字直接触发发送。验证取消、识别为空和失败时无误发。 | VoiceInputService、NativeChatPage |
| 通知、后台和握姿 | 检查通知预览是否出现会话信息、后台连接何时开始和停止、握持状态是否仅用于布局。当前本地偏好默认开启，系统通知授权另行决定。逐项验收关闭效果和不支持握姿的设备。 | LocalNotificationService、HostStore、NativeChatPage |

## 权限和系统服务

以 [module.json5](../entry/src/main/module.json5) 为准。下表只描述声明及代码用途，不能代替对实际访问行为的检测。

| ohos.permission 后缀 | 核对重点 |
| --- | --- |
| INTERNET | 主机通信、资源与外部图片请求。梳理真实接收方，不填纯离线。 |
| GET_NETWORK_INFO | 已声明。在现有 ArkTS 中未定位到直接查询网络状态的调用。检查系统组件依赖，若无需要，移除并回归断线重连。 |
| VIBRATE | 工作区网页桥可调用触觉反馈。核对实际使用场景。 |
| KEEP_BACKGROUND_RUNNING | 当前声明 dataTransfer 模式。检查后台任务、通知及结束条件是否与平台允许的用途相符。 |
| DETECT_GESTURE | 智感握姿监听。关闭或设备不支持时复核监听已停止。 |
| MICROPHONE | 仅在语音输入时请求，核对用途文案，拒绝后不反复请求。 |

系统扫码、系统文件选择、剪贴板、通知授权和外部网页需单独说明触发时机，不凭功能名称虚构 CAMERA、全盘存储等运行权限。补做第三方 SDK、开源库、动态工作区资源清单和运行期数据流核验。

## 发布前缺项

- 补充个人信息处理者的真实公开名称、权利请求处理流程、适用日期及版本。提交前确认公开邮箱能正常收发邮件。
- 核准实际接收方及其联系方式、隐私链接、处理范围、存储地点和期限。评估第三方提供、跨境、敏感信息、未成年人场景是否适用，按需完善告知和同意机制。不能笼统承诺所有内容均仅在本地处理。参见[个人信息保护法](https://www.samr.gov.cn/zw/zfxxgk/fdzdgknr/bgt/art/2023/art_f374e8245320413181742e6d1baf4366.html)。
- 待原型确认后实现重读和撤回。撤回时清除同意状态，停止连接、后台监听与自动重连，处理挂起的配对链接与通知入口。验证重启不会绕过授权，确保用户了解如何单独清除本机数据及管理电脑上的任务。当前仅 HTML 模拟。
- 去除应用内草稿提示，变更授权版本，核对初装、旧版升级、撤回后重新同意、加载失败和离线阅读。实测并复核托管文本后再提交。
