#ifndef RUNNER_BEDTIME_PROMPT_H_
#define RUNNER_BEDTIME_PROMPT_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>

class BedtimePrompt {
 public:
  using Release = std::function<void(const std::string&, const std::string&, int64_t)>;
  ~BedtimePrompt();

  void Show(const std::string& app, const std::string& session, int64_t ends,
            Release release);
  void Hide();

 private:
  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wp,
                                     LPARAM lp);
  void Refresh();
  void Exit();

  HWND window_ = nullptr;
  HWND target_ = nullptr;
  HWND message_ = nullptr;
  HWND button_ = nullptr;
  HFONT font_ = nullptr;
  UINT dpi_ = 0;
  int64_t shown_minutes_ = 0;
  std::string app_;
  std::string session_;
  std::string exited_session_;
  int64_t ends_ = 0;
  ULONGLONG expires_ = 0;
  Release release_;
};

#endif  // RUNNER_BEDTIME_PROMPT_H_
