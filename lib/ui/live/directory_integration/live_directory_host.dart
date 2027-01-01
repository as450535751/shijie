import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../app_language.dart';
import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../../picture_in_picture.dart';
import '../../app_scope.dart';
import '../live_library.dart';
import '../schedule/live_schedule.dart';
import '../schedule/live_schedule_host.dart';
import 'live_directory_service.dart';

export '../schedule/live_schedule.dart'
    show LiveScheduleLease, LiveScheduleRefusal, LiveScheduleStart;
export 'live_directory_service.dart';

class LiveDirectoryHost extends StatefulWidget {
  const LiveDirectoryHost({
    super.key,
    required this.store,
    required this.repository,
    required this.termsVersion,
    required this.child,
  });

  final LocalStore? store;
  final AppRepository repository;
  final int termsVersion;
  final Widget child;

  static LiveDirectoryService? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Scope>()?.service;

  @override
  State<LiveDirectoryHost> createState() => _LiveDirectoryHostState();
}

class _LiveDirectoryHostState extends State<LiveDirectoryHost> {
  LiveDirectoryService? _service;
  bool Function()? _backgroundActive;
  late final _recorder = LiveScheduleRecorder(
    allows: (channel) => _service?.allowsRecording(channel) == true,
    start: (request) async =>
        await _service?.recorder.start(request) ?? LiveScheduleRefusal.denied,
  );

  bool _allowsReminder(LiveChannel channel) =>
      _service?.access.allows(channel) == true;

  @override
  void initState() {
    super.initState();
    widget.store?.addListener(_refresh);
    _bind();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final background = AppScope.of(context).backgroundPlayback;
    _backgroundActive = () => background?.active == true;
  }

  @override
  void didUpdateWidget(LiveDirectoryHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store) {
      oldWidget.store?.removeListener(_refresh);
      widget.store?.addListener(_refresh);
    }
    if (widget.store != oldWidget.store ||
        widget.termsVersion != oldWidget.termsVersion ||
        widget.repository != oldWidget.repository) {
      _bind();
    }
  }

  bool get _enabled {
    final store = widget.store;
    return store != null &&
        store.canBrowse &&
        store.acceptedTerms >= widget.termsVersion;
  }

  void _refresh() {
    if (_enabled ? _service?.current != true : _service != null) {
      setState(_bind);
    }
  }

  void _release() {
    unawaited(_service?.close().catchError((Object _) {}));
    _service = null;
  }

  void _bind() {
    _release();
    if (!_enabled) return;
    _service = LiveDirectoryService(
      store: widget.store!,
      repository: widget.repository,
      termsVersion: widget.termsVersion,
      conflictReason: () {
        if (PictureInPicture.instance.shown) {
          return tr('小窗播放中暂不能开启多画面');
        }
        if (_backgroundActive?.call() == true) {
          return tr('请先关闭后台播放再开启多画面');
        }
        return null;
      },
    );
  }

  @override
  void dispose() {
    widget.store?.removeListener(_refresh);
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Scope(
    service: _service,
    child: LiveScheduleHost(
      store: _service?.access.store,
      repository: widget.repository,
      termsVersion: widget.termsVersion,
      recorder: _recorder,
      allowsReminder: _allowsReminder,
      child: widget.child,
    ),
  );
}

class _Scope extends InheritedWidget {
  const _Scope({required this.service, required super.child});

  final LiveDirectoryService? service;

  @override
  bool updateShouldNotify(_Scope oldWidget) => service != oldWidget.service;
}
