#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// Single-instance synchronization primitives for Nexus SSH on Windows.
inline constexpr const wchar_t kNexusSingleInstanceMutexName[] =
    L"Local\\dev.nexusssh.nexus_ssh.single_instance";
inline constexpr const wchar_t kNexusWindowTitle[] = L"Nexus SSH";
inline constexpr const wchar_t kNexusWindowClassName[] =
    L"FLUTTER_RUNNER_WIN32_WINDOW";
inline constexpr ULONG_PTR kNexusCopyDataOpenLocalCwd = 0x4E585348;
inline constexpr ULONG_PTR kNexusCopyDataLaunchArgs = 0x4E585349;
inline constexpr const char kNexusDesktopLaunchChannelName[] =
    "dev.nexusssh/desktop_launch";
inline constexpr const char kNexusDesktopAlertsChannelName[] =
    "dev.nexusssh/desktop_alerts";
inline constexpr UINT kNexusAlertTrayMessage = WM_APP + 0x201;
inline constexpr UINT kNexusAlertNotificationIconId = 0x4E58;

inline UINT GetNexusActivateWindowMessage() {
  static const UINT message =
      ::RegisterWindowMessageW(L"dev.nexusssh.nexus_ssh.activate");
  return message;
}

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupDesktopLaunchChannel();
  void SetupDesktopAlertsChannel();
  void RestoreAndFocusWindow(HWND hwnd) noexcept;
  void BringWindowToFrontReliable(HWND hwnd) noexcept;
  bool IsWindowForeground(HWND hwnd) noexcept;
  void SetTaskbarFlashing(HWND hwnd, bool active) noexcept;
  bool ShowDesktopNotification(const std::wstring& title,
                               const std::wstring& body,
                               bool is_high_risk) noexcept;
  void ClearAlertNotificationIcon() noexcept;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Platform channel bridging Explorer context menu & single-instance launches.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_launch_channel_;

  // Platform channel bridging MCP approval alerts (toast, taskbar flash, beep).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_alerts_channel_;

  // Transient notification icon state for Win32 desktop balloon/toast alerts.
  HICON alert_icon_handle_ = nullptr;
  bool alert_icon_added_ = false;

  // Registered Win32 message posted by a secondary launch to wake this window.
  UINT activate_window_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
