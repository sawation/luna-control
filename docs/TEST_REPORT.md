# 测试报告

| 范围 | 检查结果 |
| --- | --- |
| 第一阶段后端兼容 | `.venv/bin/python -m pytest -q backend/tests`，5 项通过。 |
| Flutter 静态分析 | Flutter 3.50.1 / Dart 3.14，`flutter analyze --no-pub` 无问题。 |
| Flutter 自动化 | `flutter test --no-pub --reporter expanded` 45 项通过。实际操作 Android 作息页，模拟原生资格确认，选中第三方媒体应用，验证必要应用的覆盖选项禁用，再点击安全退出并确认每日额度独立。Windows 横幅和原生回调替身测试继续通过。 |
| 浏览器端到端 | `flutter build web --no-pub --no-web-resources-cdn` 成功。Chromium 禁止所有外部请求后，在 390 / 1280 像素分别打开本地首页、查看任务和备份入口并接入模拟设备，显示 78% 电量。桌面尺寸完成 N1 题库导入及订正、时间池和用量图、额外时间审批预览、工作日作息实例、角色卡导入采用与导出验证，以及加密学习资料交换。 |
| Android 前台事件算法 | 用 JDK 21 和 `scripts/test-android-timeline.sh` 运行 Java 构造事件，通过锁屏、屏幕关闭、后台事件、暂停和关机验证。UsageStatsManager 的实体设备验证待做。 |
| Android 原生组件编译 | 项目 Kotlin 源码使用 Android SDK 36 和 Flutter 3.50.1 Android embedding 通过编译，资源通过 `aapt2 compile`。NDK r28b 另行构建 JNI 依赖并确认产物为 Android ARM64 ELF。 |
| Android 12 作息策略 | 前台识别、应用分类及使用事件读取使用经官方校验的 SDK 31 编译。Kotlin JVM 测试覆盖音视频类别、系统和必要应用排除、未知及多重前台、对话框类名不匹配、锁屏和灭屏事件、自动到期以及写入数据库前立即本地退出。`setFitInsetsTypes` 与 `setFitInsetsIgnoringVisibility` 在 SDK 31 验证可用。MIUI 原生覆盖及权限行为待实机。 |
| Android APK | 先前的常规构建受 Gradle 缓存和 Flutter Maven HTTP 403 限制。后续使用已缓存引擎和单 ABI 工具链实际完成 Gradle Release 构建。内部测试 APK `4.0.0-dev.1` 已交付。Android Debug 证书的 v2 签名、包名、ARM64 ELF、ZIP 完整性和 16 KiB 对齐通过。小米真机安装待验证。 |
| Windows 原生组件编译 | 使用 MinGW-w64 GCC 12、GNU assembler 和同版本 Flutter Windows 头文件，把作息窗口、前台采样和 Flutter 入口桥接编译为 x64 COFF 对象。Windows 插件链接、窗口交互、实际 EXE 和安装待验证。 |
| Windows 打包脚本 | 官方 PowerShell 7.4.13 在 Linux 验证合成 x64 和 ARM64 测试目录。生成的 ZIP 保留插件 DLL，归档字节、CRC 和 SHA-256 一致。错误的 x86 标识以及 EXE 与插件 DLL 架构不一致均被拒绝。 [PowerShell 发行版本](https://github.com/PowerShell/PowerShell/releases/tag/v7.4.13) |
| Windows 软限额 | Flutter 平台通道替身验证拖长采样不计时、托盘不可用时 Luna 仍提示、切回 Luna 后提醒保留、手动解除、仅关闭提示、跨日及改绑时间池不会误解除。Windows 原生托盘行为待实机验证。 |
| 平台提醒 | Java 测试覆盖时区变化后的旧闹钟、同一日期与时间段的去重、夏令时跳过不存在的时间及过期提醒。Android Kotlin 桥接通过单独编译。Flutter 平台替身验证 Android 拒绝通知后仍记录本地提醒，以及 Windows 同一日期与时间段只排一次系统提醒。Windows 托盘范围调整通过 MinGW-w64 编译。 |
| 离线学习资料交换 | 两个独立 SQLite 工作区完成加密导出及合并。验证重复导入幂等、不同答案保留接收端题目、已有答题及进度保留、交换包只有允许的文字字段。 |
| 备份与图库保护 | 五项普通备份和图库测试通过。验证普通备份恢复至后段发现无效字段时全部回滚；未知设备设置不传入；口令验证失败后图库为空；图库恢复保持单次观看状态，以及已删除图片的奖励编号。 |
| 本地系统提醒、限额和原图确认 | Windows 托盘、Android 后台提醒、无障碍限额和真实系统删除确认等行为均需在对应系统上验证。未操作真实相册文件。 |
| 实际 ChatGPT / Grok 推理 | 未发送模型请求。ChatGPT 原生账号授权和 Grok 接入资格均待验证。 |
| 真实蓝牙与截图保护 | 未访问物理设备，待用户授权下实测。 |

如需复现实机流程，见 [平台测试清单](PLATFORM_TESTS.md)。

## 浏览器复现

从 `apps/client` 运行 `flutter build web --no-web-resources-cdn`。启动本地静态文件服务器 `python3 -m http.server 7357 --bind 127.0.0.1 --directory apps/client/build/web`，该命令从仓库根目录运行。准备 Playwright 与 Chromium 后执行 `node scripts/smoke-web.cjs`。脚本会将 390 和 1280 像素的首页以及桌面用量、作息、角色对话截图保存到 `.local`。

## 新增作息及角色模块

- 作息核心的 3 个 SQLite 测试通过，包含 `America/New_York` 本地时区、跨午夜、工作日/周末、临休和安全应用排除、真正关闭并重开数据库、两类冷静期、取消、边界、独立安全退出及与每日额度互不解除。
- 角色对话与既有聊天的 8 项自动化通过。覆盖固定中文场景的开关、受限 JSON 文本组装、明确认可的示例按场景检索、消息删除时撤除示例、V2/V3 JSON 与 PNG 互通、过大/嵌套和截断的拒绝。未用外部真实模型对比。
- 平台接入后的 11 项聚焦测试通过，覆盖 Windows 在日用量关闭时仍可以触发作息提示、切换焦点后解除、提前提醒去重及未授权时零模型调用、错误或额度不足时保留缓存。Android Kotlin 单独编译通过。Windows 及 MIUI 实机行为待验证。
- 安全退出位置调整后的 Kotlin 源码重新编译通过。验证了普通备份还原角色和用户风格、旧备份的默认状态，按模型隔离风格，以及日结默认不含作息次数。开启后按额度日统计，且不会纳入自愿填写的理由。
