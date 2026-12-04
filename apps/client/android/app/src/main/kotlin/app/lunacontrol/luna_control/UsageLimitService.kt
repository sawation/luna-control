package app.lunacontrol.luna_control

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.text.TextUtils
import android.view.Gravity
import android.view.WindowInsets
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.Executors

/** Opt-in bedtime and game quota overlays using the same local service. */
class UsageLimitService : AccessibilityService() {
    companion object {
        @Volatile var running = false
            private set
        private const val DB = "luna_v4.sqlite"
        private const val REFRESH_MS = 4000L
    }

    private data class Limit(
        val pool: String,
        val title: String,
        val day: String,
        val baseMinutes: Long,
        val allowedMillis: Long,
        val usedMillis: Long,
    )
    private data class ObservedWindow(val component: ForegroundActivity, val windowId: Int)

    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var foreground: ObservedWindow? = null
    private var overlay: LinearLayout? = null
    private var displayed: Limit? = null
    private var displayedBedtime: BedtimeLimits.Window? = null
    private val bedtimeSession = BedtimeOverlaySession()
    private var bedtimeRemaining: TextView? = null
    private var busy = false
    private var lastWarningCheck = -30000L
    private val windowManager by lazy { getSystemService(WindowManager::class.java) }
    private val expiredOverlay = Runnable { hide() }
    private val tick = object : Runnable {
        override fun run() {
            warnBeforeBedtime()
            refresh()
            if (running) handler.postDelayed(this, REFRESH_MS)
        }
    }

    private fun warnBeforeBedtime() {
        val clock = SystemClock.elapsedRealtime()
        if (worker.isShutdown || clock - lastWarningCheck < 30000L ||
            !PlatformReminders.enabled(this) || !PlatformReminders.allowed(this)) return
        lastWarningCheck = clock
        worker.execute {
            try {
                val message = SQLiteDatabase.openDatabase(getDatabasePath(DB).path, null, SQLiteDatabase.OPEN_READWRITE)
                    .use { BedtimeLimits.takeWarning(it, System.currentTimeMillis()) }
                if (message != null) handler.post {
                    if (running && PlatformReminders.enabled(this)) {
                        PlatformReminders.post(this, 7954, "Luna Control", message)
                    }
                }
            } catch (_: Exception) {
                // The schedule may not have been created on this device yet.
            }
        }
    }

    override fun onServiceConnected() {
        running = true
        handler.removeCallbacks(tick)
        handler.post(tick)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val app = event.packageName?.toString()
        val activity = event.className?.toString()
        if (app == packageName && activity != MainActivity::class.java.name && overlay != null) return
        val next = if (!app.isNullOrBlank() && !activity.isNullOrBlank() && event.windowId >= 0) {
            ObservedWindow(ForegroundActivity(app, activity), event.windowId)
        } else null
        if (next == foreground) return
        foreground = next
        hide()
        refresh()
    }

    override fun onInterrupt() {
        foreground = null
        hide()
    }

    override fun onDestroy() {
        running = false
        handler.removeCallbacksAndMessages(null)
        foreground = null
        hide()
        worker.shutdown()
        super.onDestroy()
    }

    private fun refresh() {
        val candidate = foreground
        if (candidate == null || !canCover()) {
            hide()
            return
        }
        if (busy || worker.isShutdown) return
        busy = true
        worker.execute {
            val component = candidate.component
            val kind = BedtimeApplications.activityKind(this, component)
            val now = System.currentTimeMillis()
            val bedtime = try {
                if (kind == null) null else SQLiteDatabase.openDatabase(
                    getDatabasePath(DB).path, null, SQLiteDatabase.OPEN_READONLY,
                ).use { db -> BedtimeLimits.active(db, component.app, now) }
                    ?.takeIf { bedtimeSession.lease(it.key, it.endsAt, now) > 0 }
            } catch (_: Exception) {
                null
            }
            val limit = if (bedtime == null && kind == BedtimeApplications.Kind.GAME) try {
                readLimit(component.app)
            } catch (_: Exception) {
                null
            } else null
            val confirmed = (bedtime != null || limit != null) && try {
                UsageAccess.confirmsForeground(this, component, System.currentTimeMillis())
            } catch (_: RuntimeException) {
                false
            }
            handler.post {
                busy = false
                val lease = bedtime?.let { bedtimeSession.lease(it.key, it.endsAt, System.currentTimeMillis()) } ?: 0
                if (candidate != foreground) {
                    refresh()
                } else if (!confirmed || !canCover()) {
                    hide()
                } else if (bedtime != null && lease > 0) {
                    if (displayedBedtime != bedtime) {
                        showBedtime(component.app, bedtime, kind == BedtimeApplications.Kind.MEDIA)
                    }
                    bedtimeRemaining?.text = bedtimeTime(bedtime)
                    if (displayedBedtime != null) {
                        handler.removeCallbacks(expiredOverlay)
                        handler.postDelayed(expiredOverlay, lease)
                    }
                } else if (limit == null) {
                    hide()
                } else if (displayed?.pool != limit.pool || displayed?.day != limit.day) {
                    show(component.app, limit)
                }
            }
        }
    }

    private fun bedtimeTime(window: BedtimeLimits.Window): String {
        val ends = Instant.ofEpochMilli(window.endsAt).atZone(ZoneId.systemDefault())
            .format(DateTimeFormatter.ofPattern("HH:mm"))
        val remaining = (window.endsAt - System.currentTimeMillis()).coerceAtLeast(0L) / 60000L
        return "约剩 $remaining 分钟 · $ends 恢复"
    }

    private fun showBedtime(app: String, bedtime: BedtimeLimits.Window, compact: Boolean) {
        hide()
        val space = (24 * resources.displayMetrics.density).toInt()
        val view = LinearLayout(this).apply {
            setBackgroundColor(Color.rgb(24, 16, 34))
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            setPadding(space, space, space, space)
            isClickable = true
            addView(Button(context).apply {
                text = "立即安全退出作息"
                setOnClickListener { exitBedtime(app, bedtime) }
            })
            addView(Button(context).apply {
                text = "查看作息与普通解除"
                setOnClickListener { openBedtime() }
            })
            if (compact) {
                val timer = TextView(context).apply {
                    text = bedtimeTime(bedtime)
                    setTextColor(Color.rgb(245, 233, 255))
                    gravity = Gravity.CENTER
                }
                bedtimeRemaining = timer
                addView(timer)
            } else addView(ScrollView(context).apply {
                isFillViewport = true
                addView(LinearLayout(context).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER
                    addView(TextView(context).apply {
                        text = "☾  今晚休息"
                        textSize = 26f
                        gravity = Gravity.CENTER
                        setTextColor(Color.rgb(240, 171, 252))
                    })
                    val timer = TextView(context).apply {
                        text = bedtimeTime(bedtime)
                        setTextColor(Color.rgb(245, 233, 255))
                        gravity = Gravity.CENTER
                        setPadding(0, space, 0, space)
                    }
                    bedtimeRemaining = timer
                    addView(timer)
                    addView(TextView(context).apply {
                        text = bedtime.note
                        setTextColor(Color.rgb(169, 154, 184))
                        gravity = Gravity.CENTER
                        maxLines = 3
                        ellipsize = TextUtils.TruncateAt.END
                    })
                    if (bedtime.progress.isNotBlank()) addView(TextView(context).apply {
                        text = bedtime.progress
                        setTextColor(Color.rgb(169, 154, 184))
                        gravity = Gravity.CENTER
                    })
                })
            }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        }
        if (showOverlay(view, compact)) displayedBedtime = bedtime
    }

    private fun exitBedtime(app: String, bedtime: BedtimeLimits.Window) {
        if (displayedBedtime != bedtime) return
        bedtimeSession.escape(bedtime.key)
        hide()
        if (!worker.isShutdown) worker.execute {
            try {
                SQLiteDatabase.openDatabase(getDatabasePath(DB).path, null, SQLiteDatabase.OPEN_READWRITE).use {
                    BedtimeLimits.safetyExit(it, app, bedtime, System.currentTimeMillis())
                }
            } catch (_: Exception) {
                // The existing service still suppresses this session.
            }
        }
    }

    private fun openBedtime() {
        hide()
        foreground = null
        startActivity(Intent(this, MainActivity::class.java)
            .putExtra("luna_open_bedtime", true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
    }

    private fun canCover(): Boolean {
        if (!running || Build.VERSION.SDK_INT < 26) return false
        return try {
            UsageAccess.granted(this) && getSystemService(PowerManager::class.java).isInteractive &&
                !getSystemService(KeyguardManager::class.java).isKeyguardLocked
        } catch (_: RuntimeException) {
            false
        }
    }

    private fun readLimit(id: String): Limit? {
        val file = getDatabasePath(DB)
        if (!file.isFile) return null
        SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            val settings = db.rawQuery(
                """SELECT s.enabled, s.reset_minute, s.cursor,
                   COALESCE((SELECT enabled FROM usage_limit_settings WHERE id=1),0)
                   FROM usage_settings s WHERE s.id=1""", null,
            ).use { row ->
                if (!row.moveToFirst() || row.getInt(0) != 1 || row.getInt(3) != 1) return null
                row.getInt(1) to row.getLong(2)
            }
            val now = System.currentTimeMillis()
            if (settings.second > now) return null
            val local = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault())
            val time = local.toLocalTime().withHour(settings.first / 60).withMinute(settings.first % 60)
                .withSecond(0).withNano(0)
            val date = if (local.toLocalTime().isBefore(time)) local.toLocalDate().minusDays(1) else local.toLocalDate()
            val day = date.toString()
            val start = date.atTime(time).atZone(local.zone).toInstant().toEpochMilli()
            val target = db.rawQuery(
                """SELECT p.id, p.name, p.base, p.floor,
                   COALESCE((SELECT sum(minutes) FROM usage_adjustment WHERE pool=p.id AND day=?),0),
                   COALESCE((SELECT sum(used_ms) FROM usage_daily WHERE pool=p.id AND day=?),0),
                   EXISTS(SELECT 1 FROM usage_override WHERE pool=p.id AND day=?), s.cursor
                   FROM usage_app a JOIN usage_pool p ON a.pool=p.id
                   JOIN usage_settings s ON s.id=1
                   JOIN usage_limit_settings limits ON limits.id=1
                   WHERE a.id=? AND p.active=1 AND s.enabled=1 AND limits.enabled=1
                   AND s.reset_minute=?""",
                arrayOf(day, day, day, id, settings.first.toString()),
            ).use { row ->
                // Both ledger and cursor come from this one read snapshot.
                if (!row.moveToFirst() || row.getInt(6) == 1 || row.getLong(7) != settings.second) return null
                Limit(row.getString(0), row.getString(1), day, row.getLong(2),
                    maxOf(row.getLong(3), row.getLong(2) + row.getLong(4)) * 60000L,
                    row.getLong(5),
                )
            }
            if (target.usedMillis >= target.allowedMillis) return target
            val from = maxOf(start, settings.second)
            if (from >= now) return null
            val assignments = db.rawQuery("SELECT id,since FROM usage_app WHERE pool=?", arrayOf(target.pool))
                .use { rows -> buildMap { while (rows.moveToNext()) put(rows.getString(0), rows.getLong(1)) } }
            val pending = UsageAccess.slices(this, from, now).sumOf { slice ->
                val since = assignments[slice["id"]] ?: return@sumOf 0L
                val begin = slice["start"] as Long
                val end = slice["end"] as Long
                maxOf(0, end - maxOf(begin, since))
            }
            val used = target.usedMillis + pending
            return if (used >= target.allowedMillis) target.copy(usedMillis = used) else null
        }
    }

    @Suppress("DEPRECATION")
    private fun show(app: String, limit: Limit) {
        hide()
        val appTitle = try {
            packageManager.getApplicationLabel(packageManager.getApplicationInfo(app, 0)).toString()
        } catch (_: Exception) {
            limit.title
        }
        val density = resources.displayMetrics.density
        val space = (24 * density).toInt()
        val view = LinearLayout(this).apply {
            setBackgroundColor(Color.rgb(28, 18, 41))
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(space, space, space, space)
            isClickable = true
            addView(TextView(context).apply {
                text = "$appTitle\n今日额度已用完"
                textSize = 24f
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
            })
            addView(TextView(context).apply {
                val used = limit.usedMillis / 60000L
                val allowed = limit.allowedMillis / 60000L
                text = "${limit.title}\n基础 ${limit.baseMinutes} 分钟 · 今日额度 $allowed 分钟\n已用 $used 分钟 · 剩余 0 分钟"
                textSize = 16f
                gravity = Gravity.CENTER
                setPadding(0, space, 0, space)
                setTextColor(Color.rgb(245, 233, 255))
            })
            addView(Button(context).apply {
                text = "返回 Luna Control"
                setOnClickListener {
                    hide()
                    foreground = null
                    startActivity(Intent(context, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                }
            })
            addView(Button(context).apply {
                text = "今天解除该时间池限制"
                setOnClickListener { release(limit) }
            })
        }
        if (showOverlay(view)) displayed = limit
    }

    private fun showOverlay(view: LinearLayout, compact: Boolean = false): Boolean {
        val parameters = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            if (compact) WindowManager.LayoutParams.WRAP_CONTENT else WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                if (compact) WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL else WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.OPAQUE,
        )
        if (compact) {
            parameters.gravity = Gravity.TOP
            if (Build.VERSION.SDK_INT >= 30) {
                parameters.setFitInsetsTypes(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                parameters.setFitInsetsIgnoringVisibility(true)
            }
        }
        return try {
            windowManager.addView(view, parameters)
            overlay = view
            true
        } catch (_: RuntimeException) {
            hide()
            false
        }
    }

    private fun release(limit: Limit) {
        hide()
        foreground = null
        if (worker.isShutdown) return
        worker.execute {
            try {
                SQLiteDatabase.openDatabase(getDatabasePath(DB).path, null, SQLiteDatabase.OPEN_READWRITE).use {
                    it.execSQL("INSERT OR IGNORE INTO usage_override(day,pool) VALUES(?,?)",
                        arrayOf(limit.day, limit.pool))
                }
            } catch (_: Exception) {
                handler.post {
                    if (running) {
                        startActivity(Intent(this, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                    }
                }
            }
        }
    }

    private fun hide() {
        handler.removeCallbacks(expiredOverlay)
        overlay?.let { view ->
            try {
                windowManager.removeView(view)
            } catch (_: RuntimeException) {
                // The OS can remove the overlay when permissions are revoked.
            }
        }
        overlay = null
        displayed = null
        displayedBedtime = null
        bedtimeRemaining = null
    }
}
