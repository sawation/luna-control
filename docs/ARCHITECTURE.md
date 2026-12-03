# V4 本地架构

Flutter 默认入口为 `apps/client/lib/main.dart`。启动只依赖本机 SQLite。Android 使用 sqflite，Windows 使用 SQLite FFI，开发测试的 Web 入口使用随仓库附带的 SQLite WASM。手机底栏使用五个主入口，桌面使用侧栏。

V4 使用 `luna_v4.sqlite`。第一阶段的客户端缓存和 FastAPI 数据保持原有路径。旧客户端导出的账号 JSON 可以在 V4 数据页保存成独立只读存档。迁移按原始标识去重。对话文字、任务、人格、任务审核和积分流水可复制到 V4。旧积分流水影响首页余额，历史审核只读。旧版媒体文件需单独备份。`legacy_main.dart` 提供可选旧版入口。

统一 `AIProvider` 从本地读取最近对话和相关记忆。ChatGPT 本机 OAuth 使用系统浏览器、官方授权端点、loopback 回调和系统安全存储。Grok 入口保留官方接入阻塞状态。手动和模拟模式本地可用。普通 AI 请求目前仅接收用户预览的文本。

任务、计划、娱乐用量、图片奖励均由 SQLite 台账保存。审核、奖励发放和去重采用事务，图库图片按块加密。普通备份和图库备份使用不同文件格式与口令加密，不含平台密钥。桌面使用时间为相邻采样估计，Android 由系统 UsageEvents 回放。可选游戏限额由 Android 无障碍事件和本机 SQLite 台账判断，Windows 额度由前台采样与系统托盘通知配合。Android 使用 AlarmManager 调度本地通知，Windows 提醒在运行或最小化状态工作。设备日志独立于所有 AI 和任务功能。
