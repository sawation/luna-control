# 阻塞与验证依赖

- 官方 Flutter SDK 直连返回 HTTP 403。已从允许的包注册表取得并校验 Flutter 3.50.1 容器层，与官方 Git tag 和引擎修订一致。客户端测试和 Web 构建已可执行。Android 完整 Gradle 构建还需要 Flutter Maven 源。
- Android 使用官方 NDK 28.2.13676358 的 ARM64 工具与头库完成编译器验证。Gradle 先后在 `:bluetooth_low_energy_android` 和 `:flutter_secure_storage` 的依赖转换时耗尽磁盘，第二次使用单 worker。转换目录为 `$GRADLE_USER_HOME/caches/9.5.0/transforms`，重试后生成的可再生转换已清理。续接检查时工作区和临时目录同在 7.9 GiB 的文件系统，可用约 847 MiB。官方 Maven 的 Flutter embedding 与 ARM64 调试 POM 均返回 HTTP 403。本轮跳过整包重试，V4 APK 待在空间和官方仓库访问都具备的主机构建。
- Windows 前台采样、托盘、原图确认和 Flutter 窗口桥接已通过 MinGW-w64 交叉编译。安装包和系统实测需要带 C++ 桌面工作负载及 Windows SDK 的 Windows 主机。提供 `scripts/build-windows.ps1`。
- ChatGPT 的原生授权、账号模型、额度和真实推理需由所有者通过官方界面操作。软件只在明确确认订阅用量设置并预览本次内容之后发送文本。
- Grok 官方定价列出订阅 API 权益，当前缺少 Luna Control 专用且允许订阅推理的官方客户端注册方式及计费边界验证。保留独立状态，手动入口可用。
- 小米 11 MIUI 13、应用前台采集、截图保护和蓝牙连接要在实体设备实测。原生端在验证前标记为已实现、尚未实测。

可使用 [安装与实机验收流程](PLATFORM_TESTS.md) 一次处理 Android/Windows 和实体设备验证。ChatGPT 授权由所有者在程序内发起并在系统浏览器完成。可先检查账号的 credits 设置，再对合成文字试一次流式回复，记下授权、模型、用量及撤销的实际结果。Grok 保留手动入口，待官方确认 Luna Control 客户端资格及订阅扣额方式后单独验证。账号凭据、真实相册和个人对话无需交给开发者。
