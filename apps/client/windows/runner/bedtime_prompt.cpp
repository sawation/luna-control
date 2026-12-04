#include "bedtime_prompt.h"

#include <utility>

#include "foreground_usage.h"

namespace {

constexpr wchar_t kClassName[] = L"LunaControlBedtimePrompt";
constexpr UINT_PTR kTimer = 1;
constexpr WPARAM kExit = 101;
constexpr int64_t kFileTimeEpoch = 116444736000000000LL;

int64_t NowMillis() {
  FILETIME time{};
  GetSystemTimeAsFileTime(&time);
  ULARGE_INTEGER value{};
  value.LowPart = time.dwLowDateTime;
  value.HighPart = time.dwHighDateTime;
  return (static_cast<int64_t>(value.QuadPart) - kFileTimeEpoch) / 10000;
}

}  // namespace

BedtimePrompt::~BedtimePrompt() { Hide(); }

void BedtimePrompt::Show(const std::string& app, const std::string& session, int64_t ends,
                         Release release) {
  const HWND foreground = GetForegroundWindow();
  if (session.empty() || session == exited_session_ || ends <= NowMillis() ||
      !IsActiveBedtimeTarget(foreground, app)) {
    Hide();
    return;
  }
  const HINSTANCE instance = GetModuleHandleW(nullptr);
  if (window_ == nullptr) {
    WNDCLASSW type{};
    type.lpfnWndProc = WindowProc;
    type.hInstance = instance;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
    type.lpszClassName = kClassName;
    if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
      return;
    }
    window_ = CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kClassName, L"Luna Control · 作息限制",
        WS_POPUP | WS_CAPTION | WS_SYSMENU, 0, 0, 0, 0, nullptr, nullptr, instance, this);
    if (window_ == nullptr) return;
    message_ = CreateWindowExW(0, L"STATIC", L"", WS_CHILD | WS_VISIBLE,
                               0, 0, 0, 0, window_, nullptr, instance, nullptr);
    button_ = CreateWindowExW(0, L"BUTTON", L"立即安全退出作息",
                              WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON,
                              0, 0, 0, 0, window_, reinterpret_cast<HMENU>(kExit),
                              instance, nullptr);
    if (message_ == nullptr || button_ == nullptr ||
        SetTimer(window_, kTimer, 200, nullptr) == 0) {
      Hide();
      return;
    }
  }
  target_ = foreground;
  app_ = app;
  session_ = session;
  ends_ = ends;
  release_ = std::move(release);
  expires_ = GetTickCount64() + 5000;
  Refresh();
}

void BedtimePrompt::Hide() {
  if (window_ == nullptr) return;
  const HWND window = std::exchange(window_, nullptr);
  KillTimer(window, kTimer);
  DestroyWindow(window);
  message_ = nullptr;
  button_ = nullptr;
  if (font_ != nullptr) DeleteObject(std::exchange(font_, nullptr));
  dpi_ = 0;
  shown_minutes_ = 0;
  target_ = nullptr;
}

void BedtimePrompt::Refresh() {
  const int64_t remaining = ends_ - NowMillis();
  if (remaining <= 0 || GetTickCount64() >= expires_ ||
      !IsActiveBedtimeTarget(target_, app_)) {
    Hide();
    return;
  }
  RECT target{};
  RECT bounds{};
  MONITORINFO screen{};
  screen.cbSize = sizeof(screen);
  if (!GetWindowRect(target_, &target) ||
      !GetMonitorInfoW(MonitorFromWindow(target_, MONITOR_DEFAULTTONEAREST), &screen) ||
      !IntersectRect(&bounds, &target, &screen.rcWork)) {
    Hide();
    return;
  }
  const UINT dpi = GetDpiForWindow(target_);
  const auto scale = [dpi](int value) { return MulDiv(value, static_cast<int>(dpi), 96); };
  const int margin = scale(12);
  const int width = scale(330);
  const int height = scale(124);
  if (dpi == 0 || bounds.right - bounds.left < width + 2 * margin ||
      bounds.bottom - bounds.top < height + 2 * margin) {
    Hide();
    return;
  }
  const int x = bounds.right - width - margin;
  const int y = bounds.top + margin;
  if (dpi_ != dpi) {
    const HFONT previous = font_;
    font_ = CreateFontW(-scale(15), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                        DEFAULT_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    SendMessageW(message_, WM_SETFONT, reinterpret_cast<WPARAM>(font_), TRUE);
    SendMessageW(button_, WM_SETFONT, reinterpret_cast<WPARAM>(font_), TRUE);
    if (previous != nullptr) DeleteObject(previous);
    MoveWindow(message_, margin, margin, width - 3 * margin, scale(26), TRUE);
    MoveWindow(button_, margin, scale(46), width - 3 * margin, scale(34), TRUE);
    dpi_ = dpi;
  }
  const int64_t minutes = (remaining + 59999) / 60000;
  if (shown_minutes_ != minutes) {
    const std::wstring label = L"作息中，约 " + std::to_wstring(minutes) + L" 分钟后自动解除。";
    SetWindowTextW(message_, label.c_str());
    shown_minutes_ = minutes;
  }
  RECT before{};
  GetWindowRect(window_, &before);
  if (IsWindowVisible(window_) && before.left == x && before.top == y &&
      before.right - before.left == width && before.bottom - before.top == height) return;
  // This is a regular, non-activating tool window in the target's work area.
  if (GetForegroundWindow() != target_ ||
      !SetWindowPos(window_, HWND_TOP, x, y, width, height,
                    SWP_SHOWWINDOW | SWP_NOACTIVATE | SWP_NOOWNERZORDER)) {
    Hide();
  }
}

void BedtimePrompt::Exit() {
  exited_session_ = session_;
  Hide();
  if (release_) release_(app_, session_, ends_);
}

LRESULT CALLBACK BedtimePrompt::WindowProc(HWND window, UINT message, WPARAM wp,
                                          LPARAM lp) {
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<CREATESTRUCTW*>(lp);
    SetWindowLongPtrW(window, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* prompt = reinterpret_cast<BedtimePrompt*>(GetWindowLongPtrW(window, GWLP_USERDATA));
  if (prompt != nullptr) {
    if (message == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
    if (message == WM_CLOSE || (message == WM_COMMAND && LOWORD(wp) == kExit)) {
      prompt->Exit();
      return 0;
    }
    if (message == WM_TIMER && wp == kTimer) {
      prompt->Refresh();
      return 0;
    }
  }
  return DefWindowProcW(window, message, wp, lp);
}
