#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Single-instance guard: a second launch must not spin up another embedded
  // server (port 8765/8766 conflict) or a second tray icon. Instead it asks
  // the running instance to restore its window from the tray and exits.
  HANDLE single_instance_mutex =
      ::CreateMutexW(nullptr, FALSE, L"Local\\AVPocket_SingleInstance");
  if (single_instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    const UINT show_message =
        ::RegisterWindowMessageW(L"AVPocketShowMainWindow");
    if (show_message != 0) {
      const DWORD started = ::GetTickCount();
      bool posted = false;
      // The first instance may still be creating its window when the user
      // double-clicks quickly; retry briefly. Enumerate every matching window
      // so an older copy already running in parallel is never mistaken for
      // the new instance.
      while (!posted && ::GetTickCount() - started < 3000) {
        HWND match = nullptr;
        while ((match = ::FindWindowExW(
                    nullptr, match, L"FLUTTER_RUNNER_WIN32_WINDOW",
                    L"AV Pocket")) != nullptr) {
          ::PostMessageW(match, show_message, 0, 0);
          posted = true;
        }
        if (!posted) ::Sleep(50);
      }
      if (!posted) {
        ::PostMessageW(HWND_BROADCAST, show_message, 0, 0);
      }
    }
    ::CloseHandle(single_instance_mutex);
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(40, 30);
  Win32Window::Size size(1360, 860);
  if (!window.Create(L"AV Pocket", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  return EXIT_SUCCESS;
}
