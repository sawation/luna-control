# V4 本地架构

Flutter 默认入口为 `apps/client/lib/main.dart`。启动只依赖本机 SQLite。Android 使用 sqflite，Windows 使用 SQLite FFI，开发测试的 Web 入口使用随仓库附带的 SQLite WASM。手机底栏使用五个主入口，桌面使用侧栏。

V4 使用 `luna_v4.sqlite`。第一阶段的客户端缓存和 FastAPI 数据保持原有路径。旧客户端导出的账号 JSON 可以在 V4 数据页保存成独立只读存档。迁移按原始标识去重。对话文字、任务、人格、任务审核和积分流水可复制到 V4。旧积分流水影响首页余额，历史审核只读。旧版媒体文件需单独备份。`legacy_main.dart` 提供可选旧版入口。

统一 `AIProvider` 从本地读取最近对话和相关记忆。ChatGPT 本机 OAuth 使用系统浏览器、官方授权端点、loopback 回调和系统安全存储。Grok 入口保留官方接入阻塞状态。手动和模拟模式本地可用。普通 AI 请求目前仅接收用户预览的文本。

角色对话层从 SQLite 读取场景和明确认可的示例，在固定预算内组合风格、人格和相关记忆。模型风格按提供方与所选模型保存。Character Card、SKILL.md 和示例只作为风格资料。设置和示例随普通加密备份保存。

任务、计划、娱乐用量、图片奖励均由 SQLite 台账保存。审核、奖励发放和去重采用事务，图库图片按块加密。普通备份和图库备份使用不同文件格式与口令加密，不含平台密钥。桌面使用时间为相邻采样估计，Android 由系统 UsageEvents 回放。可选游戏限额由 Android 无障碍事件和本机 SQLite 台账判断，Windows 额度由前台采样与系统托盘通知配合。Android 使用 AlarmManager 调度本地通知，Windows 提醒在运行或最小化状态工作。设备日志独立于所有 AI 和任务功能。

听力题音频用 `study_audio` 按题目 ID 保存，每段数据至多 64 KiB，以适应 Android SQLite 单行读取限制。导入及恢复会核验 PCM WAV 格式，替换使用事务。Flutter 在用户点击后将音频字节交给 Android MediaPlayer、Windows WinMM 或 Web Audio 元素，关闭练习或离开前台会清理播放。 [Android MediaDataSource](https://developer.android.com/reference/android/media/MediaDataSource) · [Microsoft PlaySound WAV 文档](https://learn.microsoft.com/en-us/windows/win32/multimedia/using-playsound-to-play-waveform-audio-files) · [HTMLMediaElement.play](https://developer.mozilla.org/en-US/docs/Web/API/HTMLMediaElement/play)

作息控制使用本机每周日程、冷静期与解除台账。每日额度和作息分别决定是否提醒及是否解除。晚安话经用户按次确认后生成并缓存，定时和安全退出由本地计算。用户可选择将普通解除申请和解除次数加入本地日结。

Windows 作息面板仅在当前选定娱乐窗口的可用区域显示，接受本地调度的短期续期。失去焦点、进入安全桌面、时段结束或续期停止时收起。原生安全退出先移除面板，再交 SQLite 核对所选应用、时段及白名单状态。Windows 前台采样和窗口定位使用系统公开接口。 [Windows 前台窗口](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getforegroundwindow) · [Windows 窗口定位](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setwindowpos)

Android 作息继续使用现有无障碍服务以及已授予的使用情况访问。需要当前窗口事件对应已声明活动，并与唯一的本机活动恢复记录一致。第三方音频和视频使用不获取输入焦点的顶部面板，保留系统栏。前台证据不足、权限失效、结束时间到达或续期中断时放行。安全退出先清除当前提示，再写入本次作息解除。 [Android 应用分类](https://developer.android.com/reference/android/content/pm/ApplicationInfo#CATEGORY_VIDEO) · [Android 使用事件](https://developer.android.com/reference/android/app/usage/UsageEvents.Event#ACTIVITY_RESUMED)
