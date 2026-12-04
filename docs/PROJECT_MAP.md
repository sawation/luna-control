# 项目索引

| 入口或路径 | 用途 |
| --- | --- |
| `apps/client/lib/main.dart` | 默认本地入口、桌面和手机导航 |
| `apps/client/lib/v4/local_database.dart` | V4 SQLite、旧版只读存档 |
| `apps/client/lib/v4/legacy_importer.dart` | 对话文字、任务和人格的幂等迁移 |
| `apps/client/lib/v4/local_backup.dart` | 普通数据的加密备份和空白工作区恢复 |
| `apps/client/lib/v4/siwc/` | ChatGPT OAuth 协议、原生连接与设置 |
| `apps/client/lib/v4/chat/` | 对话、人格、记忆和提醒 |
| `apps/client/lib/v4/rp/` | 本地角色风格、示例库和 Character Card 解析 |
| `apps/client/lib/v4/bedtime/` | 作息规则、冷静期、解除日志及晚安话资料预览 |
| `apps/client/lib/v4/tasks/` | 任务、证明、奖励与虚拟计时 |
| `apps/client/lib/v4/vault/` | 加密献礼、去重、抽取与图库备份 |
| `apps/client/lib/v4/usage/` | 本机额度、审批、记录和 Windows 采样 |
| `apps/client/lib/v4/usage/time_review.dart` | 应用时间审批资料预览与回复格式校验 |
| `apps/client/lib/v4/day_summary.dart` | 跨日后的任务、积分、娱乐用量和可选作息汇总 |
| `apps/client/lib/v4/local_exchange.dart` | 跨设备加密文字记忆和题库的增量合并 |
| `apps/client/lib/v4/tasks/listening_exercise.dart` 和 `listening_clip.dart` | 单题本地 WAV 导入、格式校验和播放控制 |
| `apps/client/lib/v4/tasks/formal_exam.dart` | 离线 N1 正式模拟：语言知识、阅读、听力，可恢复并在本机交卷 |
| `apps/client/android/app/src/main/` | Android 系统使用事件和截图保护 |
| `apps/client/windows/runner/` | Windows 窗口采样、原生桥接和保护 |
| `apps/client/lib/ble/` | BLE 适配器和本地历史 |
| `apps/client/lib/legacy_main.dart`、`backend/` | 可选第一阶段兼容路径 |
| `apps/client/test/` | Flutter 工作流、SQLite、加密和协议测试 |
| `docs/USAGE.md`、`docs/PLATFORM_TESTS.md` | 使用与实机验收 |
| `progress.json` | 当前进度、验证证据和断点 |
