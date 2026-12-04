package app.lunacontrol.luna_control

import android.database.sqlite.SQLiteDatabase
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** Native read path for the same local schedule used by the Flutter editor. */
internal object BedtimeLimits {
    data class Window(val key: String, val endsAt: Long, val note: String, val progress: String)
    private data class Period(val key: String, val endsAt: Long)

    fun active(db: SQLiteDatabase, app: String, now: Long): Window? {
        val period = activePeriod(db, app, now) ?: return null
        val note = db.rawQuery("SELECT body FROM bedtime_note WHERE session=?", arrayOf(period.key))
            .use { if (it.moveToFirst()) it.getString(0) else "今天的事可以到这里。先休息，明天再接着来。" }
        val date = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault()).toLocalDate()
        val counts = db.rawQuery(
            """SELECT category,COUNT(*),SUM(CASE WHEN state='done' THEN 1 ELSE 0 END)
               FROM local_task WHERE day=? AND state<>'cancelled' AND category IN ('study','fitness')
               GROUP BY category ORDER BY category DESC""", arrayOf(date.toString()),
        ).use { rows -> buildList {
            while (rows.moveToNext()) {
                val label = if (rows.getString(0) == "study") "学习" else "运动"
                add("$label ${rows.getInt(2)} / ${rows.getInt(1)}")
            }
        }.joinToString(" · ") }
        return Window(period.key, period.endsAt, note, counts)
    }

    private fun activePeriod(db: SQLiteDatabase, app: String, now: Long): Period? {
        val selected = db.rawQuery(
            """SELECT 1 FROM bedtime_target t JOIN bedtime_settings s ON s.id=1
               JOIN usage_app a ON a.id=t.app
               WHERE t.app=? AND t.exempt=0 AND s.enabled=1""", arrayOf(app),
        ).use { it.moveToFirst() }
        if (!selected) return null
        val zone = ZoneId.systemDefault()
        val local = Instant.ofEpochMilli(now).atZone(zone)
        for (offset in listOf(0L, 1L)) {
            val day = local.toLocalDate().minusDays(offset)
            val rule = db.rawQuery(
                """SELECT start_minute,end_minute FROM bedtime_rule
                  WHERE weekday=? AND NOT EXISTS(SELECT 1 FROM bedtime_rest WHERE date=?)""",
                arrayOf(day.dayOfWeek.value.toString(), day.toString()),
            ).use { if (it.moveToFirst()) it.getInt(0) to it.getInt(1) else null } ?: continue
            val (start, end) = rule
            val startsAt = day.atTime(start / 60, start % 60).atZone(zone).toInstant().toEpochMilli()
            val endDay = if (end < start) day.plusDays(1) else day
            val endsAt = endDay.atTime(end / 60, end % 60).atZone(zone).toInstant().toEpochMilli()
            if (now < startsAt || now >= endsAt) continue
            val key = "$day:$start:$end"
            val released = db.rawQuery("SELECT 1 FROM bedtime_release WHERE session=?", arrayOf(key))
                .use { it.moveToFirst() }
            return if (released) null else Period(key, endsAt)
        }
        return null
    }

    fun safetyExit(db: SQLiteDatabase, app: String, expected: Window, now: Long) {
        db.beginTransaction()
        try {
            val current = activePeriod(db, app, now)
            if (current?.key != expected.key || current.endsAt != expected.endsAt) return
            db.execSQL("INSERT INTO bedtime_release(session,mode) VALUES(?,'safety_exit')", arrayOf(expected.key))
            db.execSQL("DELETE FROM bedtime_pending WHERE session=?", arrayOf(expected.key))
            db.execSQL("INSERT INTO bedtime_audit(session,action,recorded) VALUES(?,'safety_exit',?)",
                arrayOf<Any>(expected.key, now))
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun takeWarning(db: SQLiteDatabase, now: Long): String? {
        db.beginTransaction()
        try {
            val lead = db.rawQuery("SELECT lead FROM bedtime_settings WHERE id=1 AND enabled=1", null)
                .use { if (it.moveToFirst()) it.getInt(0) else 0 }
            if (lead < 1) return null
            val zone = ZoneId.systemDefault()
            val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
            for (offset in 0L..1L) {
                val day = today.plusDays(offset)
                val rule = db.rawQuery(
                    """SELECT start_minute,end_minute FROM bedtime_rule
                      WHERE weekday=? AND NOT EXISTS(SELECT 1 FROM bedtime_rest WHERE date=?)""",
                    arrayOf(day.dayOfWeek.value.toString(), day.toString()),
                ).use { if (it.moveToFirst()) it.getInt(0) to it.getInt(1) else null } ?: continue
                val start = day.atTime(rule.first / 60, rule.first % 60).atZone(zone)
                val ahead = start.toInstant().toEpochMilli() - now
                if (ahead <= 0 || ahead > lead * 60000L) continue
                val key = "$day:${rule.first}:${rule.second}"
                val sent = db.rawQuery("SELECT 1 FROM bedtime_audit WHERE session=? AND action='warning' LIMIT 1",
                    arrayOf(key)).use { it.moveToFirst() }
                if (sent) return null
                db.execSQL("INSERT INTO bedtime_audit(session,action,recorded) VALUES(?,'warning',?)",
                    arrayOf<Any>(key, now))
                db.setTransactionSuccessful()
                return "作息将在 ${start.format(DateTimeFormatter.ofPattern("HH:mm"))} 开始。"
            }
            return null
        } finally {
            db.endTransaction()
        }
    }
}
