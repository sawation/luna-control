package app.lunacontrol.luna_control

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Process

internal object UsageAccess {
    fun granted(context: Context): Boolean {
        val ops = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        @Suppress("DEPRECATION")
        return ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(),
            context.packageName) == AppOpsManager.MODE_ALLOWED
    }

    @Suppress("DEPRECATION")
    fun apps(context: Context): List<Map<String,String>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return context.packageManager.queryIntentActivities(intent, 0)
            .filter { it.activityInfo.packageName != context.packageName &&
                it.activityInfo.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM == 0 }
            .map { mapOf("id" to it.activityInfo.packageName,
                "name" to it.loadLabel(context.packageManager).toString()) }
            .distinctBy { it["id"] }.sortedBy { it["name"] }
    }

    fun slices(context:Context, from:Long, until:Long): List<Map<String, Any>> {
        require(from >= 0 && until >= from && until - from <= 172800001L)
        check(granted(context)) { "缺少使用情况访问权限" }
        val usage = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val events = usage.queryEvents(maxOf(0L, from - 6*3600000L), until)
            ?: error("使用记录暂不可用")
        val timeline = ForegroundTimeline(from, until)
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            timeline.event(event.eventType,event.timeStamp,event.packageName,event.className)
        }
        return timeline.finish()
    }

    fun confirmsForeground(context: Context, candidate: ForegroundActivity, now: Long): Boolean {
        if (!granted(context)) return false
        val usage = context.getSystemService(UsageStatsManager::class.java) ?: return false
        val events = usage.queryEvents(maxOf(0L, now - 2 * 60 * 60 * 1000L), now) ?: return false
        val state = BedtimeForeground()
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            if (!events.getNextEvent(event)) return false
            state.event(event.eventType, event.packageName, event.className)
        }
        return state.matches(candidate)
    }
}
