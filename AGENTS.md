# Luna Control

- Flutter 默认入口为本地优先的 V4 客户端，目标是 Android 和 Windows。第一阶段服务器与客户端兼容入口是可选的。
- 后端表结构变更使用 Alembic。客户端使用 SQLite。用 progress.json 和 docs/TEST_REPORT.md 记录实际通过的测试及待验证事项。
- AI 建议须经本地数据校验。订阅凭据使用平台安全存储。私人图库的原图和缩略图与任一 AI 请求隔离。
- 所有计时和积分均为软件功能。BLE 适配器只发现、连接、读取电量和断开。实体手动取物独立于软件。
- 验证蓝牙时使用模拟适配器。真实设备须由人在场明确选择后单独测试。
- 后端业务测试位于 backend/tests，客户端检查命令在 README.md。
