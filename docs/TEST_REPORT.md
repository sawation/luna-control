# 测试报告

| 范围 | 检查结果 |
| --- | --- |
| 第一阶段后端兼容 | `.venv/bin/python -m pytest -q backend/tests`，5 项通过。 |
| Flutter 静态分析 | Flutter 3.50.1 / Dart 3.14，`flutter analyze --no-pub` 无问题。 |
| Flutter 自动化 | `flutter test --no-pub` 25 项通过。覆盖本地启动、旧版存档、聊天和人格、计时和任务奖励、应用配额账本、图库和普通加密备份、SIWC 协议及模拟 BLE。本轮新增源图删除候选项验证及 Windows 额度提醒、手动解除模拟。 |
| 浏览器端到端 | `flutter build web --no-pub --no-web-resources-cdn` 成功。Chromium 在所有外部请求禁用时，390 / 1280 像素均打开本地首页、查看任务与备份入口并从设备页连接模拟设备，显示 78% 电量。 |
| Android 前台事件算法 | 用 JDK 21 和 `scripts/test-android-timeline.sh` 运行 Java 构造事件，通过锁屏、屏幕关闭、后台事件、暂停和关机验证。UsageStatsManager 的实体设备验证待做。 |
| Android 原生组件编译 | 项目 Kotlin 源码使用 Android SDK 36 和 Flutter 3.50.1 Android embedding 通过编译，资源通过 `aapt2 compile`。NDK r28b 另行构建 JNI 依赖并确认产物为 Android ARM64 ELF。 |
| Android APK | Gradle 越过 NDK 解压后，在 `:bluetooth_low_energy_android` 转换依赖时耗尽云端磁盘。直连官方 Flutter Maven 另外返回 HTTP 403。本轮未生成 V4 APK。仓库提供 `scripts/build-android-arm64.sh`。 |
| Windows 原生构建 | 当前为 Linux 环境。提供可复现 PowerShell 脚本，实际 EXE 待验证。 |
| 本地系统提醒、限额和原图确认 | Windows 托盘、Android 后台提醒、无障碍限额和真实系统删除确认等行为均需在对应系统上验证。未操作真实相册文件。 |
| 实际 ChatGPT / Grok 推理 | 未发送模型请求。ChatGPT 原生账号授权和 Grok 接入资格均待验证。 |
| 真实蓝牙与截图保护 | 未访问物理设备，待用户授权下实测。 |

如需复现实机流程，见 [平台测试清单](PLATFORM_TESTS.md)。

## 浏览器复现

从 `apps/client` 运行 `flutter build web --no-web-resources-cdn`。启动本地静态文件服务器 `python3 -m http.server 7357 --bind 127.0.0.1 --directory apps/client/build/web`，该命令从仓库根目录运行。准备 Playwright 与 Chromium 后执行 `node scripts/smoke-web.cjs`。脚本会把宽度为 390 和 1280 像素的实际首页截图保存到 `.local`。
