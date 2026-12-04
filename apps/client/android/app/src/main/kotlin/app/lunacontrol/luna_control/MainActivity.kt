package app.lunacontrol.luna_control

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val usageWorker = Executors.newSingleThreadExecutor()
    private val vaultSources by lazy { VaultSources(this) }
    private val listeningAudio = ListeningAudio()

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun onPause() {
        listeningAudio.stop()
        super.onPause()
    }

    override fun onDestroy() {
        listeningAudio.stop()
        vaultSources.close()
        usageWorker.shutdown()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!vaultSources.activityResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private var notificationPermission: MethodChannel.Result? = null

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 801) {
            notificationPermission?.success(PlatformReminders.allowed(this))
            notificationPermission = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/listening_audio")
            .setMethodCallHandler { call, result -> listeningAudio.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/vault_sources")
            .setMethodCallHandler { call, result -> vaultSources.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/privacy")
            .setMethodCallHandler { call, result ->
                val enable = call.arguments as? Boolean
                if (call.method != "secureWindow" || enable == null) {
                    result.notImplemented()
                } else {
                    val flag = WindowManager.LayoutParams.FLAG_SECURE
                    if (enable) window.addFlags(flag) else window.clearFlags(flag)
                    result.success(true)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/reminders")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "capability" -> result.success(mapOf(
                            "allowed" to PlatformReminders.allowed(this),
                            "enabled" to PlatformReminders.enabled(this),
                        ))
                        "permission" -> {
                            if (PlatformReminders.allowed(this) || Build.VERSION.SDK_INT < 33) {
                                result.success(PlatformReminders.allowed(this))
                            } else if (notificationPermission != null) {
                                result.error("request", "已有通知权限请求", null)
                            } else {
                                notificationPermission = result
                                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 801)
                            }
                        }
                        "configure" -> {
                            val slots = call.argument<Map<*, *>>("slots") ?: error("missing slots")
                            val enable = call.argument<Boolean>("enabled") ?: false
                            PlatformReminders.configure(this, enable, slots)
                            result.success(null)
                        }
                        "showBedtime" -> {
                            val body = call.argument<String>("body")
                            if (body != null && body.length <= 300 && PlatformReminders.enabled(this)) {
                                PlatformReminders.post(this, 7954, "Luna Control", body)
                            }
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("reminder", "无法更新系统提醒", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/usage")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "granted" -> result.success(UsageAccess.granted(this))
                        "takeBedtimeRequest" -> {
                            val open = intent.getBooleanExtra("luna_open_bedtime", false)
                            if (open) intent.removeExtra("luna_open_bedtime")
                            result.success(open)
                        }
                        "settings" -> {
                            startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                            result.success(null)
                        }
                        "apps" -> result.success(UsageAccess.apps(this))
                        "bedtimeApps" -> {
                            val apps = (call.arguments as? List<*>)?.filterIsInstance<String>().orEmpty()
                            usageWorker.execute {
                                val eligible = apps.filter { BedtimeApplications.kind(this, it) != null }
                                runOnUiThread { result.success(eligible) }
                            }
                        }
                        "limitAvailable" -> result.success(Build.VERSION.SDK_INT >= 26)
                        "limitRunning" -> result.success(UsageLimitService.running)
                        "limitPermission" -> {
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            result.success(null)
                        }
                        "slices" -> {
                            val start = call.argument<Number>("from")?.toLong()
                            val until = call.argument<Number>("to")?.toLong()
                            if (start == null || until == null) {
                                result.error("range", "时间范围无效", null)
                            } else {
                                usageWorker.execute {
                                    try {
                                        val data = UsageAccess.slices(this, start, until)
                                        runOnUiThread { result.success(data) }
                                    } catch (_: Exception) {
                                        runOnUiThread { result.error("usage", "系统使用情况数据暂不可用", null) }
                                    }
                                }
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (exception: Exception) {
                    result.error("usage", "系统使用情况数据暂不可用", null)
                }
            }

    }
}
