#include "flutter_window.h"

#include <commctrl.h>
#include <dwmapi.h>

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

#include "mini_edge_snap.h"
#include "webview_bridge.h"
#include "process_exit_marker.h"

namespace {

constexpr double kMiniExtent = 480;
constexpr double kMiniMinExtent = 200;
constexpr double kMiniMargin = 24;
constexpr int kBossKeyId = 1;
constexpr UINT_PTR kChildResizeTimerId = 0x5254;
constexpr UINT kChildResizeIntervalMs = 16;
constexpr UINT_PTR kResizeRecoveryTimerId = 0x5253;
constexpr UINT kResizeRecoveryDelayMs = 250;
constexpr std::chrono::milliseconds kResizeTimeoutHint{95};
constexpr std::chrono::milliseconds kResizeRaceWindow{2000};
constexpr int kMaxResizeRecoveryAttempts = 3;

std::optional<int> IntArgument(const flutter::EncodableMap& args,
                               const char* key) {
  const auto found = args.find(flutter::EncodableValue(key));
  if (found == args.end()) return std::nullopt;
  if (const auto* value = std::get_if<int32_t>(&found->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&found->second)) {
    return static_cast<int>(*value);
  }
  return std::nullopt;
}

std::optional<double> DoubleArgument(const flutter::EncodableMap& args,
                                     const char* key) {
  const auto found = args.find(flutter::EncodableValue(key));
  if (found == args.end()) return std::nullopt;
  if (const auto* value = std::get_if<double>(&found->second)) return *value;
  if (const auto* value = std::get_if<int32_t>(&found->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&found->second)) {
    return static_cast<double>(*value);
  }
  return std::nullopt;
}

bool BoolArgument(const flutter::EncodableMap& args, const char* key) {
  const auto found = args.find(flutter::EncodableValue(key));
  if (found == args.end()) return false;
  const auto* value = std::get_if<bool>(&found->second);
  return value && *value;
}

UINT BossKeyCode(const std::string& key) {
  if (key.size() == 1 && ((key[0] >= 'A' && key[0] <= 'Z') ||
                          (key[0] >= '0' && key[0] <= '9'))) {
    return key[0];
  }
  if (key.size() >= 2 && key.size() <= 3 && key[0] == 'F') {
    const int number = std::atoi(key.c_str() + 1);
    if (number >= 1 && number <= 12) return VK_F1 + number - 1;
  }
  return 0;
}

SIZE MiniSize(double aspect, double extent) {
  if (aspect >= 1) {
    return {std::lround(extent), std::lround(extent / aspect)};
  }
  return {std::lround(extent * aspect), std::lround(extent)};
}

double WindowScale(HWND window) {
  return FlutterDesktopGetDpiForHWND(window) / 96.0;
}

bool ApplyWindowOpacity(HWND window, int percent) {
  if (!IsWindow(window) || percent < 10 || percent > 100) return false;
  SetLastError(ERROR_SUCCESS);
  const LONG_PTR style = GetWindowLongPtr(window, GWL_EXSTYLE);
  if (!style && GetLastError() != ERROR_SUCCESS) return false;
  const bool layered = (style & WS_EX_LAYERED) != 0;
  if (!layered && percent == 100) return true;
  if (!layered) {
    SetLastError(ERROR_SUCCESS);
    if (!SetWindowLongPtr(window, GWL_EXSTYLE, style | WS_EX_LAYERED) &&
        GetLastError() != ERROR_SUCCESS) {
      return false;
    }
  }
  const BYTE alpha = static_cast<BYTE>((percent * 255 + 50) / 100);
  BYTE actual = 0;
  DWORD flags = 0;
  if (SetLayeredWindowAttributes(window, 0, alpha, LWA_ALPHA) &&
      GetLayeredWindowAttributes(window, nullptr, &actual, &flags) &&
      (flags & LWA_ALPHA) && actual == alpha) {
    return true;
  }
  if (layered && percent != 100) return false;
  if (!SetWindowLongPtr(window, GWL_EXSTYLE, style & ~WS_EX_LAYERED)) {
    return false;
  }
  SetLastError(ERROR_SUCCESS);
  const auto restored = GetWindowLongPtr(window, GWL_EXSTYLE);
  return percent == 100 && !(restored & WS_EX_LAYERED) &&
         (restored || GetLastError() == ERROR_SUCCESS);
}

LRESULT CALLBACK DeclineAccessibilityQueries(HWND window, UINT message,
                                             WPARAM wparam, LPARAM lparam,
                                             UINT_PTR, DWORD_PTR) {
  if (message == WM_GETOBJECT) {
    return DefWindowProc(window, message, wparam, lparam);
  }
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(window, DeclineAccessibilityQueries, 0);
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

class ScopedDwmTransitionPause {
 public:
  explicit ScopedDwmTransitionPause(HWND window) : window_(window) {
    const BOOL disabled = TRUE;
    paused_ = SUCCEEDED(DwmSetWindowAttribute(
        window_, DWMWA_TRANSITIONS_FORCEDISABLED, &disabled, sizeof(disabled)));
  }

  ~ScopedDwmTransitionPause() {
    if (paused_) {
      const BOOL disabled = FALSE;
      DwmSetWindowAttribute(window_, DWMWA_TRANSITIONS_FORCEDISABLED, &disabled,
                            sizeof(disabled));
    }
  }

  ScopedDwmTransitionPause(const ScopedDwmTransitionPause&) = delete;
  ScopedDwmTransitionPause& operator=(const ScopedDwmTransitionPause&) = delete;

 private:
  HWND window_;
  bool paused_;
};

}  // namespace

class FlutterWindow::ChildResizeDeferScope {
 public:
  explicit ChildResizeDeferScope(FlutterWindow* window) : window_(window) {
    ++window_->child_resize_defer_depth_;
  }
  ~ChildResizeDeferScope() {
    if (--window_->child_resize_defer_depth_ == 0) {
      window_->deferred_child_resize_ = false;
      window_->SyncChildSize();
    }
  }
  ChildResizeDeferScope(const ChildResizeDeferScope&) = delete;
  ChildResizeDeferScope& operator=(const ChildResizeDeferScope&) = delete;

 private:
  FlutterWindow* window_;
};

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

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
  webview_bridge_ = std::make_unique<WebViewBridge>(
      GetHandle(), flutter_controller_->engine()->messenger());
  media_controls_ = std::make_unique<MediaControls>(
      GetHandle(), flutter_controller_->engine()->messenger());
  device_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "duanju/device",
          &flutter::StandardMethodCodec::GetInstance());
  device_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "registerWindowsExitMarker") {
          const auto* args = call.arguments();
          const auto* path = args ? std::get_if<std::string>(args) : nullptr;
          result->Success(flutter::EncodableValue(path && RegisterWindowsExitMarker(*path)));
          return;
        }
        if (call.method_name() == "setWindowOpacity") {
          const auto* args = call.arguments();
          const auto* percent = args ? std::get_if<int32_t>(args) : nullptr;
          result->Success(flutter::EncodableValue(
              percent && ApplyWindowOpacity(GetHandle(), *percent)));
          return;
        }
        if (call.method_name() == "setWindowBackdrop") {
          const auto* args = call.arguments();
          const auto* color = args ? std::get_if<int32_t>(args) : nullptr;
          if (!color) {
            result->Error("bad_args", "RGB color is required");
            return;
          }
          window_backdrop_ = RGB(*color >> 16, *color >> 8, *color);
          result->Success();
          return;
        }
        if (call.method_name() == "setMinimumSize") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const auto width = args ? DoubleArgument(*args, "width") : std::nullopt;
          const auto height = args ? DoubleArgument(*args, "height") : std::nullopt;
          if (!width || !height || !(*width >= 0) || !(*height >= 0)) {
            result->Error("bad_args", "width and height are required");
            return;
          }
          minimum_width_ = *width;
          minimum_height_ = *height;
          portrait_aspect_ =
              DoubleArgument(*args, "portraitAspect").value_or(0);
          result->Success();
          return;
        }
        if (call.method_name() == "setFullScreen") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool* enabled = nullptr;
          if (args) {
            const auto found = args->find(flutter::EncodableValue("enabled"));
            if (found != args->end()) enabled = std::get_if<bool>(&found->second);
          }
          if (!enabled) {
            result->Error("bad_args", "enabled is required");
            return;
          }
          SetFullScreen(*enabled);
          result->Success();
          return;
        }
        if (call.method_name() == "setMiniWindow") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool* enabled = nullptr;
          const double* aspect = nullptr;
          if (args) {
            const auto found = args->find(flutter::EncodableValue("enabled"));
            if (found != args->end()) enabled = std::get_if<bool>(&found->second);
            const auto ratio = args->find(flutter::EncodableValue("aspect"));
            if (ratio != args->end()) aspect = std::get_if<double>(&ratio->second);
          }
          if (!enabled || (*enabled && (!aspect || !(*aspect > 0)))) {
            result->Error("bad_args", "enabled and aspect are required");
            return;
          }
          if (!*enabled) {
            result->Success(ExitMiniWindow());
            return;
          }
          EnterMiniWindow(*aspect, *args);
          result->Success();
          return;
        }
        if (call.method_name() == "windowFrame") {
          result->Success(WindowFrame());
          return;
        }
        if (call.method_name() == "setWindowFrame") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args || !SetWindowFrame(*args)) {
            result->Error("bad_args", "left, top, width and height are required");
            return;
          }
          result->Success();
          return;
        }
        if (call.method_name() == "setBossKey") {
          result->Success(flutter::EncodableValue(SetBossKey(
              std::get_if<flutter::EncodableMap>(call.arguments()))));
          return;
        }
        if (call.method_name() == "setMiniEdgeSnap") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          edge_snap_.SetEnabled(args && BoolArgument(*args, "enabled"));
          result->Success();
          return;
        }
        if (call.method_name() != "playbackPower") {
          result->NotImplemented();
          return;
        }
        SYSTEM_POWER_STATUS power{};
        const bool known = GetSystemPowerStatus(&power) != 0;
        MEMORYSTATUSEX memory{};
        memory.dwLength = sizeof(memory);
        const bool memory_known = GlobalMemoryStatusEx(&memory) != 0;
        flutter::EncodableMap values;
        values[flutter::EncodableValue("batterySaver")] =
            flutter::EncodableValue(known && power.SystemStatusFlag == 1);
        values[flutter::EncodableValue("onBattery")] =
            flutter::EncodableValue(!known || power.ACLineStatus != 1);
        values[flutter::EncodableValue("lowMemory")] =
            flutter::EncodableValue(!memory_known || memory.ullTotalPhys < 4ULL * 1024 * 1024 * 1024);
        result->Success(flutter::EncodableValue(values));
      });
  if (FAILED(CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&taskbar_))) ||
      FAILED(taskbar_->HrInit())) {
    taskbar_.Reset();
  }
  edge_snap_.Init(GetHandle(), [this](bool hidden) {
    if (device_channel_) {
      device_channel_->InvokeMethod(
          "miniEdgeHidden", std::make_unique<flutter::EncodableValue>(hidden));
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  SetWindowSubclass(flutter_controller_->view()->GetNativeWindow(),
                    DeclineAccessibilityQueries, 0, 0);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    ShowWindow(GetHandle(), restore_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetFullScreen(bool enabled) {
  if (enabled == fullscreen_) {
    return;
  }
  HWND window = GetHandle();
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (enabled &&
      !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                      &monitor)) {
    return;
  }

  ScopedDwmTransitionPause pause(window);
  ChildResizeDeferScope defer(this);
  fullscreen_ = enabled;
  if (enabled) {
    placement_before_fullscreen_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(window, &placement_before_fullscreen_);
    SetWindowLong(window, GWL_STYLE,
                  GetWindowLong(window, GWL_STYLE) & ~WS_MAXIMIZE);
    const RECT target = monitor.rcMonitor;
    SetWindowPos(window, nullptr, target.left, target.top,
                 target.right - target.left, target.bottom - target.top,
                 SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  } else {
    if (placement_before_fullscreen_.showCmd == SW_SHOWMAXIMIZED) {
      SetWindowLong(window, GWL_STYLE,
                    GetWindowLong(window, GWL_STYLE) | WS_MAXIMIZE);
    }
    SetWindowPlacement(window, &placement_before_fullscreen_);
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
  }
  if (taskbar_) {
    taskbar_->MarkFullscreenWindow(window, enabled);
  }
  ScheduleResizeRecovery();
  flutter_controller_->ForceRedraw();
}

bool FlutterWindow::ResizeChildView(int left, int top, int width, int height) {
  if (!flutter_controller_ || !flutter_controller_->view()) {
    return false;
  }
  HWND child = flutter_controller_->view()->GetNativeWindow();
  if (!child) {
    return false;
  }
  RECT current{};
  POINT origin{0, 0};
  MapWindowPoints(child, GetHandle(), &origin, 1);
  if (GetClientRect(child, &current) && current.right == width &&
      current.bottom == height && origin.x == left && origin.y == top) {
    return false;
  }
  const auto started = std::chrono::steady_clock::now();
  SetWindowPos(child, nullptr, left, top, width, height,
               SWP_NOZORDER | SWP_NOACTIVATE);
  return std::chrono::steady_clock::now() - started >= kResizeTimeoutHint;
}

void FlutterWindow::FlushChildResize() {
  if (!child_resize_queued_) return;
  child_resize_queued_ = false;
  KillTimer(GetHandle(), kChildResizeTimerId);
  SyncChildSize();
}

void FlutterWindow::SyncChildSize() {
  RECT rect = GetClientArea();
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  HWND window = GetHandle();
  if (width <= 0 || height <= 0 || !window || IsIconic(window)) {
    ResizeChildView(rect.left, rect.top, width, height);
    CancelResizeRecovery();
    return;
  }
  const auto now = std::chrono::steady_clock::now();
  const bool had_recent_timeout =
      has_resize_timeout_ && now - last_resize_timeout_ <= kResizeRaceWindow;
  const bool timed_out = ResizeChildView(rect.left, rect.top, width, height);
  if (timed_out) {
    has_resize_timeout_ = true;
    last_resize_timeout_ = std::chrono::steady_clock::now();
  }
  if (had_recent_timeout || resize_recovery_pending_) {
    if (had_recent_timeout && !resize_recovery_pending_) {
      resize_recovery_attempts_ = 0;
    }
    ScheduleResizeRecovery();
  }
}

void FlutterWindow::ScheduleResizeRecovery() {
  HWND window = GetHandle();
  if (!window) return;
  resize_recovery_pending_ = true;
  if (in_size_move_) return;
  SetTimer(window, kResizeRecoveryTimerId, kResizeRecoveryDelayMs, nullptr);
}

void FlutterWindow::CancelResizeRecovery() {
  if (HWND window = GetHandle()) {
    KillTimer(window, kResizeRecoveryTimerId);
  }
  has_resize_timeout_ = false;
  resize_recovery_pending_ = false;
  resize_recovery_attempts_ = 0;
}

void FlutterWindow::RecoverStaleSurface() {
  HWND window = GetHandle();
  if (!window) return;
  KillTimer(window, kResizeRecoveryTimerId);
  if (!resize_recovery_pending_ || child_resize_defer_depth_ > 0 ||
      in_size_move_ || IsIconic(window)) {
    return;
  }
  RECT rect = GetClientArea();
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  if (width <= 0 || height <= 0 || !flutter_controller_ ||
      !flutter_controller_->view()) {
    CancelResizeRecovery();
    return;
  }
  HWND child = flutter_controller_->view()->GetNativeWindow();
  if (!child) {
    CancelResizeRecovery();
    return;
  }
  RECT child_rect{};
  GetClientRect(child, &child_rect);
  const int current_height = child_rect.bottom - child_rect.top;
  const int nudge_height =
      current_height == height + 1 ? height + 2 : height + 1;
  const bool nudge_timed_out =
      ResizeChildView(rect.left, rect.top, width, nudge_height);
  RECT latest = GetClientArea();
  const bool restore_timed_out = ResizeChildView(
      latest.left, latest.top, latest.right - latest.left,
      latest.bottom - latest.top);
  if (!nudge_timed_out && !restore_timed_out) {
    CancelResizeRecovery();
    return;
  }
  if (++resize_recovery_attempts_ < kMaxResizeRecoveryAttempts) {
    ScheduleResizeRecovery();
  } else {
    CancelResizeRecovery();
  }
}

void FlutterWindow::EnterMiniWindow(double aspect,
                                    const flutter::EncodableMap& args) {
  HWND window = GetHandle();
  const double scale = WindowScale(window);
  mini_aspect_ = aspect;
  edge_snap_.SetScale(scale);
  if (mini_) {
    edge_snap_.Reset();
    RECT frame;
    GetWindowRect(window, &frame);
    const SIZE size = MiniSize(
        aspect, std::max(frame.right - frame.left, frame.bottom - frame.top));
    SetWindowPos(window, nullptr, 0, 0, size.cx, size.cy,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    return;
  }
  {
    ChildResizeDeferScope defer(this);
    fullscreen_before_mini_ = fullscreen_;
    if (fullscreen_) {
      SetFullScreen(false);
    }
    placement_before_mini_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(window, &placement_before_mini_);
    if (IsZoomed(window)) {
      ShowWindow(window, SW_RESTORE);
    }
    const auto left = IntArgument(args, "left");
    const auto top = IntArgument(args, "top");
    const auto extent = IntArgument(args, "extent");
    RECT target{};
    bool placed = false;
    if (left && top && extent && *extent >= kMiniMinExtent * scale) {
      const SIZE size = MiniSize(aspect, *extent);
      target = {*left, *top, *left + size.cx, *top + size.cy};
      placed = MonitorFromRect(&target, MONITOR_DEFAULTTONULL) != nullptr;
    }
    if (!placed) {
      MONITORINFO monitor{};
      monitor.cbSize = sizeof(monitor);
      GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                     &monitor);
      const SIZE size = MiniSize(aspect, kMiniExtent * scale);
      const LONG margin = std::lround(kMiniMargin * scale);
      target.right = monitor.rcWork.right - margin;
      target.bottom = monitor.rcWork.bottom - margin;
      target.left = target.right - size.cx;
      target.top = target.bottom - size.cy;
    }
    style_before_mini_ = GetWindowLong(window, GWL_STYLE);
    SetWindowLong(window, GWL_STYLE, style_before_mini_ & ~WS_CAPTION);
    mini_ = true;
    edge_snap_.Reset();
    const auto on_top_arg = args.find(flutter::EncodableValue("alwaysOnTop"));
    const bool* on_top_value = on_top_arg == args.end()
                                   ? nullptr
                                   : std::get_if<bool>(&on_top_arg->second);
    const bool always_on_top = !on_top_value || *on_top_value;
    SetWindowPos(window, always_on_top ? HWND_TOPMOST : HWND_NOTOPMOST,
                 target.left, target.top, target.right - target.left,
                 target.bottom - target.top, SWP_FRAMECHANGED);
  }
  edge_snap_.SetMiniActive(true);
}

flutter::EncodableValue FlutterWindow::ExitMiniWindow() {
  if (!mini_) {
    return flutter::EncodableValue();
  }
  HWND window = GetHandle();
  edge_snap_.SetMiniActive(false);
  edge_snap_.Reset();
  RECT frame;
  GetWindowRect(window, &frame);
  {
    ChildResizeDeferScope defer(this);
    mini_ = false;
    SetWindowLong(window, GWL_STYLE, style_before_mini_);
    SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    SetWindowPlacement(window, &placement_before_mini_);
    if (fullscreen_before_mini_) {
      SetFullScreen(true);
    }
  }
  flutter::EncodableMap values;
  values[flutter::EncodableValue("left")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.left));
  values[flutter::EncodableValue("top")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.top));
  values[flutter::EncodableValue("extent")] = flutter::EncodableValue(
      static_cast<int32_t>(std::max(frame.right - frame.left,
                                    frame.bottom - frame.top)));
  return flutter::EncodableValue(values);
}

flutter::EncodableValue FlutterWindow::WindowFrame() {
  HWND window = GetHandle();
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  if (mini_) {
    placement = placement_before_mini_;
  } else if (fullscreen_) {
    placement = placement_before_fullscreen_;
  } else if (!GetWindowPlacement(window, &placement)) {
    return flutter::EncodableValue();
  }
  const bool minimized = placement.showCmd == SW_SHOWMINIMIZED;
  const bool maximized = placement.showCmd == SW_SHOWMAXIMIZED ||
      (minimized && (placement.flags & WPF_RESTORETOMAXIMIZED));
  RECT frame;
  if (mini_ || fullscreen_ || maximized || minimized) {
    frame = placement.rcNormalPosition;
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (GetMonitorInfo(MonitorFromRect(&frame, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
      OffsetRect(&frame, monitor.rcWork.left - monitor.rcMonitor.left,
                 monitor.rcWork.top - monitor.rcMonitor.top);
    }
  } else if (!GetWindowRect(window, &frame)) {
    return flutter::EncodableValue();
  }
  flutter::EncodableMap values;
  values[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(static_cast<int32_t>(maximized));
  values[flutter::EncodableValue("left")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.left));
  values[flutter::EncodableValue("top")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.top));
  values[flutter::EncodableValue("width")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.right - frame.left));
  values[flutter::EncodableValue("height")] =
      flutter::EncodableValue(static_cast<int32_t>(frame.bottom - frame.top));
  return flutter::EncodableValue(values);
}

bool FlutterWindow::SetWindowFrame(const flutter::EncodableMap& args) {
  const auto left = IntArgument(args, "left");
  const auto top = IntArgument(args, "top");
  const auto width = IntArgument(args, "width");
  const auto height = IntArgument(args, "height");
  if (!left || !top || !width || !height || *width <= 0 || *height <= 0) {
    return false;
  }
  HWND window = GetHandle();
  const int title = static_cast<int>(std::lround(40 * WindowScale(window)));
  RECT strip{*left, *top, *left + *width, *top + std::min(*height, title)};
  if (!MonitorFromRect(&strip, MONITOR_DEFAULTTONULL)) {
    restore_maximized_ = false;
    return true;
  }
  restore_maximized_ = BoolArgument(args, "maximized");
  {
    ChildResizeDeferScope defer(this);
    for (int pass = 0; pass < 2; ++pass) {
      SetWindowPos(window, nullptr, *left, *top, *width, *height,
                   SWP_NOZORDER | SWP_NOACTIVATE);
    }
    if (restore_maximized_ && IsWindowVisible(window)) {
      ShowWindow(window, SW_SHOWMAXIMIZED);
    }
  }
  return true;
}

void FlutterWindow::ApplyMinimumTrackSize(HWND window, MINMAXINFO* info) const {
  if (mini_ || minimum_width_ <= 0 || minimum_height_ <= 0) return;
  const double scale = WindowScale(window);
  LONG width = std::lround(minimum_width_ * scale);
  LONG height = std::lround(minimum_height_ * scale);
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                     &monitor)) {
    width = std::min(width, monitor.rcWork.right - monitor.rcWork.left);
    height = std::min(height, monitor.rcWork.bottom - monitor.rcWork.top);
  }
  info->ptMinTrackSize.x = std::max(info->ptMinTrackSize.x, width);
  info->ptMinTrackSize.y = std::max(info->ptMinTrackSize.y, height);
}

bool FlutterWindow::SetBossKey(const flutter::EncodableMap* args) {
  HWND window = GetHandle();
  UnregisterHotKey(window, kBossKeyId);
  if (!args) return true;
  const auto found = args->find(flutter::EncodableValue("key"));
  const auto* key =
      found == args->end() ? nullptr : std::get_if<std::string>(&found->second);
  const UINT code = key ? BossKeyCode(*key) : 0;
  if (!code) return false;
  UINT modifiers = MOD_NOREPEAT;
  if (BoolArgument(*args, "ctrl")) modifiers |= MOD_CONTROL;
  if (BoolArgument(*args, "alt")) modifiers |= MOD_ALT;
  if (BoolArgument(*args, "shift")) modifiers |= MOD_SHIFT;
  if (BoolArgument(*args, "meta")) modifiers |= MOD_WIN;
  return RegisterHotKey(window, kBossKeyId, modifiers, code) != 0;
}

void FlutterWindow::ToggleHidden() {
  HWND window = GetHandle();
  if (IsWindowVisible(window)) {
    boss_key_hidden_ = true;
    if (device_channel_) device_channel_->InvokeMethod("bossKeyHidden", nullptr);
    ShowWindow(window, SW_HIDE);
    return;
  }
  const bool restore_playback = boss_key_hidden_;
  boss_key_hidden_ = false;
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
  if (restore_playback && device_channel_) {
    device_channel_->InvokeMethod("bossKeyRestored", nullptr);
  }
}

void FlutterWindow::KeepVideoAspect(WPARAM edge, RECT* frame) {
  HWND window = GetHandle();
  const double scale = WindowScale(window);
  const double aspect = mini_ ? mini_aspect_ : portrait_aspect_;
  double border = 0;
  double title = 0;
  if (!mini_) {
    RECT outer{}, client{};
    if (!GetWindowRect(window, &outer) || !GetClientRect(window, &client)) {
      return;
    }
    border = outer.right - outer.left - client.right;
    title = outer.bottom - outer.top - client.bottom;
  }
  const bool vertical = edge == WMSZ_TOP || edge == WMSZ_BOTTOM;
  double height = vertical ? frame->bottom - frame->top - title
                           : (frame->right - frame->left - border) / aspect;
  if (mini_) {
    height = std::max(height, kMiniMinExtent * scale / std::max(1.0, aspect));
  } else {
    height = std::max({height, minimum_height_ * scale - title,
                       (minimum_width_ * scale - border) / aspect});
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
      const RECT& work = monitor.rcWork;
      height = std::min(height, work.bottom - work.top - title);
    }
  }
  double width = height * aspect + border;
  if (!mini_) {
    width = std::max(width, minimum_width_ * scale);
  }
  height += title;
  if (edge == WMSZ_LEFT || edge == WMSZ_TOPLEFT || edge == WMSZ_BOTTOMLEFT) {
    frame->left = frame->right - std::lround(width);
  } else {
    frame->right = frame->left + std::lround(width);
  }
  if (edge == WMSZ_TOP || edge == WMSZ_TOPLEFT || edge == WMSZ_TOPRIGHT) {
    frame->top = frame->bottom - std::lround(height);
  } else {
    frame->bottom = frame->top + std::lround(height);
  }
}

void FlutterWindow::OnDestroy() {
  HMODULE ffmpeg_runtime = nullptr;
  GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN, L"libffmpegkit.dll",
                     &ffmpeg_runtime);
  CancelResizeRecovery();
  UnregisterHotKey(GetHandle(), kBossKeyId);
  webview_bridge_.reset();
  media_controls_.reset();
  device_channel_.reset();
  taskbar_.Reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_WINDOWPOSCHANGED && boss_key_hidden_ &&
      (reinterpret_cast<const WINDOWPOS*>(lparam)->flags & SWP_SHOWWINDOW)) {
    boss_key_hidden_ = false;
    if (device_channel_) device_channel_->InvokeMethod("bossKeyShown", nullptr);
  }
  if (message == WM_ENDSESSION && wparam != FALSE) {
    MarkWindowsExitClean();
  }
  if (message == WM_ENTERSIZEMOVE) {
    in_size_move_ = true;
    KillTimer(hwnd, kResizeRecoveryTimerId);
    edge_snap_.SetDragActive(true);
  } else if (message == WM_MOVING) {
    edge_snap_.OnMoving(reinterpret_cast<RECT*>(lparam));
  } else if (message == WM_EXITSIZEMOVE) {
    in_size_move_ = false;
    FlushChildResize();
    edge_snap_.SetScale(WindowScale(hwnd));
    edge_snap_.OnDragFinished();
    if (resize_recovery_pending_) {
      ScheduleResizeRecovery();
    }
  }

  if (message == WM_GETMINMAXINFO) {
    if (flutter_controller_) {
      flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                     lparam);
    }
    ApplyMinimumTrackSize(hwnd, reinterpret_cast<MINMAXINFO*>(lparam));
    return 0;
  }

  if (message == WM_SIZE) {
    if (child_resize_defer_depth_ > 0) {
      deferred_child_resize_ = true;
    } else if (in_size_move_ && !mini_ && !fullscreen_ &&
               wparam == SIZE_RESTORED) {
      if (!child_resize_queued_) {
        child_resize_queued_ =
            SetTimer(hwnd, kChildResizeTimerId, kChildResizeIntervalMs,
                     nullptr) != 0;
        if (!child_resize_queued_) SyncChildSize();
      }
    } else {
      if (child_resize_queued_) {
        KillTimer(hwnd, kChildResizeTimerId);
        child_resize_queued_ = false;
      }
      SyncChildSize();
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
  if (message == WM_SIZE) {
    return 0;
  }

  switch (message) {
    case WM_NCCALCSIZE:
      if ((fullscreen_ || mini_) && wparam) {
        return 0;
      }
      break;
    case WM_NCACTIVATE:
      if (mini_) {
        return DefWindowProc(hwnd, message, wparam, -1);
      }
      break;
    case WM_ERASEBKGND: {
      const auto dc = reinterpret_cast<HDC>(wparam);
      SetDCBrushColor(dc, window_backdrop_);
      RECT client = GetClientArea();
      FillRect(dc, &client, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
      return 1;
    }
    case WM_SIZING:
      if (mini_ ||
          (!fullscreen_ && portrait_aspect_ > 0 && portrait_aspect_ < 1)) {
        KeepVideoAspect(wparam, reinterpret_cast<RECT*>(lparam));
        return TRUE;
      }
      break;
    case WM_SYSCOMMAND:
      if (mini_ && (wparam & 0xFFF0) == SC_MOVE) {
        const LONG style = GetWindowLong(hwnd, GWL_STYLE);
        SetWindowLong(hwnd, GWL_STYLE,
                      style & ~(WS_THICKFRAME | WS_MAXIMIZEBOX));
        const LRESULT moved = DefWindowProc(hwnd, message, wparam, lparam);
        SetWindowLong(hwnd, GWL_STYLE, style);
        return moved;
      }
      break;
    case WM_DPICHANGED:
      edge_snap_.SetScale(WindowScale(hwnd));
      break;
    case WM_TIMER:
      if (wparam == kChildResizeTimerId) {
        FlushChildResize();
        return 0;
      }
      if (wparam == mini_edge_snap::kTimerId) {
        edge_snap_.OnTimerTick();
        return 0;
      }
      if (wparam == kResizeRecoveryTimerId) {
        RecoverStaleSurface();
        return 0;
      }
      break;
    case WM_HOTKEY:
      if (wparam == kBossKeyId) {
        ToggleHidden();
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case MediaControls::kCommandMessage:
      if (media_controls_) media_controls_->HandleCommand(wparam, lparam);
      return 0;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
