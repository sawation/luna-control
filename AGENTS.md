# Luna Control

- Flutter 共用 Android、Windows 和 Web 客户端。FastAPI 负责账号、数据、事件和管理页。
- 修改表结构时添加 Alembic 迁移。用 progress.json 记录已验证的平台及未完成事项。
- 所有计时和积分均为软件功能。BLE 适配器只发现、连接、读取电量和断开。实体手动取物独立于软件。
- 验证蓝牙时使用模拟适配器。真实设备须由人在场明确选择后单独测试。
- 后端业务测试位于 backend/tests，客户端检查命令在 README.md。