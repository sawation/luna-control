package app.lunacontrol.luna_control

import android.app.usage.UsageEvents.Event
import android.content.pm.ApplicationInfo

fun main() {
    val video = ForegroundActivity("example.video", "example.video.Player")
    val other = ForegroundActivity("example.essential", "example.essential.Main")
    val state = BedtimeForeground()
    check(!state.matches(video))
    state.event(Event.ACTIVITY_RESUMED, video.app, video.activity)
    check(state.matches(video))
    check(!state.matches(video.copy(activity = "android.app.Dialog")))
    state.event(Event.ACTIVITY_RESUMED, other.app, other.activity)
    check(!state.matches(video) && !state.matches(other))
    state.event(Event.ACTIVITY_PAUSED, other.app, other.activity)
    check(state.matches(video))
    state.event(Event.ACTIVITY_RESUMED, "example.unknown", null)
    check(!state.matches(video))
    state.event(Event.KEYGUARD_SHOWN, null, null)
    check(!state.matches(video))
    state.event(Event.ACTIVITY_RESUMED, video.app, video.activity)
    state.event(Event.SCREEN_NON_INTERACTIVE, null, null)
    check(!state.matches(video))
    state.event(Event.ACTIVITY_RESUMED, video.app, video.activity)
    state.event(Event.ACTIVITY_STOPPED, video.app, video.activity)
    check(!state.matches(video))
    state.event(Event.ACTIVITY_RESUMED, video.app, video.activity)
    state.event(Event.ACTIVITY_RESUMED, video.app, video.activity)
    check(!state.matches(video))

    val classify = BedtimeApplications::classify
    check(classify(ApplicationInfo.CATEGORY_GAME, 0, false) == BedtimeApplications.Kind.GAME)
    for (category in listOf(ApplicationInfo.CATEGORY_VIDEO, ApplicationInfo.CATEGORY_AUDIO)) {
        check(classify(category, 0, false) == BedtimeApplications.Kind.MEDIA)
        check(classify(category, ApplicationInfo.FLAG_SYSTEM, false) == null)
        check(classify(category, ApplicationInfo.FLAG_UPDATED_SYSTEM_APP, false) == null)
        check(classify(category, 0, true) == null)
    }
    check(classify(ApplicationInfo.CATEGORY_UNDEFINED, 0, false) == null)
    check(classify(ApplicationInfo.CATEGORY_SOCIAL, 0, false) == null)

    val session = BedtimeOverlaySession()
    check(session.lease("tonight", 10_000, 1_000) == 6500L)
    check(session.lease("tonight", 10_000, 9_500) == 500L)
    check(session.lease("tonight", 10_000, 10_000) == 0L)
    session.escape("tonight")
    check(session.lease("tonight", 10_000, 1_000) == 0L)
    check(session.lease("tomorrow", 10_000, 1_000) == 6500L)
    println("PASS: Android activity corroboration, essential/unknown exclusions, short lease and immediate local escape")
}
