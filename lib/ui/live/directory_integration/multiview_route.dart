import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../picture_in_picture.dart';
import '../../app_scope.dart';
import '../live_library.dart';
import '../multiview/live_multiview.dart';
import '../multiview/live_multiview_page.dart';
import 'live_directory_host.dart';

Future<void> showDirectoryMultiview(
  BuildContext context, {
  required Iterable<LiveChannel> channels,
  LiveChannel? initialChannel,
}) async {
  final service = LiveDirectoryHost.maybeOf(context);
  if (service == null || !service.current) return;
  final access = service.access;
  final available = <String, LiveChannel>{
    for (final item in channels)
      if (access.playable(item)) item.key: item,
    if (initialChannel != null && access.playable(initialChannel))
      initialChannel.key: initialChannel,
  }.values.toList();
  final conflict = service.multiviewConflict;
  if (conflict != null || available.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(conflict ?? tr('没有可用的直播频道'))));
    return;
  }
  final background = AppScope.of(context).backgroundPlayback;
  final sources = available.map((item) => item.source).toSet();
  final capabilities = LiveMultiviewCapabilities(
    maxStreams: desktopPlatform ? 4 : 2,
  );
  final page = LiveMultiviewPage(
    store: access.store,
    channels: available,
    initialChannel: initialChannel,
    capabilities: capabilities,
    allowsChannel: access.playable,
    conflictReason: () => service.multiviewConflict,
    loadMedia: (channel) async {
      if (!service.multiview || service.multiviewConflict != null) {
        throw StateError(tr('频道不可用'));
      }
      final media = await access.multiviewMedia(service.repository, channel);
      if (!service.multiview || service.multiviewConflict != null) {
        throw StateError(tr('频道不可用'));
      }
      return media;
    },
    onChannelStarted: (channel) {
      if (service.multiview && service.current) {
        unawaited(access.remember(channel).catchError((Object _) {}));
      }
    },
  );
  final route = MaterialPageRoute<void>(
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([
        access.store,
        PictureInPicture.instance,
        ?background,
      ]),
      builder: (context, _) {
        final reason = service.multiviewConflict;
        if (reason == null && sources.every(access.allowsSource)) return page;
        return Scaffold(
          appBar: AppBar(title: Text(tr('多画面直播'))),
          body: Center(child: Text(reason ?? tr('频道不可用'))),
        );
      },
    ),
  );
  await service.withMultiview(() async {
    await Navigator.of(context).push<void>(route);
    await route.completed;
  });
}
