#include "foreground_usage.h"

#include <algorithm>
#include <cwctype>
#include <filesystem>
#include <map>
#include <set>
#include <string>

namespace {

std::string Utf8(const std::wstring& text) {
  const int size = WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                       static_cast<int>(text.size()), nullptr,
                                       0, nullptr, nullptr);
  if (size == 0) {
    return {};
  }
  std::string utf8(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      utf8.data(), size, nullptr, nullptr);
  return utf8;
}

std::wstring Lower(std::wstring text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](wchar_t character) { return std::towlower(character); });
  return text;
}

std::wstring ProcessPath(HWND window) {
  if (window == nullptr || !IsWindowVisible(window) || IsIconic(window)) {
    return {};
  }
  DWORD process_id = 0;
  GetWindowThreadProcessId(window, &process_id);
  if (process_id == 0 || process_id == GetCurrentProcessId()) {
    return {};
  }

  const HANDLE process =
      OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id);
  if (process == nullptr) {
    return {};
  }
  std::wstring path(32768, L'\0');
  DWORD length = static_cast<DWORD>(path.size());
  const BOOL ok = QueryFullProcessImageNameW(process, 0, path.data(), &length);
  CloseHandle(process);
  if (!ok || length == 0) {
    return {};
  }
  path.resize(length);
  wchar_t system_directory[MAX_PATH] = {};
  const UINT directory_length = GetWindowsDirectoryW(system_directory, MAX_PATH);
  if (directory_length == 0 || directory_length >= MAX_PATH ||
      Lower(path).rfind(Lower(system_directory) + L"\\", 0) == 0) {
    return {};
  }
  return path;
}

bool IsInteractive() {
  const HDESK desktop = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
  if (desktop == nullptr) {
    return false;
  }
  wchar_t name[64] = {};
  const BOOL read = GetUserObjectInformationW(
      desktop, UOI_NAME, name, sizeof(name), nullptr);
  CloseDesktop(desktop);
  if (!read || _wcsicmp(name, L"Default") != 0) {
    return false;
  }
  LASTINPUTINFO last_input{sizeof(LASTINPUTINFO), 0};
  return GetLastInputInfo(&last_input) &&
         GetTickCount() - last_input.dwTime <= 5 * 60 * 1000;
}

BOOL CALLBACK CollectWindow(HWND window, LPARAM parameter) {
  auto& apps = *reinterpret_cast<std::map<std::string, std::string>*>(parameter);
  const auto path = ProcessPath(window);
  if (!path.empty()) {
    apps.emplace(Utf8(Lower(path)),
                 Utf8(std::filesystem::path(path).stem().wstring()));
  }
  return TRUE;
}

}  // namespace

flutter::EncodableList ListTrackableWindows() {
  std::map<std::string, std::string> apps;
  EnumWindows(CollectWindow, reinterpret_cast<LPARAM>(&apps));
  flutter::EncodableList result;
  for (const auto& [id, label] : apps) {
    result.emplace_back(flutter::EncodableMap{
        {flutter::EncodableValue("id"), flutter::EncodableValue(id)},
        {flutter::EncodableValue("name"), flutter::EncodableValue(label)},
    });
  }
  return result;
}

flutter::EncodableValue SampleForegroundApplication() {
  if (!IsInteractive()) {
    return flutter::EncodableValue();
  }
  const auto path = ProcessPath(GetForegroundWindow());
  return path.empty() ? flutter::EncodableValue()
                      : flutter::EncodableValue(Utf8(Lower(path)));
}

bool IsActiveBedtimeTarget(HWND window, const std::string& expected_path) {
  if (window == nullptr || GetForegroundWindow() != window || !IsInteractive()) {
    return false;
  }
  if ((GetWindowLongPtrW(window, GWL_EXSTYLE) &
       (WS_EX_TOPMOST | WS_EX_TOOLWINDOW)) != 0) {
    return false;
  }
  const auto path = Lower(ProcessPath(window));
  if (path.empty() || Utf8(path) != expected_path) return false;
  // Browser content and the role of third-party tools cannot be inferred from
  // a foreground title. Protect common general-purpose/communication clients.
  static const std::set<std::wstring> protected_names = {
      L"chrome.exe", L"msedge.exe", L"firefox.exe", L"brave.exe", L"opera.exe",
      L"vivaldi.exe", L"iexplore.exe", L"wechat.exe", L"weixin.exe", L"qq.exe",
      L"teams.exe", L"ms-teams.exe", L"discord.exe", L"telegram.exe", L"slack.exe",
      L"whatsapp.exe", L"skype.exe", L"zoom.exe", L"outlook.exe", L"olk.exe",
      L"thunderbird.exe", L"keepass.exe", L"keepassxc.exe", L"1password.exe",
      L"bitwarden.exe", L"teamviewer.exe", L"anydesk.exe", L"rustdesk.exe"};
  if (protected_names.count(std::filesystem::path(path).filename().wstring())) {
    return false;
  }

  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (process == nullptr) return false;
  HANDLE token = nullptr;
  const BOOL token_readable = OpenProcessToken(process, TOKEN_QUERY, &token);
  CloseHandle(process);
  if (!token_readable) return false;
  TOKEN_ELEVATION elevation{};
  DWORD ui_access = 0;
  DWORD app_container = 0;
  DWORD returned = 0;
  const bool safe = GetTokenInformation(token, TokenElevation, &elevation,
                                        sizeof(elevation), &returned) &&
                    elevation.TokenIsElevated == 0 &&
                    GetTokenInformation(token, TokenUIAccess, &ui_access,
                                        sizeof(ui_access), &returned) &&
                    ui_access == 0 &&
                    GetTokenInformation(token, TokenIsAppContainer, &app_container,
                                        sizeof(app_container), &returned) &&
                    app_container == 0;
  CloseHandle(token);
  return safe;
}
