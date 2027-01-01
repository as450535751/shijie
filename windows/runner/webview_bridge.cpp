#include "webview_bridge.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#ifdef SHIJIE_WEBVIEW2
#include <shlobj.h>
#include <shlwapi.h>
#include <urlmon.h>
#include <wrl.h>
#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>
#endif

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Result = flutter::MethodResult<Value>;
using Channel = flutter::MethodChannel<Value>;

constexpr char kUnavailable[] = "站源网页渲染能力不可用，需要支持隔离会话的 Microsoft Edge WebView2 运行时";

void ShowUnavailable(HWND owner) {
  MessageBoxW(owner, L"当前设备的站源验证不可用，需要 Microsoft Edge WebView2 运行时。",
              L"站源验证", MB_OK | MB_ICONINFORMATION);
}

#ifdef SHIJIE_WEBVIEW2
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;

constexpr UINT_PTR kTimer = 1;
constexpr UINT kDone = 101;
constexpr UINT kCancel = 102;
constexpr UINT kFinish = WM_APP + 1;
constexpr int kToolbar = 42;

bool RuntimeAvailable() {
  LPWSTR version = nullptr;
  const HRESULT status = GetAvailableCoreWebView2BrowserVersionString(nullptr, &version);
  CoTaskMemFree(version);
  return SUCCEEDED(status);
}

const Value* Find(const Map& map, const char* key) {
  const auto it = map.find(Value(key));
  return it == map.end() ? nullptr : &it->second;
}

std::string String(const Map& map, const char* key) {
  const auto* value = Find(map, key);
  const auto* text = value ? std::get_if<std::string>(value) : nullptr;
  return text ? *text : std::string();
}

int64_t Number(const Map& map, const char* key) {
  if (const auto* value = Find(map, key)) {
    if (const auto* value32 = std::get_if<int32_t>(value)) return *value32;
    if (const auto* value64 = std::get_if<int64_t>(value)) return *value64;
  }
  return 0;
}

std::wstring Wide(std::string_view text) {
  const int size = static_cast<int>(text.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), size, nullptr, 0);
  std::wstring output(length, L'\0');
  if (length) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), size, output.data(), length);
  return output;
}

std::string Utf8(std::wstring_view text) {
  const int size = static_cast<int>(text.size());
  const int length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), size, nullptr, 0, nullptr, nullptr);
  std::string output(length, '\0');
  if (length) WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), size, output.data(), length, nullptr, nullptr);
  return output;
}

std::wstring Take(LPWSTR text) {
  std::wstring value(text ? text : L"");
  CoTaskMemFree(text);
  return value;
}

std::wstring HttpsHost(const std::wstring& url) {
  if (!url.starts_with(L"https://") || url.size() > 4096 ||
      url.find_first_of(L"\\ \t\r\n") != std::wstring::npos) return {};
  ComPtr<IUri> parsed;
  if (FAILED(CreateUri(url.c_str(), Uri_CREATE_CANONICALIZE, 0, &parsed))) return {};
  DWORD host_type = 0;
  DWORD port = 0;
  BOOL credentials = TRUE;
  if (FAILED(parsed->GetHostType(&host_type)) || host_type != Uri_HOST_DNS ||
      FAILED(parsed->GetPort(&port)) || port != 443 ||
      FAILED(parsed->HasProperty(Uri_PROPERTY_USER_INFO, &credentials)) || credentials) return {};
  BSTR host = nullptr;
  if (FAILED(parsed->GetHost(&host))) return {};
  std::wstring result(host, SysStringLen(host));
  SysFreeString(host);
  if (result.find(L'.') == std::wstring::npos || result.ends_with(L'.')) return {};
  return result;
}

std::wstring ProfilePath(bool manual) {
  PWSTR path = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &path))) return {};
  auto base = Take(path);
  return base + (manual ? L"\\Shijie\\WebView2Verification" : L"\\Shijie\\WebView2Render");
}

std::wstring SelectorScript(const std::wstring& selector) {
  std::wstring script = L"(() => { try { if (!document.querySelector(\"";
  constexpr wchar_t hex[] = L"0123456789abcdef";
  for (const auto ch : selector) {
    script += L"\\u";
    for (int shift = 12; shift >= 0; shift -= 4) script += hex[(ch >> shift) & 15];
  }
  script += L"\") || document.readyState === 'loading') return null;"
            L"const html = document.documentElement.outerHTML;"
            L"return html.length > 262144 ? 1 : html; } catch (_) { return 2; } })()";
  return script;
}
#endif
}  // namespace

#ifdef SHIJIE_WEBVIEW2
class WebViewBridge::Session : public std::enable_shared_from_this<Session> {
 public:
  Session(HWND owner, Channel* channel, bool manual, std::unique_ptr<Result> result)
      : owner_(owner), channel_(channel), manual_(manual), result_(std::move(result)) {}

  bool active() const { return result_ != nullptr; }

  void Start(const Map& args) {
    url_ = Wide(String(args, "url"));
    host_ = HttpsHost(url_);
    auto remaining = int64_t{5 * 60 * 1000};
    if (!manual_) {
      const auto now = std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch()).count();
      const auto deadline = Number(args, "deadlineMs");
      remaining = deadline > now ? std::min<int64_t>(deadline - now, 15000) : 0;
      if (remaining == 0) return Finish("render_timeout", "网页渲染等待就绪超时");
      token_ = String(args, "resourceToken");
      const auto selector = Wide(String(args, "readySelector"));
      if (selector.empty() || selector.size() > 512 || selector.find(L'\0') != std::wstring::npos || token_.size() != 64) {
        return Finish("render_arguments", "网页渲染参数无效");
      }
      script_ = SelectorScript(selector);
      if (GetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", nullptr, 0) ||
          GetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", nullptr, 0) ||
          GetEnvironmentVariableW(L"WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", nullptr, 0)) {
        return Finish("render_unavailable", kUnavailable);
      }
    }
    if (host_.empty() || url_.find(L'\0') != std::wstring::npos) return Finish("render_url", "站源网页地址无效");
    deadline_ = GetTickCount64() + static_cast<ULONGLONG>(remaining);
    if (GetForegroundWindow() != owner_) return Finish("render_foreground", "网页渲染仅可在应用前台使用");
    const auto path = ProfilePath(manual_);
    if (path.empty() || !CreateHost()) return Finish("render_unavailable", kUnavailable);
    if (!SetTimer(window_, kTimer, 125, nullptr)) return Finish("render_unavailable", kUnavailable);
    const auto options = Make<CoreWebView2EnvironmentOptions>();
    if (!options) return Finish("render_unavailable", kUnavailable);
    if (!manual_ && FAILED(options->put_AdditionalBrowserArguments(
            L"--proxy-server=http://shijie-render.invalid:9 --proxy-bypass-list=<-loopback> "
            L"--host-resolver-rules=\"MAP * ~NOTFOUND\" --disable-background-networking "
            L"--force-webrtc-ip-handling-policy=disable_non_proxied_udp"))) {
      return Finish("render_unavailable", kUnavailable);
    }
    auto callback = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
        [weak = weak_from_this()](HRESULT status, ICoreWebView2Environment* environment) -> HRESULT {
          if (auto self = weak.lock(); self && self->active()) self->OnEnvironment(status, environment);
          return S_OK;
        });
    if (FAILED(CreateCoreWebView2EnvironmentWithOptions(nullptr, path.c_str(), options.Get(), callback.Get()))) {
      Finish("render_unavailable", kUnavailable);
    }
  }

  void Finish(const char* code = nullptr, const char* message = nullptr, Map values = {}) {
    if (!active()) return;
    auto result = std::move(result_);
    if (view_) view_->Stop();
    if (controller_) controller_->Close();
    view_.Reset();
    controller_.Reset();
    environment_.Reset();
    if (window_) {
      KillTimer(window_, kTimer);
      DestroyWindow(window_);
      window_ = nullptr;
    }
    if (code && !manual_) {
      result->Error(code, message);
    } else {
      if (code && manual_ && std::string_view(code) == "render_unavailable") ShowUnavailable(owner_);
      values[Value("ok")] = Value(!code && !values.empty());
      result->Success(Value(std::move(values)));
    }
  }

 private:
  bool CreateHost() {
    static constexpr wchar_t kClass[] = L"SHIJIE_SOURCE_WEBVIEW";
    static const bool registered = [] {
      WNDCLASSW wc{};
      wc.lpfnWndProc = WindowProc;
      wc.hInstance = GetModuleHandleW(nullptr);
      wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
      wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
      wc.lpszClassName = kClass;
      return RegisterClassW(&wc) != 0;
    }();
    if (!registered) return false;
    const std::wstring title = L"站源人工验证 · 独立会话 — " + host_;
    RECT parent{};
    GetWindowRect(owner_, &parent);
    const int width = std::min(1000L, parent.right - parent.left);
    const int height = std::min(750L, parent.bottom - parent.top);
    window_ = CreateWindowExW(WS_EX_TOOLWINDOW, kClass, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        parent.left + (parent.right - parent.left - width) / 2,
        parent.top + (parent.bottom - parent.top - height) / 2,
        std::max(width, 540), std::max(height, 380), owner_, nullptr, GetModuleHandleW(nullptr), this);
    if (!window_) return false;
    if (manual_) {
      cancel_ = CreateWindowW(L"BUTTON", L"取消", WS_CHILD | WS_VISIBLE | WS_TABSTOP, 0, 0, 0, 0,
                             window_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(kCancel)), nullptr, nullptr);
      done_ = CreateWindowW(L"BUTTON", L"关闭并重试", WS_CHILD | WS_VISIBLE | WS_TABSTOP | WS_DISABLED, 0, 0, 0, 0,
                           window_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(kDone)), nullptr, nullptr);
      if (!cancel_ || !done_) return false;
      Arrange();
      ShowWindow(window_, SW_SHOW);
    }
    return true;
  }

  static LRESULT CALLBACK WindowProc(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
      auto* create = reinterpret_cast<CREATESTRUCTW*>(lp);
      SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* self = reinterpret_cast<Session*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (!self) return DefWindowProcW(window, msg, wp, lp);
    switch (msg) {
      case WM_CLOSE: self->Finish(); return 0;
      case WM_SIZE: self->Arrange(); return 0;
      case WM_TIMER: if (wp == kTimer) self->Tick(); return 0;
      case WM_COMMAND:
        if (LOWORD(wp) == kCancel) self->Finish();
        if (LOWORD(wp) == kDone && self->manual_ && self->view_) {
          self->Finish(nullptr, nullptr, self->content_loaded_ ? Map{{Value("completed"), Value(true)}} : Map{});
        }
        return 0;
      case kFinish:
        self->Finish("render_load", "网页渲染已停止，或页面导航超出站源授权范围");
        return 0;
      default: return DefWindowProcW(window, msg, wp, lp);
    }
  }

  void Arrange() {
    if (!window_) return;
    RECT rect{};
    GetClientRect(window_, &rect);
    if (manual_) {
      MoveWindow(cancel_, 8, 6, 80, 30, TRUE);
      MoveWindow(done_, 96, 6, 130, 30, TRUE);
      rect.top = kToolbar;
    }
    if (controller_) controller_->put_Bounds(rect);
  }

  void OnEnvironment(HRESULT status, ICoreWebView2Environment* environment) {
    ComPtr<ICoreWebView2Environment10> isolated;
    if (FAILED(status) || !environment || FAILED(environment->QueryInterface(IID_PPV_ARGS(&isolated)))) {
      return Finish("render_unavailable", kUnavailable);
    }
    environment_ = environment;
    ComPtr<ICoreWebView2ControllerOptions> options;
    static unsigned long long next_profile = 0;
    const auto profile = L"session-" + std::to_wstring(GetCurrentProcessId()) + L"-" +
        std::to_wstring(GetTickCount64()) + L"-" + std::to_wstring(++next_profile);
    if (FAILED(isolated->CreateCoreWebView2ControllerOptions(&options)) || !options ||
        FAILED(options->put_ProfileName(profile.c_str())) || FAILED(options->put_IsInPrivateModeEnabled(TRUE))) {
      return Finish("render_unavailable", kUnavailable);
    }
    auto callback = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
        [weak = weak_from_this()](HRESULT result, ICoreWebView2Controller* controller) -> HRESULT {
          if (auto self = weak.lock(); self && self->active()) self->OnController(result, controller);
          else if (controller) controller->Close();
          return S_OK;
        });
    if (FAILED(isolated->CreateCoreWebView2ControllerWithOptions(window_, options.Get(), callback.Get()))) {
      Finish("render_unavailable", kUnavailable);
    }
  }

  void OnController(HRESULT status, ICoreWebView2Controller* controller) {
    if (FAILED(status) || !controller) return Finish("render_unavailable", kUnavailable);
    controller_ = controller;
    ComPtr<ICoreWebView2Controller4> drop;
    ComPtr<ICoreWebView2Settings> settings;
    ComPtr<ICoreWebView2Settings4> autofill;
    if (FAILED(controller_->get_CoreWebView2(&view_)) || !view_ || FAILED(view_->get_Settings(&settings)) ||
        !settings || FAILED(settings.As(&autofill)) || FAILED(controller_.As(&drop)) ||
        FAILED(drop->put_AllowExternalDrop(FALSE)) || FAILED(settings->put_AreDevToolsEnabled(FALSE)) ||
        FAILED(settings->put_AreDefaultContextMenusEnabled(FALSE)) || FAILED(settings->put_AreHostObjectsAllowed(FALSE)) ||
        FAILED(settings->put_IsWebMessageEnabled(FALSE)) || FAILED(autofill->put_IsPasswordAutosaveEnabled(FALSE)) ||
        FAILED(autofill->put_IsGeneralAutofillEnabled(FALSE)) || !InstallHandlers()) {
      return Finish("render_unavailable", kUnavailable);
    }
    Arrange();
    controller_->put_IsVisible(TRUE);
    if (FAILED(view_->Navigate(url_.c_str()))) return Finish("render_load", "网页渲染加载失败");
  }

  bool InstallHandlers() {
    EventRegistrationToken registration{};
    auto weak = weak_from_this();
    ComPtr<ICoreWebView2_4> download;
    if (FAILED(view_.As(&download))) return false;
    if (FAILED(view_->add_NavigationStarting(Callback<ICoreWebView2NavigationStartingEventHandler>(
        [weak](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
          const auto self = weak.lock();
          if (!self || !self->active()) return args->put_Cancel(TRUE);
          LPWSTR uri = nullptr;
          args->get_Uri(&uri);
          const auto host = HttpsHost(Take(uri));
          if (host != self->host_ || (!self->manual_ && self->navigation_started_)) {
            if (!self->manual_) PostMessageW(self->window_, kFinish, 0, 0);
            return args->put_Cancel(TRUE);
          }
          self->navigation_started_ = true;
          return S_OK;
        }).Get(), &registration)) ||
        FAILED(view_->add_NewWindowRequested(Callback<ICoreWebView2NewWindowRequestedEventHandler>(
            [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
              return args->put_Handled(TRUE);
            }).Get(), &registration)) ||
        FAILED(view_->add_PermissionRequested(Callback<ICoreWebView2PermissionRequestedEventHandler>(
            [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* args) -> HRESULT {
              return args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
            }).Get(), &registration)) ||
        FAILED(download->add_DownloadStarting(Callback<ICoreWebView2DownloadStartingEventHandler>(
            [](ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* args) -> HRESULT {
              args->put_Handled(TRUE);
              return args->put_Cancel(TRUE);
            }).Get(), &registration)) ||
        FAILED(view_->add_ProcessFailed(Callback<ICoreWebView2ProcessFailedEventHandler>(
            [weak](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs*) -> HRESULT {
              if (const auto self = weak.lock(); self && self->active()) PostMessageW(self->window_, kFinish, 0, 0);
              return S_OK;
            }).Get(), &registration)) ||
        FAILED(view_->add_ContentLoading(Callback<ICoreWebView2ContentLoadingEventHandler>(
            [weak](ICoreWebView2*, ICoreWebView2ContentLoadingEventArgs* args) -> HRESULT {
              if (const auto self = weak.lock(); self && self->active()) {
                BOOL error = TRUE;
                args->get_IsErrorPage(&error);
                if (error && !self->manual_) PostMessageW(self->window_, kFinish, 0, 0);
                if (!error) {
                  self->content_loaded_ = true;
                  if (self->manual_) EnableWindow(self->done_, TRUE);
                }
              }
              return S_OK;
            }).Get(), &registration))) return false;
    if (manual_) return true;
    ComPtr<ICoreWebView2_22> resources;
    return SUCCEEDED(view_.As(&resources)) &&
        SUCCEEDED(resources->AddWebResourceRequestedFilterWithRequestSourceKinds(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
            COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_ALL)) &&
        SUCCEEDED(view_->add_WebResourceRequested(Callback<ICoreWebView2WebResourceRequestedEventHandler>(
            [weak](ICoreWebView2*, ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
              if (const auto self = weak.lock(); self && self->active()) self->RequestResource(args);
              return S_OK;
            }).Get(), &registration));
  }

  void RequestResource(ICoreWebView2WebResourceRequestedEventArgs* args) {
    COREWEBVIEW2_WEB_RESOURCE_CONTEXT context{};
    ComPtr<ICoreWebView2WebResourceRequest> request;
    LPWSTR uri = nullptr;
    LPWSTR method = nullptr;
    if (FAILED(args->get_ResourceContext(&context)) || FAILED(args->get_Request(&request)) || !request ||
        FAILED(request->get_Uri(&uri))) return Respond(args, nullptr);
    const auto url = Take(uri);
    if (HttpsHost(url).empty() || FAILED(request->get_Method(&method))) return Respond(args, nullptr);
    const auto verb = Take(method);
    if (verb != L"GET" && verb != L"HEAD" && verb != L"OPTIONS") return Respond(args, nullptr);
    const bool document = context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT;
    if (document && resource_document_seen_) return Respond(args, nullptr);
    if (document) resource_document_seen_ = true;
    Map headers;
    ComPtr<ICoreWebView2HttpRequestHeaders> incoming;
    if (SUCCEEDED(request->get_Headers(&incoming)) && incoming) {
      for (const auto* key : {L"Accept", L"Accept-Language", L"Origin", L"Referer",
                              L"Access-Control-Request-Method", L"Access-Control-Request-Headers"}) {
        LPWSTR value = nullptr;
        BOOL contains = FALSE;
        if (SUCCEEDED(incoming->Contains(key, &contains)) && contains && SUCCEEDED(incoming->GetHeader(key, &value))) {
          auto utf8 = Utf8(Take(value));
          if (utf8.size() <= 2048) headers[Value(Utf8(key))] = Value(std::move(utf8));
        }
      }
    }
    ComPtr<ICoreWebView2Deferral> deferral;
    if (FAILED(args->GetDeferral(&deferral)) || !deferral) return Respond(args, nullptr);
    auto complete = [weak = weak_from_this(), event = ComPtr<ICoreWebView2WebResourceRequestedEventArgs>(args),
                     deferral](const Value* value) {
      if (const auto self = weak.lock(); self && self->active()) {
        self->Respond(event.Get(), value ? std::get_if<Map>(value) : nullptr);
      }
      deferral->Complete();
    };
    channel_->InvokeMethod("renderResource", std::make_unique<Value>(Map{
        {Value("token"), Value(token_)}, {Value("url"), Value(Utf8(url))},
        {Value("method"), Value(Utf8(verb))}, {Value("document"), Value(document)},
        {Value("headers"), Value(std::move(headers))}}),
        std::make_unique<flutter::MethodResultFunctions<Value>>(complete,
            [complete](const std::string&, const std::string&, const Value*) { complete(nullptr); },
            [complete]() { complete(nullptr); }));
  }

  void Respond(ICoreWebView2WebResourceRequestedEventArgs* args, const Map* values) {
    int status = 403;
    std::wstring headers = L"Cache-Control: no-store\r\n";
    const std::vector<uint8_t>* bytes = nullptr;
    if (values) {
      const auto code = Number(*values, "status");
      if (code >= 200 && code < 300) {
        status = static_cast<int>(code);
        headers = Wide(String(*values, "headers"));
        const auto* value = Find(*values, "body");
        if (value) bytes = std::get_if<std::vector<uint8_t>>(value);
      }
    }
    ComPtr<IStream> body;
    if (bytes && !bytes->empty()) body.Attach(SHCreateMemStream(bytes->data(), static_cast<UINT>(bytes->size())));
    ComPtr<ICoreWebView2WebResourceResponse> response;
    if (SUCCEEDED(environment_->CreateWebResourceResponse(body.Get(), status, status == 403 ? L"Forbidden" : L"OK",
                                                            headers.c_str(), &response)) && response) {
      args->put_Response(response.Get());
    }
  }

  void Tick() {
    if (GetTickCount64() >= deadline_) return Finish("render_timeout", "网页渲染等待就绪超时");
    if (manual_) return;
    if (GetForegroundWindow() != owner_) return Finish("render_foreground", "应用离开前台，网页渲染已取消");
    if (!content_loaded_ || polling_ || !view_) return;
    polling_ = true;
    auto callback = Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
        [weak = weak_from_this()](HRESULT status, LPCWSTR output) -> HRESULT {
          const auto self = weak.lock();
          if (!self || !self->active()) return S_OK;
          self->polling_ = false;
          if (GetTickCount64() >= self->deadline_) return S_OK;
          if (GetForegroundWindow() != self->owner_) {
            self->Finish("render_foreground", "应用离开前台，网页渲染已取消");
            return S_OK;
          }
          const std::wstring_view snapshot = output ? output : L"null";
          if (FAILED(status)) self->Finish("render_load", "网页渲染失败");
          else if (snapshot == L"1") self->Finish("render_too_large", "渲染后的 HTML 超过大小限制");
          else if (snapshot == L"2") self->Finish("render_selector", "网页渲染就绪选择器无效");
          else if (snapshot.starts_with(L'"')) {
            LPWSTR source = nullptr;
            self->view_->get_Source(&source);
            self->Finish(nullptr, nullptr, {{Value("url"), Value(Utf8(Take(source)))},
                                             {Value("snapshot"), Value(Utf8(snapshot))}});
          }
          return S_OK;
        });
    if (FAILED(view_->ExecuteScript(script_.c_str(), callback.Get()))) Finish("render_load", "网页渲染失败");
  }

  const HWND owner_;
  Channel* const channel_;
  const bool manual_;
  std::unique_ptr<Result> result_;
  HWND window_ = nullptr;
  HWND cancel_ = nullptr;
  HWND done_ = nullptr;
  ULONGLONG deadline_ = 0;
  bool content_loaded_ = false;
  bool navigation_started_ = false;
  bool resource_document_seen_ = false;
  bool polling_ = false;
  std::wstring url_;
  std::wstring host_;
  std::wstring script_;
  std::string token_;
  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> view_;
};
#endif

WebViewBridge::WebViewBridge(HWND owner, flutter::BinaryMessenger* messenger)
    : owner_(owner), channel_(messenger, "duanju/webview", &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const flutter::MethodCall<Value>& call, std::unique_ptr<Result> result) {
    const bool manual = call.method_name() == "openChallenge";
    bool available = false;
#ifdef SHIJIE_WEBVIEW2
    available = RuntimeAvailable();
#endif
    if (call.method_name() == "renderAvailable") return result->Success(Value(available));
    if (!manual && call.method_name() != "renderPage") return result->NotImplemented();
    if (!available) {
      if (!manual) return result->Error("render_unavailable", kUnavailable);
      ShowUnavailable(owner_);
      return result->Success(Value(Map{{Value("ok"), Value(false)}}));
    }
#ifdef SHIJIE_WEBVIEW2
    const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    if (!args) return result->Error("render_arguments", "网页渲染参数无效");
    if (session_ && session_->active()) {
      if (manual) return result->Success(Value(Map{{Value("ok"), Value(false)}}));
      return result->Error("render_busy", "当前已有站源网页在渲染或等待验证");
    }
    session_ = std::make_shared<Session>(owner_, &channel_, manual, std::move(result));
    session_->Start(*args);
#endif
  });
}

WebViewBridge::~WebViewBridge() {
  channel_.SetMethodCallHandler(nullptr);
#ifdef SHIJIE_WEBVIEW2
  if (session_) session_->Finish();
#endif
}
