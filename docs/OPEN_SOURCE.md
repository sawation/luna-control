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
