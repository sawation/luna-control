package app.lunacontrol.luna_control;

import java.time.Instant;
import java.util.TimeZone;

public final class ReminderCalendarCheck {
    private static long at(String text) {
        return Instant.parse(text).toEpochMilli();
    }

    private static void expect(boolean result, String description) {
        if (!result) throw new AssertionError(description);
    }

    public static void main(String[] args) {
        TimeZone utc = TimeZone.getTimeZone("UTC");
        TimeZone chicago = TimeZone.getTimeZone("America/Chicago");
        TimeZone ny = TimeZone.getTimeZone("America/New_York");
        long chicagoMorning = at("2026-12-04T14:00:00Z");
        int posted = ReminderCalendar.dayOf(chicagoMorning, chicago);
        expect(ReminderCalendar.shouldDeliver(chicagoMorning, chicagoMorning, chicago, 8, 0, 0),
                "normal occurrence");
        expect(!ReminderCalendar.shouldDeliver(chicagoMorning, chicagoMorning, ny, 8, 0, 0),
                "old pending intent after timezone change");
        long nyMorning = at("2026-12-04T13:00:00Z");
        expect(!ReminderCalendar.shouldDeliver(nyMorning, nyMorning, ny, 8, 0, posted),
                "same calendar day and slot already delivered");
        expect(ReminderCalendar.next(at("2026-12-04T12:30:00Z"), ny, 8, 0, posted)
                        == at("2026-12-05T13:00:00Z"),
                "next schedule survives a clock correction");
        expect(ReminderCalendar.next(at("2026-03-08T06:30:00Z"), ny, 2, 30, 0)
                        == at("2026-03-09T06:30:00Z"),
                "a non-existent daylight-saving slot skips to the next valid day");
        expect(!ReminderCalendar.shouldDeliver(
                at("2026-12-04T08:00:00Z"), at("2026-12-04T10:00:00Z"), utc, 8, 0, 0),
                "discard delayed alarms beyond the delivery window");
        System.out.println("Android reminder calendar checks passed");
    }
}
