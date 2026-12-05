#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::string ExtractOpenLocalCwdArg(const std::vector<std::string>& args) {
  constexpr const char kPrefix[] = "--open-local=";
  for (size_t i = 0; i < args.size(); ++i) {
    if (args[i] == "--open-local" && i + 1 < args.size()) {
      return args[i + 1];
    }
    if (args[i].rfind(kPrefix, 0) == 0) {
      return args[i].substr(sizeof(kPrefix) - 1);
    }
  }
  return "";
}

void ActivateExistingNexusWindow(const std::string& open_local_cwd) {
  const UINT activate_msg = GetNexusActivateWindowMessage();
  if (activate_msg == 0) {
    return;
  }

  HWND existing = nullptr;
  for (int attempt = 0; attempt < 10; ++attempt) {
    existing = ::FindWindowW(kNexusWindowClassName, kNexusWindowTitle);
    if (existing != nullptr) {
      break;
    }
    ::Sleep(50);
  }
  if (existing == nullptr) {
    return;
  }

  DWORD existing_pid = 0;
  ::GetWindowThreadProcessId(existing, &existing_pid);
  if (existing_pid != 0) {
    ::AllowSetForegroundWindow(existing_pid);
  }
  if (!open_local_cwd.empty()) {
    COPYDATASTRUCT cds{};
    cds.dwData = kNexusCopyDataOpenLocalCwd;
    cds.cbData = static_cast<DWORD>(open_local_cwd.size());
    cds.lpData = const_cast<char*>(open_local_cwd.data());
    DWORD_PTR result = 0;
    ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                          reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG,
                          3000, &result);
  }
  ::PostMessageW(existing, activate_msg, 0, 0);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Enforce a single running instance per Windows user session so a second
  // launch wakes the existing window (even when hidden to tray) instead of
  // leaving duplicate processes locking files during updates.
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, FALSE, kNexusSingleInstanceMutexName);
  if (instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    const std::vector<std::string> launch_args = GetCommandLineArguments();
    ActivateExistingNexusWindow(ExtractOpenLocalCwdArg(launch_args));
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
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

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kNexusWindowTitle, origin, size)) {
    ::CoUninitialize();
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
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
