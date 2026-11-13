#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Session-local named mutex: the tray-resident process keeps running after
// the launcher window is hidden, so a second launch must NOT start another
// Flutter engine (that would create a duplicate tray icon, duplicate global
// hotkeys and two competing message loops).
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\Sunshot.SingleInstance.v1";

// Sent to the first instance's message-only tray window. Must stay in sync
// with SECOND_INSTANCE_MESSAGE in native/src/tray.rs.
constexpr UINT kSecondInstanceMessage = WM_APP + 3;

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
  const bool already_running = instance_mutex != nullptr &&
                               ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (already_running) {
    // The first instance may still be initialising its tray window; give it a
    // short window before giving up on handing over the activation request.
    HWND tray = nullptr;
    for (int attempt = 0; attempt < 40 && tray == nullptr; ++attempt) {
      tray = ::FindWindowExW(HWND_MESSAGE, nullptr, L"SunshotTrayWindow",
                             L"Sunshot Tray");
      if (tray == nullptr) {
        ::Sleep(50);
      }
    }
    if (tray != nullptr) {
      ::PostMessageW(tray, kSecondInstanceMessage, 0, 0);
    }
    // We never owned the mutex; closing our handle just drops this reference.
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    return EXIT_SUCCESS;
  }
  // Deliberately keep instance_mutex open for the whole process lifetime.

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(120, 80);
  // Compact launcher window. The Rust side expands it to the full virtual
  // screen when entering selection/overlay mode.
  Win32Window::Size size(460, 640);
  // NOTE: the title is used by the native library (FindWindowW) to locate
  // this HWND. Keep it in sync with native/src/util.rs.
  if (!window.Create(L"Sunshot", origin, size)) {
    return EXIT_FAILURE;
  }
  // WM_CLOSE is intercepted to hide into the tray instead of destroying the
  // engine. Real exit is requested from the tray menu.
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
