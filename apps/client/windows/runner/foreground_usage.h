#ifndef RUNNER_FOREGROUND_USAGE_H_
#define RUNNER_FOREGROUND_USAGE_H_

#include <flutter/encodable_value.h>
#include <windows.h>

#include <string>

flutter::EncodableList ListTrackableWindows();
flutter::EncodableValue SampleForegroundApplication();
bool IsActiveBedtimeTarget(HWND window, const std::string& expected_path);

#endif  // RUNNER_FOREGROUND_USAGE_H_
