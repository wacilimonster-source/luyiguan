#include "flutter_window.h"

#include <shellapi.h>

#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

#ifndef FLUTTER_VERSION
#define FLUTTER_VERSION "0.0.0"
#endif
#ifndef FLUTTER_VERSION_BUILD
#define FLUTTER_VERSION_BUILD 0
#endif

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  int len = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                  static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return L"";
  std::wstring out(len, 0);
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                        static_cast<int>(utf8.size()), out.data(), len);
  return out;
}

std::string GetStringArg(const flutter::EncodableMap* args, const char* key) {
  if (!args) return "";
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return "";
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return "";
}

bool GetBoolArg(const flutter::EncodableMap* args, const char* key, bool fallback) {
  if (!args) return fallback;
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return fallback;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetupSystemChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();
  return true;
}

void FlutterWindow::SetupSystemChannel() {
  system_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "av_pocket/system",
          &flutter::StandardMethodCodec::GetInstance());

  system_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        const auto& method = call.method_name();

        if (method == "getAppVersion") {
          std::string versionName = FLUTTER_VERSION;
          const auto plus = versionName.find('+');
          if (plus != std::string::npos) versionName.resize(plus);
          flutter::EncodableMap map;
          map[flutter::EncodableValue("versionName")] =
              flutter::EncodableValue(versionName);
          map[flutter::EncodableValue("versionCode")] =
              flutter::EncodableValue(FLUTTER_VERSION_BUILD);
          result->Success(flutter::EncodableValue(map));
        } else if (method == "setFullscreen") {
          bool fs = GetBoolArg(args, "value", false);
          SetFullscreen(fs);
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "isFullscreen") {
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "revealInExplorer") {
          std::wstring path = Utf8ToWide(GetStringArg(args, "path"));
          if (path.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          std::wstring cmd = L"/select,\"" + path + L"\"";
          auto r = ::ShellExecuteW(nullptr, L"open", L"explorer.exe",
                                   cmd.c_str(), nullptr, SW_SHOWNORMAL);
          result->Success(flutter::EncodableValue(
              reinterpret_cast<intptr_t>(r) > 32));
        } else if (method == "openInExplorer") {
          std::wstring path = Utf8ToWide(GetStringArg(args, "path"));
          if (path.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          std::wstring cmd = L"\"" + path + L"\"";
          auto r = ::ShellExecuteW(nullptr, L"open", L"explorer.exe",
                                   cmd.c_str(), nullptr, SW_SHOWNORMAL);
          result->Success(flutter::EncodableValue(
              reinterpret_cast<intptr_t>(r) > 32));
        } else if (method == "openExternal" || method == "openUrl") {
          std::wstring target = Utf8ToWide(
              method == "openUrl" ? GetStringArg(args, "url")
                                  : GetStringArg(args, "url"));
          if (target.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          auto r = ::ShellExecuteW(nullptr, L"open", target.c_str(), nullptr,
                                   nullptr, SW_SHOWNORMAL);
          result->Success(flutter::EncodableValue(
              reinterpret_cast<intptr_t>(r) > 32));
        } else if (method == "launchWindowsUpdateHelper") {
          std::wstring script =
              Utf8ToWide(GetStringArg(args, "scriptPath"));
          if (script.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          std::wstring command =
              L"powershell.exe -NoProfile -NonInteractive -ExecutionPolicy "
              L"Bypass -WindowStyle Hidden -File \"" +
              script + L"\"";
          std::vector<wchar_t> commandBuf(command.begin(), command.end());
          commandBuf.push_back(L'\0');
          STARTUPINFOW si{};
          si.cb = sizeof(si);
          PROCESS_INFORMATION pi{};
          BOOL started = ::CreateProcessW(
              nullptr, commandBuf.data(), nullptr, nullptr, FALSE,
              CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
          if (started) {
            ::CloseHandle(pi.hThread);
            ::CloseHandle(pi.hProcess);
          }
          result->Success(flutter::EncodableValue(started != FALSE));
        } else if (method == "acquireMulticastLock" ||
                   method == "releaseMulticastLock" ||
                   method == "resetBrightness") {
          result->Success(flutter::EncodableValue(true));
        } else if (method == "getBrightness" || method == "getVolume") {
          result->Success(flutter::EncodableValue(0.8));
        } else if (method == "setBrightness" || method == "setVolume") {
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::SetFullscreen(bool fullscreen) {
  HWND hwnd = GetHandle();
  if (!hwnd || is_fullscreen_ == fullscreen) return;

  if (fullscreen) {
    saved_style_ = ::GetWindowLong(hwnd, GWL_STYLE);
    ::GetWindowPlacement(hwnd, &saved_placement_);
    MONITORINFO mi{sizeof(MONITORINFO)};
    if (::GetMonitorInfo(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                         &mi)) {
      ::SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
      ::SetWindowPos(hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                     mi.rcMonitor.right - mi.rcMonitor.left,
                     mi.rcMonitor.bottom - mi.rcMonitor.top,
                     SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      is_fullscreen_ = true;
    }
  } else {
    ::SetWindowLong(hwnd, GWL_STYLE, saved_style_);
    ::SetWindowPlacement(hwnd, &saved_placement_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void FlutterWindow::OnDestroy() {
  system_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
