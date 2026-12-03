# V4 本地架构

Flutter 默认入口为 `apps/client/lib/main.dart`。启动只依赖本机 SQLite。Android 使用 sqflite，Windows 使用 SQLite FFI，Web 的开发入口使用随仓库附带的 SQLite WASM。界面在数据库成功打开后直接显示工作区。数据库错误提供重试。

新数据使用 `luna_v4.sqlite`。第一阶段的客户端缓存和 FastAPI 数据保持各自原有路径。通过旧客户端导出账号 JSON 后，可以在 V4 的「数据」页保存独立的只读存档。重复导入相同内容只保留一份。存档支持查看和重新导出，当前仍需补充迁移到实时任务、对话和人格表的映射，图片文件也需要单独迁移。

`legacy_main.dart` 保留第一阶段的 Flutter 入口。FastAPI、后台管理台和后端测试作为可选兼容路径保留。

V4 中各功能使用独立的数据库表。蓝牙控制器仅管理用户选中的连接和标准 GATT 电量。本地设备日志与 AI、积分、任务和计时隔离。
