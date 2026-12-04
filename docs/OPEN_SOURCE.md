# 开源评估

检查时间为 2026-12-03。已从可访问的 Git 仓库核对 HEAD、目录、许可证与依赖。表中的功能依据仓库文档与项目配置，整套候选应用没有逐个构建或审计。

| 候选 | 实际状态和平台 | 对 Luna Control 的取舍 |
| --- | --- | --- |
| [Cuplivo](https://github.com/cuplivo/cuplivo) | 11-29 的 `b199dcd` 为 5.0.1。AGPL-3.0，Flutter 和 Android/Windows 运行器。 | 参考多助手、主动消息和局域网同步。原生依赖与生成代码增加维护面，沿用 Luna 已有 Flutter 底座。 |
| [Kelivo](https://github.com/Chevey339/kelivo) | 12-03 的 `dcef4c2`。AGPL-3.0，Flutter，有 Android、Windows 及集成测试目录。 | 适合参考聊天列表、流式提供方和人物字段。项目含原生模块、图表和多种服务依赖，整体移植会扩大授权和隐私边界。 |
| [LifeHub Open](https://github.com/hechucaixuanzhi/lifehub) | 公开索引记录 Apache-2.0、一个提交和早期 Flutter/FastAPI 版本。直接 Git 请求返回仓库未找到，Windows 运行器未验证。 | 文档覆盖学习、运动和角色记忆。实时推理依赖后端密钥，可选 pgvector。源码可用性和数据授权进一步核实后再考虑借用。 |
| [LettuceAI](https://github.com/LettuceAI/app) | 11-25 的 `10291ad`。AGPL-3.0，前端加 Tauri/Rust，支持 Android、Windows。 | 参考角色、记忆和多提供方设计。主推自带 API Key，原生构建链和依赖与现有 Dart 项目不同。 |
| [Goal Digger](https://github.com/anotherfei/Goal-Digger-App) | 06-16 的 `350107e`。Flutter，有 Android 和 Windows 目录。未在根目录发现可依赖的许可证声明。 | 任务和积分 UI 可供功能参考。依赖 Firebase Auth、Storage、Messaging 和 Genkit。暂不复用其源码。 |
| [TimeLimit Android](https://f-droid.org/packages/io.timelimit.android.aosp.direct/) | 用户给的 GitHub 仓库返回未找到；F-Droid 官方包指向维护中的 Android 项目。7.8.0，GPL-3.0-only。 | 参考分组额度、额外时间和暂停策略。现有家长控制、设备管理权限及通知访问超出本项目的必要权限。Windows 需要独立适配。 |
| [ActivityWatch](https://github.com/ActivityWatch/activitywatch) | 11-22 的 `fc1ac55`，MPL-2.0。桌面应用含 Python/Rust watcher、托盘和事件后端，支持 Windows。 | 参考前台窗口及空闲时间拆分方案。整套服务依赖多，需求中的限额、审批和奖励需要独立本地逻辑。 |
| [ActivityWatch Android](https://github.com/ActivityWatch/aw-android) | 12-03 的 `3b820d6`，MPL-2.0。Android Kotlin/Gradle 和 Rust 后端分模块。 | 参考使用事件统计及权限提示，客户端通过原生公开接口读取本机活动。把事件压缩到受管理应用的标识及时间，减少收集。 |
| [Hermes Agent](https://github.com/NousResearch/hermes-agent) | 12-03 的 `037b3db`，MIT，Python/Node。Grok 设备码登录指南与授权逻辑。 | 可参考令牌刷新及速率错误的行为。第三方客户端身份不通用，且文档报告已登录的账号也可能遇到 403。 |

采用现有 Flutter 底座及原生应用统计模块。上表候选源码目前没有移植到 Luna Control。现有 Phosphor 和 Noto 开源许可证在 `apps/client/assets` 中随包保存。

## 作息限制参考

以下检查覆盖源目录、构建文件及可验证许可证，未运行第三方 APK 或后台守护程序。Luna 继续使用现有 Android 无障碍与 Windows 采样通道，作息调度独立实现。

| 项目 | 文件检查与取舍 |
| --- | --- |
| [AddictionBuster](https://github.com/corlite/AddictionBuster) | MIT，Gradle `minSdk 26`、`targetSdk 35`。有等待、确认、白名单与兼容性文档，适合参考用户交互和诊断边界。 |
| [SelfLock](https://github.com/EtashTyagi/SelfLock/blob/master/app/build.gradle.kts) | MIT，实际 `minSdk 34`、`targetSdk 36`，无法覆盖 MIUI 13 的 Android 12。Compose、Room 和分层目录清楚。只参考日程模型。 |
| [Detoxwall](https://github.com/IsmailAbdulkareem/Detoxwall) | Gradle `minSdk 26`、`targetSdk 36`，有离线时间控制和儿童模式。检查的根目录没有可验证的许可证。保留为功能概念参考。 |
| [Appblock / RealLife Focus](https://github.com/Morgorth/Appblock) | MIT，Gradle `minSdk 26`、`targetSdk 34`。单体 Android 工程，展示作息和解除请求。Luna 的理由为选填，安全入口独立即时可用。 |
| [monk](https://github.com/mdportnov/monk) | MIT OR Apache-2.0，Kotlin Android 建置声明 `minSdk 29`、`targetSdk 36`，Rust 工作区最低 1.82。跨平台分层可参考，进程守护与强制锁定策略与现有实现不匹配。 |
| [ActivityWatch](https://github.com/ActivityWatch/activitywatch) | MPL-2.0。观察器与跟踪数据分离，参考前台、串流和空闲建模。其用量记录器无需作为限额执行依赖。 |

## RP Engine 参考

| 来源 | 实现和许可取舍 |
| --- | --- |
| [SillyTavern](https://github.com/SillyTavern/SillyTavern) 及 [Prompt Manager](https://docs.sillytavern.app/usage/prompts/prompt-manager/) | 主仓库 AGPL-3.0。参考分别管理角色卡片、示例、作者注记、历史和上下文位置的概念。Luna 本地实现角色样式拼装，保留现有 Provider 权限预览。 |
| [sillytavern-skills](https://github.com/inkandale/sillytavern-skills) | 核对主分支根目录未发现清晰许可。参考可编辑分模块配置的概念，内置文字来自用户提供的 Natural Dialogue Skill。 |
| [Ali:Chat](https://rentry.co/alichat) | 公开入口有内容提示，原文和许可没有通过当前访问验证。人物示例按风格参考处理，独立编写中文测试集。 |
| [character-card](https://github.com/roleplay-studio/character-card) 及 [V3 规范](https://github.com/kwaroran/character-card-spec-v3) | 两者为 MIT。前者是 Python ≥3.13 库并包含格式测试。Luna 使用 Dart 按已验证字段独立实现，限制 JSON、PNG 字节和嵌套深度。 |

未引入这些项目的代码、提示词文本或素材。
