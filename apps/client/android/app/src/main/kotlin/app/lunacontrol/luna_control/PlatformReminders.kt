package app.lunacontrol.luna_control

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import org.json.JSONObject
import java.util.TimeZone

internal object PlatformReminders {
    private const val PREF = "luna_reminders"
    private const val ALARM = "app.lunacontrol.luna_control.REMINDER"
    private const val CHANNEL = "luna_local_reminders"
    private val slotPattern = Regex("^(?:[01][0-9]|2[0-3]):[0-5][0-9]$")

    private fun prefs(context: Context) = context.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    fun allowed(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < 33 ||
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
            (Build.VERSION.SDK_INT < 26 || manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE)
    }

    fun enabled(context: Context): Boolean = prefs(context).getBoolean("enabled", false)

    private fun lastDay(context: Context, slot: String, zone: TimeZone): Int {
        val preferences = prefs(context)
        val older = preferences.getLong("last_$slot", 0L)
        val migrated = if (older > 0L) ReminderCalendar.dayOf(older, zone) else 0
        return preferences.getInt("last_day_$slot", migrated)
    }

    fun configure(context: Context, enabled: Boolean, slots: Map<*, *>) {
        require(slots.size <= 24)
        val approved = JSONObject()
        for ((slot, text) in slots) {
            require(slot is String && slotPattern.matches(slot))
            require(text is String && text.isNotBlank() && text.length <= 300)
            approved.put(slot, text)
        }
        check(prefs(context).edit().putBoolean("enabled", enabled)
            .putString("slots", approved.toString()).commit())
        schedule(context)
    }

    private fun alarm(context: Context, extras: ((Intent) -> Unit)? = null): PendingIntent {
        val intent = Intent(context, ReminderReceiver::class.java).setAction(ALARM)
        extras?.invoke(intent)
        return PendingIntent.getBroadcast(context, 70, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun schedule(context: Context) {
        val manager = context.getSystemService(AlarmManager::class.java)
        manager.cancel(alarm(context))
        if (!enabled(context) || !allowed(context)) return
        val slots = JSONObject(prefs(context).getString("slots", "{}") ?: "{}")
        val now = System.currentTimeMillis()
        val zone = TimeZone.getDefault()
        val next = slots.keys().asSequence().mapNotNull { slot ->
            if (!slotPattern.matches(slot)) return@mapNotNull null
            val due = ReminderCalendar.next(
                now, zone, slot.substring(0, 2).toInt(), slot.substring(3).toInt(),
                lastDay(context, slot, zone),
            )
            if (due > 0L) slot to due else null
        }.minByOrNull { it.second } ?: return
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.second, alarm(context) {
            it.putExtra("slot", next.first)
            it.putExtra("due", next.second)
        })
    }

    fun handle(context: Context, intent: Intent) {
        try {
            if (intent.action != ALARM || !enabled(context) || !allowed(context)) return
            val slot = intent.getStringExtra("slot") ?: return
            if (!slotPattern.matches(slot)) return
            val due = intent.getLongExtra("due", -1)
            val now = System.currentTimeMillis()
            val zone = TimeZone.getDefault()
            if (!ReminderCalendar.shouldDeliver(
                due, now, zone, slot.substring(0, 2).toInt(), slot.substring(3).toInt(),
                lastDay(context, slot, zone),
            )) return
            val preferences = prefs(context)
            val slots = JSONObject(preferences.getString("slots", "{}") ?: "{}")
            val body = slots.optString(slot)
            if (body.isBlank()) return
            if (post(context, 7000 + slot.replace(":", "").toInt(), "Luna Control", body)) {
                preferences.edit().putInt("last_day_$slot", ReminderCalendar.dayOf(due, zone))
                    .remove("last_$slot").apply()
            }
        } finally {
            schedule(context)
        }
    }

    @Suppress("DEPRECATION")
    fun post(context: Context, id: Int, title: String, text: String): Boolean {
        if (!allowed(context)) return false
        val manager = context.getSystemService(NotificationManager::class.java)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL, "Luna Control 本地提醒", NotificationManager.IMPORTANCE_DEFAULT,
            ))
            Notification.Builder(context, CHANNEL)
        } else {
            Notification.Builder(context)
        }
        val launch = PendingIntent.getActivity(context, 71,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return try {
            manager.notify(id, builder.setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(title).setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setContentIntent(launch).setAutoCancel(true).build())
            true
        } catch (_: SecurityException) {
            false
        }
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        PlatformReminders.handle(context, intent)
    }
}
