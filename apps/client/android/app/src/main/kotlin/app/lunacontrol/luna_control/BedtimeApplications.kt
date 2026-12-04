package app.lunacontrol.luna_control

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.AlarmClock

internal object BedtimeApplications {
    enum class Kind { GAME, MEDIA }

    private val essentialPermissions = setOf(
        Manifest.permission.CALL_PHONE, Manifest.permission.ANSWER_PHONE_CALLS,
        Manifest.permission.MANAGE_OWN_CALLS, Manifest.permission.READ_CALL_LOG,
        Manifest.permission.WRITE_CALL_LOG, Manifest.permission.READ_SMS,
        Manifest.permission.SEND_SMS, Manifest.permission.RECEIVE_SMS,
    )

    private val essentialIntents by lazy { listOf(
        Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", "0", null)),
        Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", "0", null)),
        Intent(AlarmClock.ACTION_SHOW_ALARMS),
        Intent(AlarmClock.ACTION_SET_ALARM),
        Intent(Intent.ACTION_VIEW, Uri.parse("https://example.invalid/")).addCategory(Intent.CATEGORY_BROWSABLE),
    ) }

    private val essentialBindings = setOf(
        Manifest.permission.BIND_INCALL_SERVICE, Manifest.permission.BIND_SCREENING_SERVICE,
        Manifest.permission.BIND_ACCESSIBILITY_SERVICE, Manifest.permission.BIND_INPUT_METHOD,
        Manifest.permission.BIND_DEVICE_ADMIN, Manifest.permission.BIND_VPN_SERVICE,
    )

    fun classify(category: Int, flags: Int, essential: Boolean): Kind? {
        if (essential || flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0) {
            return null
        }
        return when (category) {
            ApplicationInfo.CATEGORY_GAME -> Kind.GAME
            ApplicationInfo.CATEGORY_AUDIO, ApplicationInfo.CATEGORY_VIDEO -> Kind.MEDIA
            else -> null
        }
    }

    @Suppress("DEPRECATION")
    fun kind(context: Context, app: String): Kind? {
        if (Build.VERSION.SDK_INT < 26 || app == context.packageName) return null
        return try {
            val manager = context.packageManager
            val info = manager.getPackageInfo(app, PackageManager.GET_PERMISSIONS or
                PackageManager.GET_SERVICES or PackageManager.GET_RECEIVERS)
            val application = info.applicationInfo ?: return null
            if (!application.enabled || classify(application.category, application.flags, false) == null) return null
            val essential = info.requestedPermissions.orEmpty().any(essentialPermissions::contains) ||
                info.services.orEmpty().any { it.permission in essentialBindings } ||
                info.receivers.orEmpty().any { it.permission in essentialBindings } ||
                essentialIntents.any { manager.resolveActivity(Intent(it).setPackage(app), 0) != null }
            classify(application.category, application.flags, essential)
        } catch (_: RuntimeException) {
            null
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }

    @Suppress("DEPRECATION")
    fun activityKind(context: Context, activity: ForegroundActivity): Kind? {
        val kind = kind(context, activity.app) ?: return null
        return try {
            val info = context.packageManager.getActivityInfo(ComponentName(activity.app, activity.activity), 0)
            kind.takeIf { info.enabled && info.name == activity.activity && info.packageName == activity.app }
        } catch (_: RuntimeException) {
            null
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }
}
