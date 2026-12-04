#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
result="$(mktemp -d)"
trap 'rm -rf -- "$result"' EXIT
android="$repo/apps/client/android/app/src"
source_path=java/app/lunacontrol/luna_control
javac -d "$result" "$android/main/$source_path/ForegroundTimeline.java" \
  "$android/test/$source_path/ForegroundTimelineCheck.java" \
  "$android/main/$source_path/ReminderCalendar.java" "$android/test/$source_path/ReminderCalendarCheck.java"
java -cp "$result" app.lunacontrol.luna_control.ForegroundTimelineCheck
java -cp "$result" app.lunacontrol.luna_control.ReminderCalendarCheck
