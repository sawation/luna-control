package app.lunacontrol.luna_control;

import java.util.Calendar;
import java.util.TimeZone;

final class ReminderCalendar {
    private static final long DELIVERY_WINDOW = 2 * 60 * 60 * 1000L;

    private ReminderCalendar() {}

    static int dayOf(long instant, TimeZone zone) {
        Calendar value = Calendar.getInstance(zone);
        value.setTimeInMillis(instant);
        return value.get(Calendar.YEAR) * 1000 + value.get(Calendar.DAY_OF_YEAR);
    }

    static long next(long now, TimeZone zone, int hour, int minute, int lastDay) {
        Calendar day = Calendar.getInstance(zone);
        day.setTimeInMillis(now);
        for (int offset = 0; offset < 3; offset++) {
            Calendar candidate = (Calendar) day.clone();
            candidate.set(Calendar.HOUR_OF_DAY, hour);
            candidate.set(Calendar.MINUTE, minute);
            candidate.set(Calendar.SECOND, 0);
            candidate.set(Calendar.MILLISECOND, 0);
            long instant = candidate.getTimeInMillis();
            if (instant > now && matches(candidate, hour, minute) && dayOf(instant, zone) != lastDay) {
                return instant;
            }
            day.add(Calendar.DATE, 1);
        }
        return -1;
    }

    static boolean shouldDeliver(long due, long now, TimeZone zone, int hour, int minute, int lastDay) {
        if (due <= 0 || now < due || now - due >= DELIVERY_WINDOW) return false;
        Calendar candidate = Calendar.getInstance(zone);
        candidate.setTimeInMillis(due);
        return matches(candidate, hour, minute) && dayOf(due, zone) != lastDay;
    }

    private static boolean matches(Calendar date, int hour, int minute) {
        return date.get(Calendar.HOUR_OF_DAY) == hour && date.get(Calendar.MINUTE) == minute;
    }
}
