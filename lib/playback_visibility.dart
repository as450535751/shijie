import 'dart:ffi';
import 'dart:ui' show AppLifecycleState;

import 'package:window_manager/window_manager.dart';

import 'diary_service.dart';

typedef _WindowQuery = Int32 Function(IntPtr);
typedef PlaybackWindowState = ({bool visible, bool minimized});

class PlaybackVisibility {
  const PlaybackVisibility({this.readWindow});

  final PlaybackWindowState Function()? readWindow;

  static PlaybackVisibility _instance = const PlaybackVisibility();
  static PlaybackVisibility get instance => _instance;

  static Future<void> initializeWindows() async {
    try {
      final handle = await windowManager.getId();
      if (handle == 0) return;
      final user32 = DynamicLibrary.open('user32.dll');
      final isVisible = user32.lookupFunction<_WindowQuery, int Function(int)>(
        'IsWindowVisible',
      );
      final isIconic = user32.lookupFunction<_WindowQuery, int Function(int)>(
        'IsIconic',
      );
      _instance = PlaybackVisibility(
        readWindow: () =>
            (visible: isVisible(handle) != 0, minimized: isIconic(handle) != 0),
      );
    } catch (error) {
      DiaryService.add('[Play] Windows 窗口状态初始化失败：${error.runtimeType}');
    }
  }

  bool isVisible(AppLifecycleState? state) {
    final window = readWindow?.call();
    if (window != null) return window.visible && !window.minimized;
    return state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }
}
