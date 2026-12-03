#ifndef RUNNER_NOTIFICATION_TRAY_H_
#define RUNNER_NOTIFICATION_TRAY_H_

#include <windows.h>
#include <shellapi.h>

#include <string>

class NotificationTray {
 public:
  static constexpr UINT kMessage = WM_APP + 42;
  ~NotificationTray();
  bool Show(HWND window, const std::wstring& title, const std::wstring& text);
  void Clear();

 private:
  NOTIFYICONDATAW data_{};
};

#endif  // RUNNER_NOTIFICATION_TRAY_H_
