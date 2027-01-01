import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/isle_controls.dart';
import '../widgets/slider_tile.dart';
import 'isle_playback_options.dart';

List<String> get _colorLabels => [
  tr('默认'),
  tr('白色'),
  tr('黄色'),
  tr('青色'),
  tr('粉色'),
  tr('绿色'),
];

class DanmakuSettings extends StatelessWidget {
  const DanmakuSettings({
    super.key,
    this.session,
    this.preferences,
    this.save,
    this.onFailure,
    this.dense = false,
    this.showToggle = false,
    this.showToggleTopDivider = true,
  }) : assert(
         session != null || (preferences != null && save != null),
         '需要 session，或者 preferences 与 save',
       );

  final PlaybackSession? session;
  final PlaybackPreferences? preferences;
  final ValueChanged<PlaybackPreferences>? save;
  final VoidCallback? onFailure;

  final bool dense;
  final bool showToggle;
  final bool showToggleTopDivider;

  PlaybackPreferences get _preferences =>
      preferences ?? session?.preferences ?? const PlaybackPreferences();

  Future<void> _apply(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure?.call();
    }
  }

  void _save(PlaybackPreferences next) => save?.call(next);

  double get _scale => _preferences.danmakuScale;
  double get _opacity => _preferences.danmakuOpacity;
  double get _stroke => _preferences.danmakuStroke;
  double get _shadow => _preferences.danmakuShadow;

  Widget _scaleTile() => SliderTile(
    title: tr('字号'),
    subtitle: tr('相对默认字号的比例'),
    value: _scale,
    min: danmakuScaleMin,
    max: danmakuScaleMax,
    divisions: 14,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuScale(value) ?? _asyncSave(scale: value),
    ),
  );

  Widget _opacityTile() => SliderTile(
    title: tr('透明度'),
    subtitle: tr('调低后弹幕更透，不挡画面'),
    value: _opacity,
    min: .1,
    max: 1,
    divisions: 18,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuOpacity(value) ?? _asyncSave(opacity: value),
    ),
  );

  Widget _strokeTile() => SliderTile(
    title: tr('描边'),
    subtitle: _stroke == 0 ? tr('关闭') : tr('描边越粗字越突出'),
    value: _stroke,
    min: danmakuStrokeMin,
    max: danmakuStrokeMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuStroke(value) ?? _asyncSave(stroke: value),
    ),
  );

  Widget _shadowTile() => SliderTile(
    title: tr('阴影'),
    subtitle: _shadow == 0 ? tr('关闭') : tr('阴影越浓字越清晰'),
    value: _shadow,
    min: danmakuShadowMin,
    max: danmakuShadowMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuShadow(value) ?? _asyncSave(shadow: value),
    ),
  );

  Widget _speedTile() => SliderTile(
    title: tr('滚动速度'),
    subtitle: tr('弹幕划过屏幕的快慢'),
    value: _preferences.danmakuSpeed,
    min: danmakuSpeedMin,
    max: danmakuSpeedMax,
    divisions: 15,
    label: (value) => '${value.toStringAsFixed(1)}x',
    onChanged: (value) => _apply(
      () => session?.setDanmakuSpeed(value) ?? _asyncSave(speed: value),
    ),
  );

  Future<void> _asyncSave({
    double? scale,
    int? color,
    double? opacity,
    double? stroke,
    double? shadow,
    bool? bold,
    DanmakuCoverage? coverage,
    double? speed,
    DanmakuMerge? merge,
    List<String>? words,
    bool? blockEnabled,
  }) async {
    _save(
      _preferences.copyWith(
        danmakuScale: scale,
        danmakuColor: color,
        danmakuOpacity: opacity,
        danmakuStroke: stroke,
        danmakuShadow: shadow,
        danmakuBold: bold,
        danmakuCoverage: coverage,
        danmakuSpeed: speed,
        danmakuMerge: merge,
        danmakuWords: words,
        danmakuBlockEnabled: blockEnabled,
      ),
    );
  }

  Future<void> _editWords(BuildContext context) async {
    final words = await showDialog<List<String>>(
      context: context,
      builder: (_) => _WordsDialog(initial: _preferences.danmakuWords),
    );
    if (words == null || !context.mounted) return;
    await _apply(
      () => session?.setDanmakuWords(words) ?? _asyncSave(words: words),
    );
  }

  Widget _toggle(
    BuildContext context, {
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool showTopDivider = true,
  }) {
    final theme = Theme.of(context);
    if (OperationSkin.isIsle(theme)) {
      return IsleTile(
        title: title,
        subtitle: subtitle,
        toggled: value,
        player: true,
        showTopDivider: showTopDivider,
        minHeight: dense ? 48 : 53,
        onTap: () => onChanged(!value),
      );
    }
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      minTileHeight: dense ? null : 58,
      title: Text(title, style: dense ? null : const TextStyle(fontSize: 16)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: dense
                  ? null
                  : TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
            ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _choice(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onPressed,
    int? color,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final avatar = switch (color) {
      null => null,
      defaultDanmakuColor => const Icon(Icons.palette_outlined, size: 18),
      _ when isle => Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: Color(color),
          shape: BoxShape.circle,
          border: Border.all(color: colors.onSurface.withValues(alpha: .25)),
        ),
      ),
      _ => CircleAvatar(backgroundColor: Color(color)),
    };
    if (isle) {
      return IslePlaybackChoice(
        label: label,
        selected: selected,
        onPressed: onPressed,
        icon: avatar,
      );
    }
    return ChoiceChip(
      avatar: avatar,
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      shape: const StadiumBorder(),
      side: BorderSide(
        color: selected ? Colors.transparent : colors.outlineVariant,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      onSelected: (_) => onPressed(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final playback = session;
    if (playback != null && !playback.danmakuSupported) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Text(tr('本集暂不支持弹幕'), textAlign: TextAlign.center),
      );
    }
    final preferences = _preferences;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final label = TextStyle(
      fontSize: 13,
      height: 1.4,
      color: colors.onSurfaceVariant,
    );
    final words = preferences.danmakuWords.isEmpty
        ? tr('添加屏蔽词后，含有这些词的弹幕将不再显示。')
        : tr('已设置 {0} 个屏蔽词', [preferences.danmakuWords.length]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showToggle && playback != null)
          _toggle(
            context,
            title: tr('显示弹幕'),
            value: playback.danmakuEnabled,
            onChanged: (_) => _apply(playback.toggleDanmaku),
            showTopDivider: showToggleTopDivider,
          ),
        _section(context, tr('弹幕屏蔽')),
        _toggle(
          context,
          title: tr('屏蔽弹幕'),
          subtitle: tr('隐藏含屏蔽词的弹幕，关闭后保留屏蔽词'),
          value: preferences.danmakuBlockEnabled,
          onChanged: (value) => _apply(
            () =>
                session?.setDanmakuBlockEnabled(value) ??
                _asyncSave(blockEnabled: value),
          ),
        ),
        if (isle)
          IsleTile(
            title: tr('管理屏蔽词'),
            subtitle: words,
            player: true,
            onTap: () => _editWords(context),
          )
        else
          Text(
            words,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: label,
          ),
        if (playback != null && preferences.danmakuWords.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ListenableBuilder(
              listenable: playback.danmaku,
              builder: (context, _) => Text(
                tr('当前已加载的弹幕中，屏蔽了 {0} 条', [playback.danmaku.blockedCount]),
                style: label,
              ),
            ),
          ),
        if (!isle) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FocusRing(
              radius: 20,
              child: OutlinedButton.icon(
                onPressed: () => _editWords(context),
                icon: const Icon(Icons.filter_alt_outlined, size: 18),
                label: Text(tr('管理屏蔽词')),
              ),
            ),
          ),
        ],
        _section(context, tr('外观')),
        _scaleTile(),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (index, color) in danmakuColors.indexed)
                _choice(
                  context,
                  color: color,
                  label: _colorLabels[index],
                  selected: preferences.danmakuColor == color,
                  onPressed: () => _apply(
                    () =>
                        session?.setDanmakuColor(color) ??
                        _asyncSave(color: color),
                  ),
                ),
            ],
          ),
        ),
        _opacityTile(),
        _toggle(
          context,
          title: tr('加粗'),
          subtitle: tr('加粗的字在亮背景上更清楚'),
          value: preferences.danmakuBold,
          onChanged: (value) => _apply(
            () => session?.setDanmakuBold(value) ?? _asyncSave(bold: value),
          ),
        ),
        _strokeTile(),
        _shadowTile(),
        _section(context, tr('滚动')),
        _speedTile(),
        _section(context, tr('合并重复')),
        Text(
          preferences.danmakuMerge == DanmakuMerge.off
              ? tr('关闭时每条弹幕单独滚动。')
              : tr('时间相近、文字完全相同的弹幕并成一条，后面标上出现的次数。'),
          style: label,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final merge in DanmakuMerge.values)
                _choice(
                  context,
                  label: merge.label,
                  selected: preferences.danmakuMerge == merge,
                  onPressed: () => _apply(
                    () =>
                        session?.setDanmakuMerge(merge) ??
                        _asyncSave(merge: merge),
                  ),
                ),
            ],
          ),
        ),
        _section(context, tr('显示区域')),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final coverage in DanmakuCoverage.values)
                _choice(
                  context,
                  label: coverage.label,
                  selected: preferences.danmakuCoverage == coverage,
                  onPressed: () => _apply(
                    () =>
                        session?.setDanmakuCoverage(coverage) ??
                        _asyncSave(coverage: coverage),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: EdgeInsets.fromLTRB(
      0,
      dense ? (OperationSkin.isIsle(Theme.of(context)) ? 16 : 18) : 20,
      0,
      8,
    ),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
        fontSize: dense ? null : 16,
        color: OperationSkin.isIsle(Theme.of(context))
            ? Theme.of(context).colorScheme.primary
            : null,
      ),
    ),
  );
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog({required this.initial});
  final List<String> initial;

  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  late final _controller = TextEditingController();
  late List<String> _words = [...widget.initial];
  String? _error;
  final _wordsScrollController = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    _wordsScrollController.dispose();
    super.dispose();
  }

  void _add() {
    final word = _controller.text.trim();
    if (word.isEmpty) return;
    if (word.length > danmakuWordLength) {
      setState(() => _error = tr('单个屏蔽词最多 {0} 个字', [danmakuWordLength]));
      return;
    }
    final key = normalizedSearchText(word);
    if (key.isEmpty) {
      setState(() => _error = tr('只有标点或空格的词无法匹配弹幕'));
      return;
    }
    if (_words.any((entry) => normalizedSearchText(entry) == key)) {
      setState(() => _error = tr('这个词已经在列表里了'));
      return;
    }
    setState(() {
      _words = [..._words, word];
      _error = null;
    });
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
      borderSide: BorderSide.none,
    );
    return AlertDialog(
      scrollable: isle,
      backgroundColor: isle ? colors.surfaceContainer : null,
      shape: isle
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(IsleTheme.bannerRadius),
            )
          : null,
      insetPadding: isle ? const EdgeInsets.all(16) : null,
      title: Text(tr('弹幕屏蔽词')),
      content: SizedBox(
        width: math.min(420.0, MediaQuery.sizeOf(context).width - 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: FormTextField(
                    controller: _controller,
                    maxLength: danmakuWordLength,
                    decoration: InputDecoration(
                      hintText: tr('输入要屏蔽的词'),
                      counterText: '',
                      filled: isle ? true : null,
                      fillColor: isle ? colors.surfaceContainerHigh : null,
                      border: isle ? fieldBorder : null,
                      focusedBorder: isle
                          ? fieldBorder.copyWith(
                              borderSide: BorderSide(
                                color: colors.primary,
                                width: 2,
                              ),
                            )
                          : null,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                FilledButton(onPressed: _add, child: Text(tr('添加'))),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              tr('屏蔽词 {0} 条', [_words.length]),
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  error,
                  style: TextStyle(fontSize: 13, color: colors.error),
                ),
              ),
            if (_words.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  tr('还没有屏蔽词'),
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              )
            else
              SizedBox(
                height: (_words.length * 48).clamp(48, 288).toDouble(),
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Scrollbar(
                    controller: _wordsScrollController,
                    thumbVisibility: true,
                    child: ListView.builder(
                      controller: _wordsScrollController,
                      primary: false,
                      itemCount: _words.length,
                      itemExtent: 48,
                      itemBuilder: (context, index) {
                        final word = _words[index];
                        return Padding(
                          padding: const EdgeInsets.only(left: 12, right: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Tooltip(
                                  message: word,
                                  child: Text(
                                    word,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: tr('删除屏蔽词'),
                                color: isle ? colors.error : null,
                                icon: Icon(
                                  isle
                                      ? Icons.delete_outline_rounded
                                      : Icons.close_rounded,
                                  size: 20,
                                ),
                                onPressed: () => setState(
                                  () => _words = [
                                    for (final entry in _words)
                                      if (entry != word) entry,
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _words),
            child: Text(tr('保存')),
          ),
        ),
      ],
    );
  }
}
