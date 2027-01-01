#ifndef RUNNER_WEBVIEW_BRIDGE_H_
#define RUNNER_WEBVIEW_BRIDGE_H_

#include <windows.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

class WebViewBridge {
 public:
  WebViewBridge(HWND owner, flutter::BinaryMessenger* messenger);
  ~WebViewBridge();

 private:
  class Session;
  HWND owner_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::shared_ptr<Session> session_;
};

#endif  // RUNNER_WEBVIEW_BRIDGE_H_
