#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>

#include "win32_window.h"

// Unique marker property placed on Scrib Desktop's top-level window so a
// second launch can locate it reliably via EnumWindows without colliding with
// other Flutter apps sharing the FLUTTER_RUNNER_WIN32_WINDOW class name.
constexpr wchar_t kScribInstanceWindowProp[] =
    L"BeeswaxPat.ScribDesktop.Instance";

// WM_COPYDATA payload tag ('SCRB') carrying UTF-8 newline-separated file paths
// from a second launch (e.g. double-clicking a .scrb file in Explorer).
constexpr ULONG_PTR kScribCopyDataOpenFiles = 0x53435242;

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

  // Channel used to forward file paths opened by a second launch to Dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      launch_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
