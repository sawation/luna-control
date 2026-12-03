package app.lunacontrol.luna_control;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Replays public UsageEvents chronologically. No window text or app content. */
public final class ForegroundTimeline {
    private final long from;
    private final long until;
    private final List<Map<String, Object>> intervals = new ArrayList<>();
    private long changed;
    private String app;
    private String activity;
    private boolean unlocked = true;
    private boolean interactive = true;

    public ForegroundTimeline(long from, long until) {
        this.from = from;
        this.until = until;
        this.changed = from;
    }

    private void close(long eventTime) {
        long stop = Math.min(eventTime, until);
        long start = Math.max(from, changed);
        if (app != null && interactive && unlocked && stop > start) {
            Map<String,Object> segment = new HashMap<>();
            segment.put("id", app);
            segment.put("start", start);
            segment.put("end", stop);
            intervals.add(segment);
        }
        changed = Math.max(changed, stop);
    }

    public void event(int type, long time, String pkg, String cls) {
        // Public event numeric values are stable, including ACTIVITY_RESUMED (1),
        // SCREEN_NON_INTERACTIVE (16), KEYGUARD_SHOWN (17), DEVICE_SHUTDOWN (26).
        switch (type) {
            case 1:
                close(time);
                app = pkg;
                activity = cls;
                break;
            case 2:
            case 23:
                if (pkg != null && pkg.equals(app) &&
                    (activity == null || cls == null || cls.equals(activity))) {
                    close(time);
                    app = null;
                }
                break;
            case 15:
            case 16:
                close(time);
                interactive = type == 15;
                break;
            case 17:
            case 18:
                close(time);
                unlocked = type == 18;
                break;
            case 26:
            case 27:
                close(time);
                app = null;
                break;
            default:
                break;
        }
    }

    public List<Map<String,Object>> finish() {
        close(until);
        return intervals;
    }
}
