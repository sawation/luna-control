package app.lunacontrol.luna_control;

import java.util.List;
import java.util.Map;

public final class ForegroundTimelineCheck {
    public static void main(String[] args) {
        ForegroundTimeline timeline = new ForegroundTimeline(1000L, 9000L);
        timeline.event(1, 800L, "managed", "Main");
        timeline.event(16, 2000L, null, null);
        timeline.event(15, 3000L, null, null);
        timeline.event(17, 4000L, null, null);
        timeline.event(18, 5000L, null, null);
        timeline.event(2, 5500L, "background", "Other");
        timeline.event(2, 6000L, "managed", "Main");
        timeline.event(1, 7000L, "managed", "Main");
        timeline.event(26, 8000L, null, null);
        List<Map<String, Object>> expected = List.of(
            Map.of("id", "managed", "start", 1000L, "end", 2000L),
            Map.of("id", "managed", "start", 3000L, "end", 4000L),
            Map.of("id", "managed", "start", 5000L, "end", 6000L),
            Map.of("id", "managed", "start", 7000L, "end", 8000L));
        List<Map<String, Object>> actual = timeline.finish();
        if (!actual.equals(expected)) {
            throw new AssertionError("Unexpected foreground intervals: " + actual);
        }
        System.out.println("PASS: screen off, lock, background event, pause, shutdown");
    }
}
