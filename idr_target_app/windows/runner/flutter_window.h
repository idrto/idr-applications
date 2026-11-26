#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // |show_message|: a second launch broadcasts it to bring this window up.
  FlutterWindow(const flutter::DartProject& project, UINT show_message);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "idr/window": Dart asks to hide to the tray; the tray asks Dart to quit.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  UINT show_message_;

  // Set by Dart ("setTrayProfiles"); listed in the tray menu.
  struct TrayProfile {
    std::string id;
    std::wstring label;
    bool serving;
    bool current;
  };
  std::vector<TrayProfile> tray_profiles_;

  void HideToTray();
  void RestoreFromTray();
  void ShowTrayMenu();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
