package app.lunacontrol.luna_control

import android.app.usage.UsageEvents

internal data class ForegroundActivity(val app: String, val activity: String)

/** Independent corroboration for a window-state event, including multi-resume. */
internal class BedtimeForeground {
    private val resumed = mutableSetOf<ForegroundActivity?>()
    private var ambiguous = false

    fun event(type: Int, app: String?, activity: String?) {
        val component = if (app.isNullOrBlank() || activity.isNullOrBlank()) {
            null
        } else {
            ForegroundActivity(app, activity)
        }
        when (type) {
            UsageEvents.Event.ACTIVITY_RESUMED -> {
                if (!resumed.add(component)) ambiguous = true
            }
            UsageEvents.Event.ACTIVITY_PAUSED, UsageEvents.Event.ACTIVITY_STOPPED -> {
                if (component != null) resumed.remove(component)
            }
            UsageEvents.Event.KEYGUARD_SHOWN, UsageEvents.Event.SCREEN_NON_INTERACTIVE,
            UsageEvents.Event.DEVICE_SHUTDOWN, UsageEvents.Event.DEVICE_STARTUP -> {
                resumed.clear()
                ambiguous = false
            }
        }
    }

    fun matches(expected: ForegroundActivity): Boolean = !ambiguous && resumed.singleOrNull() == expected
}

internal class BedtimeOverlaySession {
    @Volatile private var escaped: String? = null

    fun escape(key: String) {
        escaped = key
    }

    fun lease(key: String, endsAt: Long, now: Long): Long =
        if (key == escaped) 0 else (endsAt - now).coerceIn(0, 6500L)
}
