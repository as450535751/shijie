import '../../../local_store.dart';
import '../live_library.dart';
import 'live_plan.dart';

class LiveScheduleCatalog {
  LiveScheduleCatalog(this.store);

  final LocalStore store;
  final _favorites = _Channels(imports: false);
  final _imports = _Channels(imports: true);
  Object? _guide;
  final _programmes = <String, List<LiveProgramme>>{};

  LiveChannel? channel(LivePlan plan) {
    final data = store.liveLibrary;
    final favorite = _favorites.get(data['favorites'], plan.channelId);
    if (favorite != null) return favorite;
    return _imports.get(data['imports'], plan.channelId);
  }

  List<LiveProgramme> programmes(LiveChannel channel) {
    final guide = store.liveLibrary['guide'];
    if (!identical(_guide, guide)) {
      _guide = guide;
      _programmes.clear();
      if (guide is List) {
        for (final row in guide) {
          try {
            final item = LiveProgramme.read([row]).single;
            if (item.title.trim().isEmpty ||
                !item.stop.isAfter(item.start) ||
                item.start.year < 1970 ||
                item.stop.year > 9999) {
              continue;
            }
            (_programmes[item.channel] ??= []).add(item);
          } catch (_) {}
        }
      }
    }
    return _programmes[livePlanGuideId(channel)] ?? const [];
  }

  LiveProgramme? programme(LiveChannel channel, LivePlan plan) => programmes(
    channel,
  ).where((item) => plan.matches(channel, item)).firstOrNull;
}

class _Channels {
  _Channels({required this.imports});

  final bool imports;
  Object? _raw;
  final _byId = <String, LiveChannel>{};

  LiveChannel? get(Object? raw, String id) {
    if (!identical(raw, _raw)) {
      _raw = raw;
      _byId.clear();
      if (raw is List) {
        for (final row in raw) {
          try {
            final channel = LiveChannel.read([row]).single;
            if (channel.source.isEmpty ||
                channel.room.id.isEmpty ||
                (channel.source == importedLiveSource) != imports) {
              continue;
            }
            if (imports &&
                channel.headers.entries.any(
                  (pair) =>
                      pair.key.trim().isEmpty ||
                      pair.value.contains(RegExp(r'[\r\n\x00]')),
                )) {
              continue;
            }
            _byId[livePlanChannelId(channel)] = channel;
          } catch (_) {}
        }
      }
    }
    return _byId[id];
  }
}
