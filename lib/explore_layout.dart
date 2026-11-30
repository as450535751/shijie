/// 发现页的陈列方式。
///
/// 不同站源的封面形态差别很大：有的是竖版海报、有的是横向截图、
/// 有的标题很长。单一网格塞不下所有情况，所以给多种布局。
enum ExploreLayout {
  /// 网格：封面统一竖版比例，标题截断。适合标题短、封面规整。
  grid,

  /// 列表：单列大图，标题完整显示。适合封面是宽图、标题较长。
  list,

  listLeft,

  listRight,

  textOnly,

  /// 瀑布流：多列，卡片高度随标题行数变化。兼顾封面完整与信息密度。
  waterfall;

  /// 解析存储值；未知值回落到网格。
  static ExploreLayout byName(Object? value) => switch (value) {
    final String name => values.firstWhere(
      (item) => item.name == name,
      orElse: () => ExploreLayout.grid,
    ),
    _ => ExploreLayout.grid,
  };

  String get label => switch (this) {
    ExploreLayout.grid => '网格',
    ExploreLayout.list => '单列',
    ExploreLayout.listLeft => '详细',
    ExploreLayout.listRight => '列表',
    ExploreLayout.textOnly => '无图',
    ExploreLayout.waterfall => '瀑布流',
  };

  /// 该布局是否支持自定义列数。
  bool get adjustable => switch (this) {
    ExploreLayout.grid || ExploreLayout.waterfall => true,
    _ => false,
  };
}
