# 测试报告

| 范围 | 检查结果 |
| --- | --- |
| 第一阶段后端兼容 | `.venv/bin/python -m pytest -q backend/tests`，5 项通过。 |
| Flutter 静态分析 | Flutter 3.50.1 / Dart 3.14，`flutter analyze --no-pub` 无问题。 |
| Flutter 自动化 | `flutter test --no-pub` 23 项通过。覆盖本地启动、旧版存档、聊天和人格、计时和任务奖励、应用配额账本、图库和普通加密备份、SIWC 协议、模拟 BLE。 |
| 浏览器端到端 | `flutter build web --no-pub --no-web-resources-cdn` 成功。Chromium 在所有外部请求禁用时，390 / 1280 像素均打开本地首页、查看任务与备份入口并从设备页连接模拟设备，显示 78% 电量。 |
| Android 前台事件算法 | Java 构造事件验证锁屏、屏幕关闭、后台事件、暂停和关机。当前环境用 Eclipse Java Compiler 运行，复现脚本默认使用 `javac`。未在实体 MIUI 上运行 UsageStatsManager。 |
| 原生 Android 构建 | Gradle 启动并获取依赖，NDK 解压遇到磁盘不足，未生成 APK。 |
| Windows 原生构建 | 当前为 Linux 环境。提供可复现 PowerShell 脚本，实际 EXE 待验证。 |
| 实际 ChatGPT / Grok 推理 | 未发送模型请求。ChatGPT 原生账号授权和 Grok 接入资格均待验证。 |
| 真实蓝牙与截图保护 | 未访问物理设备，待用户授权下实测。 |

如需复现实机流程，见 [平台测试清单](PLATFORM_TESTS.md)。

## 浏览器复现

从 `apps/client` 运行 `flutter build web --no-web-resources-cdn`。启动本地静态文件服务器 `python3 -m http.server 7357 --bind 127.0.0.1 --directory apps/client/build/web`，该命令从仓库根目录运行。准备 Playwright 与 Chromium 后执行 `node scripts/smoke-web.cjs`。脚本会把宽度为 390 和 1280 像素的实际首页截图保存到 `.local`。
