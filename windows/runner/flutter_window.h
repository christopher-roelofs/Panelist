#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

#include <shellapi.h>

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
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "panelist/window": isFullScreen, setFullScreen(bool), setTitle(String),
  // as the Linux runner does, and setMinimizeToTray(bool).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  void SetFullScreen(bool full);
  bool full_screen_ = false;
  LONG_PTR saved_style_ = 0;
  WINDOWPLACEMENT saved_placement_ = {sizeof(WINDOWPLACEMENT)};

  // Minimize to tray: when on, minimizing hides the window behind an icon
  // in the notification area; clicking the icon brings it back.
  void HideToTray();
  void RestoreFromTray();
  void AddTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayMenu();
  bool minimize_to_tray_ = false;
  bool tray_icon_shown_ = false;
  // Sent by Explorer when it (re)starts, which drops tray icons.
  UINT taskbar_created_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
