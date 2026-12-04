#include "flutter_window.h"

#include <mmsystem.h>

#include <exception>
#include <optional>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "foreground_usage.h"
#include "utils.h"
#include "vault_sources.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  StopListening();
}

void FlutterWindow::StopListening() {
  if (listening_wav_.empty()) {
    return;
  }
  PlaySoundW(nullptr, nullptr, 0);
  listening_wav_.clear();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  listening_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/listening_audio",
          &flutter::StandardMethodCodec::GetInstance());
  listening_channel_->SetMethodCallHandler(
      [this](const auto& method, auto result) {
        if (method.method_name() == "stop") {
          StopListening();
          result->Success();
          return;
        }
        if (method.method_name() != "play") {
          result->NotImplemented();
          return;
        }
        const auto* bytes = method.arguments() == nullptr
                                ? nullptr
                                : std::get_if<std::vector<uint8_t>>(method.arguments());
        if (bytes == nullptr || bytes->size() < 44 || bytes->size() > 8 * 1024 * 1024) {
          result->Error("audio", "Invalid listening audio");
          return;
        }
        StopListening();
        // Keep the WAV buffer alive for asynchronous in-memory playback.
        listening_wav_ = *bytes;
        if (!PlaySoundW(reinterpret_cast<LPCWSTR>(listening_wav_.data()),
                        nullptr, SND_MEMORY | SND_ASYNC | SND_NODEFAULT)) {
          StopListening();
          result->Error("audio", "Unable to play listening audio");
          return;
        }
        result->Success();
      });
  privacy_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/privacy",
          &flutter::StandardMethodCodec::GetInstance());
  privacy_channel_->SetMethodCallHandler(
      [this](const auto& method, auto result) {
        const auto* enable = method.arguments() == nullptr
                                 ? nullptr
                                 : std::get_if<bool>(method.arguments());
        if (method.method_name() != "secureWindow" || enable == nullptr) {
          result->NotImplemented();
          return;
        }
        const BOOL applied = SetWindowDisplayAffinity(
            GetHandle(), *enable ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE);
        result->Success(flutter::EncodableValue(applied != FALSE));
      });

  usage_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/usage",
          &flutter::StandardMethodCodec::GetInstance());
  usage_channel_->SetMethodCallHandler(
      [](const auto& method, auto result) {
        if (method.method_name() == "granted") {
          result->Success(flutter::EncodableValue(true));
        } else if (method.method_name() == "apps") {
          result->Success(flutter::EncodableValue(ListTrackableWindows()));
        } else if (method.method_name() == "sample") {
          result->Success(SampleForegroundApplication());
        } else {
          result->NotImplemented();
        }
      });

  bedtime_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/windows_bedtime",
          &flutter::StandardMethodCodec::GetInstance());
  bedtime_channel_->SetMethodCallHandler([this](const auto& method, auto result) {
    if (method.method_name() == "hide") {
      bedtime_prompt_.Hide();
      result->Success();
      return;
    }
    if (method.method_name() != "show") {
      result->NotImplemented();
      return;
    }
    const auto* args = method.arguments()
        ? std::get_if<flutter::EncodableMap>(method.arguments()) : nullptr;
    const auto field = [args](const char* name) -> const flutter::EncodableValue* {
      if (args == nullptr) return nullptr;
      const auto value = args->find(flutter::EncodableValue(name));
      return value == args->end() ? nullptr : &value->second;
    };
    const auto* app = std::get_if<std::string>(field("app"));
    const auto* session = std::get_if<std::string>(field("session"));
    const auto* ends = std::get_if<int64_t>(field("ends"));
    if (app == nullptr || session == nullptr || ends == nullptr) {
      bedtime_prompt_.Hide();
      result->Error("arguments", "Missing bedtime prompt identity");
      return;
    }
    bedtime_prompt_.Show(*app, *session, *ends,
        [this](const std::string& path, const std::string& key, int64_t until) {
          bedtime_channel_->InvokeMethod("safetyExit",
              std::make_unique<flutter::EncodableValue>(flutter::EncodableMap{
                  {flutter::EncodableValue("app"), flutter::EncodableValue(path)},
                  {flutter::EncodableValue("session"), flutter::EncodableValue(key)},
                  {flutter::EncodableValue("ends"), flutter::EncodableValue(until)},
              }));
        });
    result->Success();
  });

  reminder_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/reminders",
          &flutter::StandardMethodCodec::GetInstance());
  reminder_channel_->SetMethodCallHandler(
      [this](const auto& method, auto result) {
        if (method.method_name() == "clear") {
          if (tray_shows_reminder_) {
            tray_.Clear();
            tray_shows_reminder_ = false;
          }
          result->Success();
          return;
        }
        if (method.method_name() != "show") {
          result->NotImplemented();
          return;
        }
        const auto* args = method.arguments()
            ? std::get_if<flutter::EncodableMap>(method.arguments()) : nullptr;
        if (args == nullptr) {
          result->Error("arguments", "Missing notification arguments");
          return;
        }
        const auto title = args->find(flutter::EncodableValue("title"));
        const auto body = args->find(flutter::EncodableValue("body"));
        const auto kind = args->find(flutter::EncodableValue("kind"));
        const auto* title_text = title != args->end() ? std::get_if<std::string>(&title->second) : nullptr;
        const auto* body_text = body != args->end() ? std::get_if<std::string>(&body->second) : nullptr;
        const auto* notice_kind = kind != args->end() ? std::get_if<std::string>(&kind->second) : nullptr;
        if (title_text == nullptr || body_text == nullptr ||
            !tray_.Show(GetHandle(), Utf16FromUtf8(*title_text), Utf16FromUtf8(*body_text))) {
          result->Error("notification", "Windows notification unavailable");
          return;
        }
        tray_shows_reminder_ = notice_kind == nullptr;
        result->Success();
      });

  vault_sources_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "luna/vault_sources",
          &flutter::StandardMethodCodec::GetInstance());
  vault_sources_channel_->SetMethodCallHandler(
      [this](const auto& method, auto result) {
        if (method.method_name() != "deleteOne") {
          result->NotImplemented();
          return;
        }
        const auto* args = method.arguments()
            ? std::get_if<flutter::EncodableMap>(method.arguments()) : nullptr;
        if (args == nullptr) {
          result->Error("arguments", "Missing verified image identity");
          return;
        }
        const auto path = args->find(flutter::EncodableValue("path"));
        const auto sha = args->find(flutter::EncodableValue("digest"));
        const auto* file_path = path != args->end() ? std::get_if<std::string>(&path->second) : nullptr;
        const auto* digest = sha != args->end() ? std::get_if<std::string>(&sha->second) : nullptr;
        if (file_path == nullptr || digest == nullptr) {
          result->Error("arguments", "Missing verified image identity");
          return;
        }
        try {
          const bool removed = ConfirmAndDeleteVaultSource(GetHandle(), Utf16FromUtf8(*file_path), *digest);
          result->Success(flutter::EncodableValue(removed));
        } catch (const std::exception&) {
          result->Error("delete", "Windows kept the original because its identity or access could not be verified");
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  StopListening();
  listening_channel_.reset();
  bedtime_prompt_.Hide();
  bedtime_channel_.reset();
  tray_.Clear();
  vault_sources_channel_.reset();
  reminder_channel_.reset();
  usage_channel_.reset();
  privacy_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_ACTIVATEAPP && !wparam) {
    StopListening();
  }
  if (message == WM_TIMECHANGE || message == WM_POWERBROADCAST) {
    bedtime_prompt_.Hide();
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case NotificationTray::kMessage:
      if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) {
        ShowWindow(hwnd, SW_RESTORE);
        SetForegroundWindow(hwnd);
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
