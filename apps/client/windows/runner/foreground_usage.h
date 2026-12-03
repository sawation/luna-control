#ifndef RUNNER_FOREGROUND_USAGE_H_
#define RUNNER_FOREGROUND_USAGE_H_

#include <flutter/encodable_value.h>
#include <windows.h>

flutter::EncodableList ListTrackableWindows();
flutter::EncodableValue SampleForegroundApplication();

#endif  // RUNNER_FOREGROUND_USAGE_H_
