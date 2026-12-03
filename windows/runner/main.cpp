#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kSingleInstanceMutexName[] =
    L"Local\\BeeswaxPat.ScribDesktop.SingleInstance";

BOOL CALLBACK FindScribWindowProc(HWND hwnd, LPARAM lparam) {
  if (::GetPropW(hwnd, kScribInstanceWindowProp) != nullptr) {
    *reinterpret_cast<HWND*>(lparam) = hwnd;
    return FALSE;  // Found; stop enumeration.
  }
  return TRUE;
}

HWND FindRunningScribWindow() {
  HWND found = nullptr;
  ::EnumWindows(FindScribWindowProc, reinterpret_cast<LPARAM>(&found));
  return found;
}

void ForwardArgsToRunningInstance(
    HWND existing, const std::vector<std::string>& command_line_arguments) {
  DWORD existing_pid = 0;
  if (::GetWindowThreadProcessId(existing, &existing_pid) != 0 &&
      existing_pid != 0) {
    ::AllowSetForegroundWindow(existing_pid);
  }
  if (::IsIconic(existing)) {
    ::ShowWindow(existing, SW_RESTORE);
  }
  ::SetForegroundWindow(existing);

  std::string payload;
  for (const auto& arg : command_line_arguments) {
    if (!payload.empty()) payload.push_back('\n');
    payload.append(arg);
  }

  COPYDATASTRUCT cds{};
  cds.dwData = kScribCopyDataOpenFiles;
  cds.cbData = static_cast<DWORD>(payload.size());
  cds.lpData = payload.empty() ? nullptr : const_cast<char*>(payload.data());
  DWORD_PTR send_result = 0;
  ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                        reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG, 5000,
                        &send_result);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Single-instance guard: if Scrib Desktop is already open, bring it to the
  // front and hand over any clicked file paths (e.g. double-clicking a .scrb
  // in Explorer) without launching a second process or locking Hive.
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, FALSE, kSingleInstanceMutexName);
  const bool already_running =
      instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (already_running) {
    // If two files are opened at the same instant, the first instance may still
    // be creating its window. Poll briefly before giving up.
    HWND existing = FindRunningScribWindow();
    for (int attempt = 0; existing == nullptr && attempt < 20; ++attempt) {
      ::Sleep(50);
      existing = FindRunningScribWindow();
    }
    if (existing != nullptr) {
      ForwardArgsToRunningInstance(existing, command_line_arguments);
      ::CloseHandle(instance_mutex);
      return EXIT_SUCCESS;
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  // Product name, not the snake_case internal name: this string is the
  // taskbar entry until Dart's window_manager sets the real title after the
  // first frame, so a template value showed there on every launch.
  if (!window.Create(L"Scrib Desktop", origin, size)) {
    if (instance_mutex != nullptr) ::CloseHandle(instance_mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  return EXIT_SUCCESS;
}
