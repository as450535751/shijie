import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'picture_in_picture.dart';
import 'webdav_sync.dart';
import 'wide_window.dart';

const _key = 'mainWindow';

Future<void> rememberWindowFrame({bool rememberMaximized = false}) async {
  final preferences = await SharedPreferences.getInstance();
  final values = preferences
      .getString(_key)
      ?.split(',')
      .map(int.tryParse)
      .toList();
  if (values != null &&
      (values.length == 4 || (rememberMaximized && values.length == 5)) &&
      !values.contains(null)) {
    try {
      await AppDevice.channel.invokeMethod<void>('setWindowFrame', {
        'left': values[0],
        'top': values[1],
        'width': values[2],
        'height': values[3],
        if (rememberMaximized)
          'maximized': values.length == 5 && values[4] == 1,
      });
    } catch (_) {}
  }
  final keeper = _WindowFrameKeeper(preferences, rememberMaximized);
  windowManager.addListener(keeper);
  await guardDesktopWindowClose(
    saveFrame: rememberMaximized ? keeper._queueSave : null,
  );
}

Future<void> guardDesktopWindowClose({
  Future<void> Function()? saveFrame,
}) async {
  final guard = _DesktopExitGuard(saveFrame);
  windowManager.addListener(guard);
  try {
    await windowManager.setPreventClose(true);
  } catch (_) {
    windowManager.removeListener(guard);
    rethrow;
  }
}

class _WindowFrameKeeper with WindowListener {
  _WindowFrameKeeper(this.preferences, this.rememberMaximized);
  final SharedPreferences preferences;
  final bool rememberMaximized;
  Future<void> _pending = Future.value();

  Future<void> _queueSave() {
    if (!rememberMaximized) return _save();
    return _pending = _pending.then((_) => _save());
  }

  Future<void> _save() async {
    if (WideWindow.instance.active) return;
    if (!rememberMaximized && PictureInPicture.instance.window) return;
    try {
      final frame = await AppDevice.channel.invokeMapMethod<String, num>(
        'windowFrame',
      );
      if (frame case {
        'left': final left,
        'top': final top,
        'width': final width,
        'height': final height,
      }) {
        await preferences.setString(
          _key,
          [
            left,
            top,
            width,
            height,
            if (rememberMaximized) frame['maximized'] ?? 0,
          ].map((value) => value.round()).join(','),
        );
      }
    } catch (_) {}
  }

  @override
  void onWindowMoved() => unawaited(_queueSave());

  @override
  void onWindowResized() => unawaited(_queueSave());

  @override
  void onWindowUnmaximize() => unawaited(_queueSave());

  @override
  void onWindowMaximize() {
    if (rememberMaximized) unawaited(_queueSave());
  }

  @override
  void onWindowMinimize() {
    if (rememberMaximized) unawaited(_queueSave());
  }
}

class _DesktopExitGuard with WindowListener {
  _DesktopExitGuard(this.saveFrame);
  final Future<void> Function()? saveFrame;
  bool _closing = false;

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await Future.wait([
        WebDavSyncController.prepareForExit(),
        if (saveFrame case final save?) save(),
      ]);
      await windowManager.setPreventClose(false);
      await windowManager.close();
      windowManager.removeListener(this);
    } catch (_) {
      try {
        await windowManager.setPreventClose(true);
      } catch (_) {}
      WebDavSyncController.cancelExit();
      _closing = false;
    }
  }
}
