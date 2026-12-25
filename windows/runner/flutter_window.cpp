#include "flutter_window.h"

#include <shellapi.h>
#include <shobjidl.h>

#include <algorithm>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

#ifndef FLUTTER_VERSION
#define FLUTTER_VERSION "0.0.0"
#endif
#ifndef FLUTTER_VERSION_BUILD
#define FLUTTER_VERSION_BUILD 0
#endif

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMessage = WM_APP + 101;
constexpr UINT kFolderPickedMessage = WM_APP + 102;
constexpr UINT_PTR kQuitFallbackTimerId = 1;

constexpr UINT kTrayCmdShow = 40001;
constexpr UINT kTrayCmdTogglePlay = 40002;
constexpr UINT kTrayCmdOpenLanHost = 40003;
constexpr UINT kTrayCmdRescan = 40004;
constexpr UINT kTrayCmdToggleLan = 40005;
constexpr UINT kTrayCmdOpenSettings = 40006;
constexpr UINT kTrayCmdCheckUpdate = 40007;
constexpr UINT kTrayCmdQuit = 40008;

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

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return "";
  int len = ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                  static_cast<int>(wide.size()), nullptr, 0,
                                  nullptr, nullptr);
  if (len <= 0) return "";
  std::string out(len, 0);
  ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                        static_cast<int>(wide.size()), out.data(), len,
                        nullptr, nullptr);
  return out;
}

std::optional<std::string> PickFolderNative(HWND owner,
                                            const std::string& initial_utf8) {
  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr) || dialog == nullptr) return std::nullopt;

  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                       FOS_PATHMUSTEXIST);
  }
  dialog->SetTitle(L"\u9009\u62e9 AV Pocket \u5a92\u4f53\u5e93\u6839\u76ee\u5f55");

  if (!initial_utf8.empty()) {
    const std::wstring initial_wide = Utf8ToWide(initial_utf8);
    IShellItem* initial_item = nullptr;
    if (SUCCEEDED(::SHCreateItemFromParsingName(
            initial_wide.c_str(), nullptr, IID_PPV_ARGS(&initial_item))) &&
        initial_item != nullptr) {
      dialog->SetFolder(initial_item);
      initial_item->Release();
    }
  }

  std::optional<std::string> picked;
  if (SUCCEEDED(dialog->Show(owner))) {
    IShellItem* item = nullptr;
    if (SUCCEEDED(dialog->GetResult(&item)) && item != nullptr) {
      PWSTR path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) &&
          path != nullptr) {
        picked = WideToUtf8(path);
        ::CoTaskMemFree(path);
      }
      item->Release();
    }
  }
  dialog->Release();
  return picked;
}

std::string GetStringArg(const flutter::EncodableMap* args, const char* key) {
  if (!args) return "";
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return "";
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return "";
}

bool GetBoolArg(const flutter::EncodableMap* args, const char* key,
                bool fallback) {
  if (!args) return fallback;
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return fallback;
}

std::wstring TruncateLabel(const std::wstring& value, size_t max_chars) {
  if (value.size() <= max_chars) return value;
  if (max_chars == 0) return L"";
  return value.substr(0, max_chars - 1) + L"\u2026";
}

// Pull our window in front of whatever currently owns the foreground. Windows
// rejects plain SetForegroundWindow from background processes, so briefly
// attach to the foreground thread's input queue.
void ForceForegroundWindow(HWND hwnd) {
  if (hwnd == nullptr) return;
  const HWND foreground = ::GetForegroundWindow();
  const DWORD foreground_thread =
      foreground ? ::GetWindowThreadProcessId(foreground, nullptr) : 0;
  const DWORD current_thread = ::GetCurrentThreadId();
  bool attached = false;
  if (foreground_thread != 0 && foreground_thread != current_thread) {
    attached =
        ::AttachThreadInput(current_thread, foreground_thread, TRUE) != FALSE;
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  if (attached) {
    ::AttachThreadInput(current_thread, foreground_thread, FALSE);
  }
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
  SetupTray();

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
        } else if (method == "setCloseToTray") {
          close_to_tray_ = GetBoolArg(args, "enabled", true);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "hideToTray") {
          HideToTray();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "showMainWindow") {
          RestoreMainWindow();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setTrayState") {
          const std::wstring tooltip =
              Utf8ToWide(GetStringArg(args, "tooltip"));
          lstrcpynW(tray_data_.szTip,
                    tooltip.empty() ? L"AV Pocket" : tooltip.c_str(), 128);
          tray_server_running_ = GetBoolArg(args, "serverRunning", false);
          tray_has_playback_ = GetBoolArg(args, "hasPlayback", false);
          tray_playing_ = GetBoolArg(args, "playing", false);
          tray_playback_title_ =
              Utf8ToWide(GetStringArg(args, "playbackTitle"));
          tray_state_received_ = true;
          UpdateTrayIconAndTip();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "showTrayBalloon") {
          const std::wstring title =
              Utf8ToWide(GetStringArg(args, "title"));
          const std::wstring body = Utf8ToWide(GetStringArg(args, "body"));
          balloon_action_ = GetStringArg(args, "action");
          ShowTrayBalloon(title, body);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "quitApp") {
          is_quitting_ = true;
          quit_pending_ = false;
          HWND hwnd = GetHandle();
          if (hwnd != nullptr) {
            ::KillTimer(hwnd, kQuitFallbackTimerId);
            ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
          }
          result->Success(flutter::EncodableValue(true));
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
        } else if (method == "pickFolder") {
          const std::string initial = GetStringArg(args, "initialPath");
          StartPickFolderAsync(initial, std::move(result));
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

void FlutterWindow::SetupTray() {
  HINSTANCE instance = ::GetModuleHandleW(nullptr);
  const int cx = ::GetSystemMetrics(SM_CXSMICON);
  const int cy = ::GetSystemMetrics(SM_CYSMICON);
  tray_icon_on_ = static_cast<HICON>(::LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON, cx, cy,
      LR_DEFAULTCOLOR | LR_SHARED));
  tray_icon_off_ = static_cast<HICON>(::LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON_OFF), IMAGE_ICON, cx, cy,
      LR_DEFAULTCOLOR | LR_SHARED));
  if (tray_icon_on_ == nullptr) {
    tray_icon_on_ = ::LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
  }
  if (tray_icon_off_ == nullptr) {
    tray_icon_off_ = tray_icon_on_;
  }
  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  restore_window_message_ =
      ::RegisterWindowMessageW(L"AVPocketShowMainWindow");

  tray_data_ = NOTIFYICONDATAW{};
  tray_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_data_.hWnd = GetHandle();
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_data_.hIcon = tray_icon_on_;
  lstrcpynW(tray_data_.szTip, L"AV Pocket", 128);
  AddTrayIcon();
}

void FlutterWindow::AddTrayIcon() {
  if (tray_added_) return;
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  tray_data_.hWnd = hwnd;
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_data_.hIcon = (tray_state_received_ && !tray_server_running_)
                         ? tray_icon_off_
                         : tray_icon_on_;
  tray_added_ = ::Shell_NotifyIconW(NIM_ADD, &tray_data_) != FALSE;
}

void FlutterWindow::RemoveTray() {
  if (tray_added_) {
    ::Shell_NotifyIconW(NIM_DELETE, &tray_data_);
    tray_added_ = false;
  }
  if (tray_data_.hWnd != nullptr) {
    ::KillTimer(tray_data_.hWnd, kQuitFallbackTimerId);
  }
}

void FlutterWindow::UpdateTrayIconAndTip() {
  if (!tray_added_) return;
  tray_data_.uFlags = NIF_ICON | NIF_TIP;
  tray_data_.hIcon = (tray_state_received_ && !tray_server_running_)
                         ? tray_icon_off_
                         : tray_icon_on_;
  ::Shell_NotifyIconW(NIM_MODIFY, &tray_data_);
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) return;

  ::AppendMenuW(menu, MF_STRING, kTrayCmdShow,
                L"\u663e\u793a\u4e3b\u7a97\u53e3");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  if (tray_has_playback_) {
    const std::wstring title = TruncateLabel(tray_playback_title_, 28);
    const std::wstring label =
        title.empty() ? L"\u6b63\u5728\u64ad\u653e"
                      : L"\u6b63\u5728\u64ad\u653e\uff1a" + title;
    ::AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, label.c_str());
    ::AppendMenuW(menu, MF_STRING, kTrayCmdTogglePlay,
                  tray_playing_ ? L"\u6682\u505c\u64ad\u653e"
                                : L"\u7ee7\u7eed\u64ad\u653e");
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  }
  ::AppendMenuW(menu, MF_STRING, kTrayCmdOpenLanHost,
                L"\u624b\u673a\u4e92\u8054\u2026");
  ::AppendMenuW(menu, MF_STRING, kTrayCmdRescan,
                L"\u91cd\u65b0\u626b\u63cf\u5a92\u4f53\u5e93");
  ::AppendMenuW(menu,
                MF_STRING | (tray_server_running_ ? MF_CHECKED : MF_UNCHECKED),
                kTrayCmdToggleLan, L"\u5c40\u57df\u7f51\u670d\u52a1");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayCmdOpenSettings,
                L"\u8bbe\u7f6e\u2026");
  ::AppendMenuW(menu, MF_STRING, kTrayCmdCheckUpdate,
                L"\u68c0\u67e5\u66f4\u65b0\u2026");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayCmdQuit, L"\u9000\u51fa");
  ::SetMenuDefaultItem(menu, kTrayCmdShow, FALSE);

  POINT cursor{};
  ::GetCursorPos(&cursor);
  ::SetForegroundWindow(hwnd);
  const int command = ::TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, cursor.x,
      cursor.y, 0, hwnd, nullptr);
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  if (command != 0) {
    DispatchTrayCommand(static_cast<UINT>(command));
  }
}

void FlutterWindow::DispatchTrayCommand(UINT command) {
  switch (command) {
    case kTrayCmdShow:
      RestoreMainWindow();
      break;
    case kTrayCmdTogglePlay:
      SendTrayEvent("action", "toggle_play_pause");
      break;
    case kTrayCmdOpenLanHost:
      RestoreMainWindow();
      SendTrayEvent("action", "open_lan_host");
      break;
    case kTrayCmdRescan:
      SendTrayEvent("action", "rescan");
      break;
    case kTrayCmdToggleLan:
      SendTrayEvent("action", "toggle_lan");
      break;
    case kTrayCmdOpenSettings:
      RestoreMainWindow();
      SendTrayEvent("action", "open_settings");
      break;
    case kTrayCmdCheckUpdate:
      RestoreMainWindow();
      SendTrayEvent("action", "check_update");
      break;
    case kTrayCmdQuit:
      BeginQuit();
      break;
    default:
      break;
  }
}

void FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || hidden_to_tray_ || is_quitting_) return;
  ::ShowWindow(hwnd, SW_HIDE);
  hidden_to_tray_ = true;
  if (!tray_added_) AddTrayIcon();
  SendTrayEvent("hidden", "");
}

void FlutterWindow::RestoreMainWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  const bool was_hidden = hidden_to_tray_;
  hidden_to_tray_ = false;
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  if (!is_fullscreen_) {
    EnsureWindowOnScreen();
  }
  ForceForegroundWindow(hwnd);
  if (was_hidden) {
    SendTrayEvent("shown", "");
  }
}

void FlutterWindow::EnsureWindowOnScreen() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  RECT rect{};
  if (!::GetWindowRect(hwnd, &rect)) return;
  // Leave the window alone as long as any pixel is still on a connected
  // monitor; only recenter when a removed/off display stranded it.
  if (::MonitorFromRect(&rect, MONITOR_DEFAULTTONULL) != nullptr) return;
  const HMONITOR primary =
      ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!::GetMonitorInfoW(primary, &info)) return;
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  const int work_width = info.rcWork.right - info.rcWork.left;
  const int work_height = info.rcWork.bottom - info.rcWork.top;
  const int x = info.rcWork.left + std::max(0, (work_width - width) / 2);
  const int y = info.rcWork.top + std::max(0, (work_height - height) / 2);
  ::SetWindowPos(hwnd, nullptr, x, y, 0, 0,
                 SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

void FlutterWindow::ShowTrayBalloon(const std::wstring& title,
                                    const std::wstring& body) {
  if (!tray_added_) return;
  NOTIFYICONDATAW data = tray_data_;
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO;
  data.uTimeout = 10000;
  lstrcpynW(data.szInfoTitle, title.c_str(), 64);
  lstrcpynW(data.szInfo, body.c_str(), 256);
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void FlutterWindow::BeginQuit() {
  if (quit_pending_ || is_quitting_) return;
  quit_pending_ = true;
  HWND hwnd = GetHandle();
  SendTrayEvent("action", "quit");
  if (hwnd != nullptr) {
    // Dart flushes the embedded server and playback, then calls quitApp. If
    // the engine is unresponsive, force the exit instead of hanging the tray.
    ::SetTimer(hwnd, kQuitFallbackTimerId, 1500, nullptr);
  }
}

void FlutterWindow::HandleTrayCallback(WPARAM wparam, LPARAM lparam) {
  if (wparam != kTrayIconId) return;
  const UINT event = static_cast<UINT>(
      static_cast<UINT_PTR>(lparam) & 0xFFFFu);
  switch (event) {
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK:
    case NIN_KEYSELECT:
      RestoreMainWindow();
      break;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      ShowTrayContextMenu();
      break;
    case NIN_BALLOONUSERCLICK: {
      RestoreMainWindow();
      if (!balloon_action_.empty()) {
        const std::string action = balloon_action_;
        balloon_action_.clear();
        SendTrayEvent("balloon_click", action);
      }
      break;
    }
    default:
      break;
  }
}

void FlutterWindow::SendTrayEvent(const std::string& event,
                                  const std::string& action) {
  if (!system_channel_) return;
  flutter::EncodableMap map;
  map[flutter::EncodableValue("event")] = flutter::EncodableValue(event);
  map[flutter::EncodableValue("action")] = flutter::EncodableValue(action);
  system_channel_->InvokeMethod(
      "onTrayEvent",
      std::make_unique<flutter::EncodableValue>(std::move(map)));
}

void FlutterWindow::StartPickFolderAsync(
    const std::string& initial_utf8,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    result->Success();
    return;
  }
  {
    std::lock_guard<std::mutex> lock(folder_picker_mutex_);
    if (picking_folder_) {
      // Ignore re-entrant clicks while a folder dialog is already open.
      result->Success();
      return;
    }
    picking_folder_ = true;
    picked_folder_result_.reset();
    pending_folder_result_ = std::move(result);
  }

  // Run IFileOpenDialog on a dedicated STA worker thread with nullptr owner so
  // Win32 never attaches input queues or runs a nested modal loop inside the
  // Flutter MethodChannel callback (which would block Dart & the LAN server).
  std::thread([this, hwnd, initial_utf8]() {
    const HRESULT co_hr = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    std::optional<std::string> picked;
    if (SUCCEEDED(co_hr) || co_hr == RPC_E_CHANGED_MODE) {
      picked = PickFolderNative(nullptr, initial_utf8);
      if (SUCCEEDED(co_hr)) {
        ::CoUninitialize();
      }
    }
    {
      std::lock_guard<std::mutex> lock(folder_picker_mutex_);
      picked_folder_result_ = std::move(picked);
    }
    if (::IsWindow(hwnd)) {
      ::PostMessageW(hwnd, kFolderPickedMessage, 0, 0);
    }
  }).detach();
}

void FlutterWindow::CompletePickFolder() {
  std::optional<std::string> picked;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  {
    std::lock_guard<std::mutex> lock(folder_picker_mutex_);
    picked = std::move(picked_folder_result_);
    picked_folder_result_.reset();
    result = std::move(pending_folder_result_);
    picking_folder_ = false;
  }
  HWND hwnd = GetHandle();
  if (hwnd != nullptr && ::IsWindowVisible(hwnd)) {
    ForceForegroundWindow(hwnd);
  }
  if (result) {
    if (picked.has_value() && !picked->empty()) {
      result->Success(flutter::EncodableValue(*picked));
    } else {
      result->Success();
    }
  }
}

void FlutterWindow::OnDestroy() {
  {
    std::lock_guard<std::mutex> lock(folder_picker_mutex_);
    pending_folder_result_.reset();
    picking_folder_ = false;
  }
  RemoveTray();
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
  // Handle tray and session messages before forwarding to the engine so
  // close-to-tray and single-instance restore stay deterministic.
  if (message == kTrayCallbackMessage) {
    HandleTrayCallback(wparam, lparam);
    return 0;
  }
  if (message == kFolderPickedMessage) {
    CompletePickFolder();
    return 0;
  }
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    // Explorer restarted; the shell forgot every notification icon.
    tray_added_ = false;
    AddTrayIcon();
    UpdateTrayIconAndTip();
    return 0;
  }
  if (restore_window_message_ != 0 && message == restore_window_message_) {
    RestoreMainWindow();
    return 0;
  }
  if (message == WM_CLOSE) {
    if (close_to_tray_ && !is_quitting_) {
      HideToTray();
      return 0;
    }
    return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  }
  if (message == WM_QUERYENDSESSION) {
    is_quitting_ = true;
    return TRUE;
  }
  if (message == WM_ENDSESSION) {
    if (wparam == FALSE) {
      // The shutdown was cancelled; keep close-to-tray behavior active.
      is_quitting_ = quit_pending_;
    } else {
      is_quitting_ = true;
    }
    return 0;
  }
  if (message == WM_TIMER && wparam == kQuitFallbackTimerId) {
    ::KillTimer(hwnd, kQuitFallbackTimerId);
    if (quit_pending_) {
      quit_pending_ = false;
      is_quitting_ = true;
      ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
    }
    return 0;
  }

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
