#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kTrayOpen = 1;
constexpr UINT kTrayQuit = 2;
constexpr UINT kTrayStopAll = 3;
constexpr UINT kTrayProfileBase = 100;

std::wstring Wide(const std::string& s) {
  if (s.empty()) return L"";
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
  std::wstring w(n, 0);
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
  return w;
}

std::string Str(const flutter::EncodableMap& m, const char* key) {
  auto it = m.find(flutter::EncodableValue(key));
  if (it == m.end()) return "";
  const auto* v = std::get_if<std::string>(&it->second);
  return v ? *v : "";
}

bool Flag(const flutter::EncodableMap& m, const char* key) {
  auto it = m.find(flutter::EncodableValue(key));
  if (it == m.end()) return false;
  const auto* v = std::get_if<bool>(&it->second);
  return v && *v;
}

NOTIFYICONDATAW TrayIcon(HWND hwnd) {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = 1;
  return nid;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             UINT show_message)
    : project_(project), show_message_(show_message) {}

FlutterWindow::~FlutterWindow() {}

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

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "idr/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "hideToTray") {
          HideToTray();
          result->Success();
        } else if (call.method_name() == "show") {
          RestoreFromTray();
          result->Success();
        } else if (call.method_name() == "setTrayProfiles") {
          // [{id, label, serving, current}, ...]
          tray_profiles_.clear();
          const auto* list = std::get_if<flutter::EncodableList>(call.arguments());
          if (list) {
            for (const auto& item : *list) {
              const auto* m = std::get_if<flutter::EncodableMap>(&item);
              if (!m) continue;
              tray_profiles_.push_back({Str(*m, "id"), Wide(Str(*m, "label")),
                                        Flag(*m, "serving"), Flag(*m, "current")});
            }
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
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

void FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  NOTIFYICONDATAW nid = TrayIcon(hwnd);
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kTrayMessage;
  nid.hIcon = LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcscpy_s(nid.szTip, L"idr Target - agent running");
  Shell_NotifyIconW(NIM_ADD, &nid);
  ShowWindow(hwnd, SW_HIDE);
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  NOTIFYICONDATAW nid = TrayIcon(hwnd);
  Shell_NotifyIconW(NIM_DELETE, &nid);
  ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, kTrayOpen, L"Open idr Target");
  if (!tray_profiles_.empty()) {
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    for (size_t i = 0; i < tray_profiles_.size(); ++i) {
      const auto& x = tray_profiles_[i];
      std::wstring text = x.label + (x.serving ? L"  (serving)" : L"");
      AppendMenuW(menu, MF_STRING | (x.current ? MF_CHECKED : 0),
                  kTrayProfileBase + (UINT)i, text.c_str());
    }
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kTrayStopAll, L"Stop all agents");
  }
  AppendMenuW(menu, MF_STRING, kTrayQuit, L"Quit");
  POINT pt;
  GetCursorPos(&pt);
  // Required so the menu closes when the user clicks elsewhere.
  SetForegroundWindow(hwnd);
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, pt.x, pt.y,
                            0, hwnd, nullptr);
  DestroyMenu(menu);
  if (cmd == kTrayOpen) {
    RestoreFromTray();
  } else if (!channel_) {
    return;
  } else if (cmd == kTrayQuit) {
    // Dart asks about serving profiles (showing the window), then exits.
    channel_->InvokeMethod("quit", nullptr);
  } else if (cmd == kTrayStopAll) {
    channel_->InvokeMethod("stopAll", nullptr);
  } else if (cmd >= kTrayProfileBase &&
             cmd - kTrayProfileBase < tray_profiles_.size()) {
    RestoreFromTray();
    channel_->InvokeMethod(
        "openProfile", std::make_unique<flutter::EncodableValue>(
                           tray_profiles_[cmd - kTrayProfileBase].id));
  }
}

void FlutterWindow::OnDestroy() {
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (message == show_message_) {
    RestoreFromTray();
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_DESTROY: {
      NOTIFYICONDATAW nid = TrayIcon(hwnd);
      Shell_NotifyIconW(NIM_DELETE, &nid);
      break;
    }
    case kTrayMessage:
      if (LOWORD(lparam) == WM_LBUTTONUP || LOWORD(lparam) == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
      } else if (LOWORD(lparam) == WM_RBUTTONUP) {
        ShowTrayMenu();
      }
      return 0;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
