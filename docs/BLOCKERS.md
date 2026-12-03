# 阻塞与验证依赖

- 官方 Flutter SDK 直连返回 HTTP 403。已从允许的包注册表取得并校验 Flutter 3.50.1 容器层，与官方 Git tag 和引擎修订一致。客户端测试和 Web 构建已可执行，无需处理此前的域名设置请求。
- Android 的 JDK 运行时、Gradle 9.5.0、SDK Platform 36、Build Tools 36.0.0 已能调用。APK 构建停在 NDK 28.2.13676358 解压，云机器返回 `No space left on device`。当前没有 V4 APK。
- Windows 安装包需要带 C++ 桌面工作负载及 Windows SDK 的 Windows 主机。提供 `scripts/build-windows.ps1`。
- ChatGPT 的原生授权、账号模型、额度和真实推理需由所有者通过官方界面操作。软件只在明确确认订阅用量设置并预览本次内容之后发送文本。
- Grok 官方定价列出订阅 API 权益，当前缺少 Luna Control 专用且允许订阅推理的官方客户端注册方式及计费边界验证。保留独立状态，手动入口可用。
- 小米 11 MIUI 13、应用前台采集、截图保护和蓝牙连接要在实体设备实测。原生端在验证前标记为已实现、尚未实测。
