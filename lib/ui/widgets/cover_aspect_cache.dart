import 'package:flutter/foundation.dart';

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

  /// 有新尺寸时自增，瀑布流监听它重排。
  static final ValueNotifier<int> revision = ValueNotifier(0);

  /// 宽高比；未知返回 null。
  static double? of(String dramaId) => _aspects[dramaId];

  /// 记录宽高比。相同值不重复通知。
  static void record(String dramaId, double aspect) {
    if (dramaId.isEmpty || aspect <= 0 || !aspect.isFinite) return;
    final previous = _aspects[dramaId];
    if (previous != null && (previous - aspect).abs() < 0.01) return;
    _aspects[dramaId] = aspect;
    revision.value++;
  }

  @visibleForTesting
  static void clear() {
    _aspects.clear();
    revision.value++;
  }
}
