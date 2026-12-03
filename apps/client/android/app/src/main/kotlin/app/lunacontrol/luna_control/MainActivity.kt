package app.lunacontrol.luna_control

import android.content.Intent
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "luna/usage")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "granted" -> result.success(UsageAccess.granted(this))
                        "settings" -> {
                            startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                            result.success(null)
                        }
                        "apps" -> result.success(UsageAccess.apps(this))
                        "slices" -> {
                            val start = call.argument<Number>("from")?.toLong()
                            val until = call.argument<Number>("to")?.toLong()
                            if (start == null || until == null) {
                                result.error("range", "时间范围无效", null)
                            } else {
                                result.success(UsageAccess.slices(this, start, until))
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
