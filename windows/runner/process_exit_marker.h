#ifndef RUNNER_PROCESS_EXIT_MARKER_H_
#define RUNNER_PROCESS_EXIT_MARKER_H_

#include <windows.h>

#include <string>
#include <string_view>

inline std::wstring& WindowsExitMarkerPath() {
  static std::wstring path;
  return path;
}

inline bool RegisterWindowsExitMarker(const std::string& path) {
  if (path.empty() || path.size() > 32767 || path.find('\0') != std::string::npos) {
    return false;
  }
  const auto size = static_cast<int>(path.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        path.data(), size, nullptr, 0);
  if (length == 0) return false;
  std::wstring wide_path(length, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path.data(), size,
                          wide_path.data(), length)) {
    return false;
  }
  const auto separator = wide_path.find_last_of(L"\\/");
  if (separator == std::wstring::npos ||
      std::wstring_view(wide_path).substr(separator + 1) !=
          L"windows-process-session.json") {
    return false;
  }
  WindowsExitMarkerPath() = wide_path;
  return true;
}

inline void MarkWindowsExitClean() {
  const auto& path = WindowsExitMarkerPath();
  if (!path.empty()) DeleteFileW(path.c_str());
}

#endif
