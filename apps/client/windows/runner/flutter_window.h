#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <memory>
#include <vector>

#include "bedtime_prompt.h"
#include "notification_tray.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void StopListening();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      privacy_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> reminder_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> listening_channel_;
  std::vector<uint8_t> listening_wav_;
  NotificationTray tray_;
  bool tray_shows_reminder_ = false;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> vault_sources_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> usage_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> bedtime_channel_;
  BedtimePrompt bedtime_prompt_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
