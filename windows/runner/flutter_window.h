#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <memory>
#include <mutex>
#include <optional>
#include <string>

#include "win32_window.h"

class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupSystemChannel();
  void SetFullscreen(bool fullscreen);

  // System tray integration.
  void SetupTray();
  void AddTrayIcon();
  void RemoveTray();
  void UpdateTrayIconAndTip();
  void ShowTrayContextMenu();
  void HandleTrayCallback(WPARAM wparam, LPARAM lparam);
  void DispatchTrayCommand(UINT command);
  void HideToTray();
  void RestoreMainWindow();
  void EnsureWindowOnScreen();
  void ShowTrayBalloon(const std::wstring& title, const std::wstring& body);
  void BeginQuit();
  void SendTrayEvent(const std::string& event, const std::string& action);
  void StartPickFolderAsync(
      const std::string& initial_utf8,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void CompletePickFolder();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      system_channel_;
  bool is_fullscreen_ = false;
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_style_ = 0;

  // Tray state. All values are synced from Dart through the system channel.
  NOTIFYICONDATAW tray_data_{};
  HICON tray_icon_on_ = nullptr;
  HICON tray_icon_off_ = nullptr;
  bool tray_added_ = false;
  bool tray_state_received_ = false;
  bool tray_server_running_ = false;
  bool tray_has_playback_ = false;
  bool tray_playing_ = false;
  std::wstring tray_playback_title_;
  std::string balloon_action_;
  UINT taskbar_created_message_ = 0;
  UINT restore_window_message_ = 0;
  bool close_to_tray_ = true;
  bool hidden_to_tray_ = false;
  bool is_quitting_ = false;
  bool quit_pending_ = false;

  // Async native folder picker state (runs on a dedicated STA thread so the
  // Flutter UI thread and embedded Dart HTTP server are never blocked).
  std::mutex folder_picker_mutex_;
  bool picking_folder_ = false;
  std::optional<std::string> picked_folder_result_;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
      pending_folder_result_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
