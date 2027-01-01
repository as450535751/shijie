/// 发现页的陈列方式。
enum ExploreLayout {
  grid,
  wideGrid,
  listLeft,
  wideListLeft,
  list,
  listRight,
  waterfall,
  textOnly;

  static const maxManualTitleLines = 4;
  static const maxAutoTitleLines = 3;

  /// 解析存储值；未知值回落到网格。
  static ExploreLayout byName(Object? value) => switch (value) {
    final String name => values.firstWhere(
      (item) => item.name == name,
      orElse: () => ExploreLayout.grid,
    ),
    _ => ExploreLayout.grid,
  };

  String get label => switch (this) {
    ExploreLayout.grid => '竖图网格',
    ExploreLayout.wideGrid => '宽图网格',
    ExploreLayout.listLeft => '左侧竖图',
    ExploreLayout.wideListLeft => '左侧宽图',
    ExploreLayout.list => '单列大图',
    ExploreLayout.listRight => '右侧宽图',
    ExploreLayout.waterfall => '瀑布流',
    ExploreLayout.textOnly => '纯文字',
  };

  String? get columnsKey => switch (this) {
    ExploreLayout.grid => 'exploreColumns',
    ExploreLayout.wideGrid => 'exploreWideColumns',
    ExploreLayout.waterfall => 'waterfallColumns',
    _ => null,
  };
}
