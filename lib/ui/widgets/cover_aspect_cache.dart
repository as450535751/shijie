import 'package:flutter/widgets.dart';

/// 记住每部剧封面的真实宽高比，供瀑布流排版用。
///
/// 为什么需要：`Drama` 模型里没有封面尺寸，瀑布流要按图片实际比例
/// 算卡片高度，否则只能用一个固定比例，排出来还是整齐的格子。
///
/// 数据来源：`CoverImage` 解码出图后上报。首次未知时瀑布流用默认比例
/// 占位，拿到真实值后触发重排（会有一次跳动，换取更自然的错落）。
abstract final class CoverAspectCache {
  /// key 是 drama.id。
  static final Map<String, double> _aspects = {};

  /// 宽高比；未知返回 null。
  static double? of(String dramaId) => _aspects[dramaId];

  /// 记录宽高比。相同值不重复通知。
  static void record(String dramaId, double aspect) {
    if (dramaId.isEmpty || aspect <= 0 || !aspect.isFinite) return;
    final previous = _aspects[dramaId];
    if (previous != null && (previous - aspect).abs() < 0.01) return;
    _aspects[dramaId] = aspect;
    _CoverAspectChanges.publish(dramaId);
  }

  @visibleForTesting
  static void clear() {
    _aspects.clear();
    _CoverAspectChanges.publish(null);
  }
}

class CoverAspectBuilder extends StatelessWidget {
  const CoverAspectBuilder({
    super.key,
    required this.dramaIds,
    required this.builder,
  });

  final Iterable<String> dramaIds;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Visibility.of(context)
        ? _CoverAspectChanges(dramaIds.toSet())
        : const AlwaysStoppedAnimation(false),
    builder: (context, _) => builder(context),
  );
}

class _CoverAspectChanges extends ChangeNotifier {
  _CoverAspectChanges(this.ids);

  static final _active = <_CoverAspectChanges>{};
  final Set<String> ids;

  static void publish(String? id) {
    for (final watcher in _active.toList(growable: false)) {
      if (id == null || watcher.ids.contains(id)) watcher.notifyListeners();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (!hasListeners) _active.add(this);
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _active.remove(this);
  }
}
