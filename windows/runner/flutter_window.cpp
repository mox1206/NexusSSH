#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr const wchar_t* kExplorerContextMenuKeys[] = {
    L"Software\\Classes\\Directory\\Background\\shell\\NexusSSH",
    L"Software\\Classes\\Directory\\shell\\NexusSSH",
    L"Software\\Classes\\Drive\\shell\\NexusSSH",
};

constexpr const wchar_t* kExplorerContextMenuArgTokens[] = {
    L"%V",
    L"%1",
    L"%1",
};

// Chinese label "Open terminal in Nexus SSH" encoded via Unicode escapes for MSVC CP936 safety.
constexpr const wchar_t kExplorerMenuLabel[] =
    L"\u5728 Nexus SSH \u4E2D\u6253\u5F00\u7EC8\u7AEF";

std::wstring GetCurrentExecutablePath() {
  std::wstring buffer(MAX_PATH, L'\0');
  while (true) {
    DWORD len = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (len == 0) {
      return L"";
    }
    if (len < buffer.size() - 1) {
      buffer.resize(len);
      return buffer;
    }
    if (buffer.size() >= 32768) {
      return L"";
    }
    buffer.resize(buffer.size() * 2);
  }
}

LONG SetRegistryStringValue(HKEY key, const wchar_t* value_name,
                            const std::wstring& data) {
  const DWORD byte_size =
      static_cast<DWORD>((data.size() + 1) * sizeof(wchar_t));
  return ::RegSetValueExW(key, value_name, 0, REG_SZ,
                          reinterpret_cast<const BYTE*>(data.c_str()),
                          byte_size);
}

bool IsExplorerContextMenuRegistered() {
  HKEY key = nullptr;
  const LONG status = ::RegOpenKeyExW(
      HKEY_CURRENT_USER,
      L"Software\\Classes\\Directory\\Background\\shell\\NexusSSH\\command", 0,
      KEY_READ, &key);
  if (status != ERROR_SUCCESS || key == nullptr) {
    return false;
  }
  ::RegCloseKey(key);
  return true;
}

bool SetExplorerContextMenuEnabled(bool enabled, std::string* error_out) {
  if (!enabled) {
    for (const wchar_t* subkey : kExplorerContextMenuKeys) {
      const LONG status = ::RegDeleteTreeW(HKEY_CURRENT_USER, subkey);
      if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND &&
          status != ERROR_PATH_NOT_FOUND) {
        if (error_out != nullptr) {
          *error_out = "RegDeleteTreeW failed with code " +
                       std::to_string(static_cast<long>(status));
        }
        return false;
      }
    }
    return true;
  }

  const std::wstring exe_path = GetCurrentExecutablePath();
  if (exe_path.empty()) {
    if (error_out != nullptr) {
      *error_out = "Failed to resolve current executable path";
    }
    return false;
  }

  const std::wstring icon_value = L"\"" + exe_path + L"\",0";
  for (size_t i = 0; i < 3; ++i) {
    HKEY shell_key = nullptr;
    LONG status = ::RegCreateKeyExW(
        HKEY_CURRENT_USER, kExplorerContextMenuKeys[i], 0, nullptr,
        REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &shell_key, nullptr);
    if (status != ERROR_SUCCESS || shell_key == nullptr) {
      if (error_out != nullptr) {
        *error_out = "RegCreateKeyExW failed with code " +
                     std::to_string(static_cast<long>(status));
      }
      return false;
    }

    const LONG label_status =
        SetRegistryStringValue(shell_key, nullptr, kExplorerMenuLabel);
    const LONG icon_status =
        SetRegistryStringValue(shell_key, L"Icon", icon_value);

    HKEY command_key = nullptr;
    const LONG cmd_open_status = ::RegCreateKeyExW(
        shell_key, L"command", 0, nullptr, REG_OPTION_NON_VOLATILE, KEY_WRITE,
        nullptr, &command_key, nullptr);
    LONG cmd_val_status = cmd_open_status;
    if (cmd_open_status == ERROR_SUCCESS && command_key != nullptr) {
      const std::wstring cmd_value = L"\"" + exe_path +
                                     L"\" --open-local \"" +
                                     kExplorerContextMenuArgTokens[i] + L"\"";
      cmd_val_status = SetRegistryStringValue(command_key, nullptr, cmd_value);
      ::RegCloseKey(command_key);
    }
    ::RegCloseKey(shell_key);

    if (label_status != ERROR_SUCCESS || icon_status != ERROR_SUCCESS ||
        cmd_val_status != ERROR_SUCCESS) {
      if (error_out != nullptr) {
        *error_out = "Failed to write Explorer context menu registry values";
      }
      return false;
    }
  }
  return true;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project),
      activate_window_message_(GetNexusActivateWindowMessage()) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetupDesktopLaunchChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine()) {
    return;
  }
  desktop_launch_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          kNexusDesktopLaunchChannelName,
          &flutter::StandardMethodCodec::GetInstance());

  desktop_launch_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "getExplorerContextMenuEnabled") {
          result->Success(
              flutter::EncodableValue(IsExplorerContextMenuRegistered()));
          return;
        }
        if (call.method_name() == "setExplorerContextMenuEnabled") {
          const auto* enabled =
              std::get_if<bool>(call.arguments());
          if (enabled == nullptr) {
            result->Error("INVALID_ARGS", "Expected boolean argument");
            return;
          }
          std::string err;
          if (SetExplorerContextMenuEnabled(*enabled, &err)) {
            result->Success(flutter::EncodableValue(*enabled));
          } else {
            result->Error("REGISTRY_ERROR", err);
          }
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::RestoreAndFocusWindow(HWND hwnd) noexcept {
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else if (!::IsWindowVisible(hwnd)) {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(hwnd);
  ::BringWindowToTop(hwnd);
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
  SetupDesktopLaunchChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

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
  desktop_launch_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (activate_window_message_ != 0 && message == activate_window_message_) {
    RestoreAndFocusWindow(hwnd);
    return 0;
  }

  if (message == WM_COPYDATA) {
    const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (cds != nullptr && cds->dwData == kNexusCopyDataOpenLocalCwd &&
        cds->lpData != nullptr && cds->cbData > 0 && cds->cbData < 32768) {
      std::string cwd(reinterpret_cast<const char*>(cds->lpData), cds->cbData);
      RestoreAndFocusWindow(hwnd);
      if (desktop_launch_channel_) {
        desktop_launch_channel_->InvokeMethod(
            "openLocalTerminal",
            std::make_unique<flutter::EncodableValue>(cwd));
      }
      return TRUE;
    }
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
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
