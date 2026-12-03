package app.lunacontrol.luna_control

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var sourceRemoval: VaultSourceRemoval? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val messenger = engine.dartExecutor.binaryMessenger
        sourceRemoval = VaultSourceRemoval(this,messenger)
        MethodChannel(messenger, "luna/privacy").setMethodCallHandler { call, result ->
            if (call.method == "secure" && call.arguments is Boolean) {
                if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                result.success(true)
            } else result.notImplemented()
        }
        MethodChannel(messenger,"luna/usage").setMethodCallHandler { call,result ->
            try {
                when(call.method) {
                    "status" -> result.success(mapOf("allowed" to UsageAccess.granted(this),
                        "observer" to (LimitReminder.instance != null), "platform" to "android"))
                    "permission" -> { startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)); result.success(null) }
                    "observerSettings" -> { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(null) }
                    "apps", "slices" -> worker.execute {
                        try {
                            val value: Any = if(call.method == "apps") UsageAccess.apps(this)
                            else UsageAccess.slices(this,call.argument<Number>("from")!!.toLong(),
                                call.argument<Number>("to")!!.toLong())
                            runOnUiThread {result.success(value)}
                        } catch (e: Exception) { runOnUiThread { result.error("usage",e.localizedMessage,null) } }
                    }
                    "rules" -> {
                        val prefs=getSharedPreferences("luna_usage",MODE_PRIVATE)
                        prefs.edit().putString("rules", call.arguments as String).apply()
                        LimitReminder.instance?.refresh()
                        result.success(null)
                    }
                    "releases" -> {
                        val prefs=getSharedPreferences("luna_usage",MODE_PRIVATE)
                        result.success(prefs.all.filterKeys { it.startsWith("release:") })
                    }
                    else -> result.notImplemented()
                }
            } catch(e:Exception) { result.error("usage",e.localizedMessage,null) }
        }
    }

    @Deprecated("Used for system deletion consent")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        if (sourceRemoval?.onActivityResult(requestCode,resultCode) != true) {
            super.onActivityResult(requestCode,resultCode,data)
        }
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }
}
