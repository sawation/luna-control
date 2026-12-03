#include "notification_tray.h"

#include "resource.h"

NotificationTray::~NotificationTray() {
  Clear();
}

bool NotificationTray::Show(HWND window, const std::wstring& title,
                            const std::wstring& text) {
  if (title.empty() || text.empty()) return false;
  if (data_.hWnd == nullptr) {
    data_.cbSize = sizeof(data_);
    data_.hWnd = window;
    data_.uID = 1;
    data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    data_.uCallbackMessage = kMessage;
    data_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
    wcsncpy_s(data_.szTip, L"Luna Control", _TRUNCATE);
    if (!Shell_NotifyIconW(NIM_ADD, &data_)) {
      data_ = {};
      return false;
    }
  }

  data_.uFlags = NIF_INFO;
  data_.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  wcsncpy_s(data_.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data_.szInfo, text.c_str(), _TRUNCATE);
  return Shell_NotifyIconW(NIM_MODIFY, &data_) != FALSE;
}

void NotificationTray::Clear() {
  if (data_.hWnd == nullptr) return;
  Shell_NotifyIconW(NIM_DELETE, &data_);
  data_ = {};
}
