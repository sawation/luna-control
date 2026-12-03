# 测试报告

| 范围 | 结果 | 验证方式 |
| --- | --- | --- |
| 基线 `52a8995` 后端工作流 | 5 项通过 | `.venv/bin/python -m pytest -q backend/tests` |
| V4 启动与旧数据存档 | 已编写测试，Flutter 引擎下载待确认 | SQLite FFI 和 390 × 844 界面测试，见 `local_startup_test.dart` |
| Android / Windows 安装包与原生系统功能 | 等待构建和平台验证 | 见 BLOCKERS.md |
| 真实 AI 授权、扣额及推理 | 等待官方入口和用户授权 | 无真实账号测试 |
| 真实蓝牙及小米 11 | 等待设备验证 | 无实机测试 |
