import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart';
import '../widgets/library_layout.dart';

class ExploreJumpPanel extends StatefulWidget {
  const ExploreJumpPanel({
    super.key,
    required this.television,
    required this.sourcePages,
    required this.currentPage,
    required this.capacity,
    required this.totalPages,
    required this.pageCount,
    required this.jump,
  });

  final bool television;
  final bool sourcePages;
  final int currentPage;
  final int capacity;
  final int? totalPages;
  final int pageCount;
  final Future<int> Function(
    int page,
    bool Function() cancelled,
    void Function(int completed, int target) progress,
  )
  jump;

  @override
  State<ExploreJumpPanel> createState() => _ExploreJumpPanelState();
}

class _ExploreJumpPanelState extends State<ExploreJumpPanel> {
  late int _selected;
  late final FixedExtentScrollController _wheel;
  bool _busy = false;
  bool _cancelled = false;
  String? _error;
  (int, int)? _progress;

  @override
  void initState() {
    super.initState();
    _selected = widget.currentPage.clamp(1, widget.pageCount);
    _wheel = FixedExtentScrollController(initialItem: _selected - 1);
  }

  @override
  void dispose() {
    _wheel.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = null;
    });
    try {
      final index = await widget.jump(_selected, () => _cancelled, (
        completed,
        target,
      ) {
        if (mounted && !_cancelled) {
          setState(() => _progress = (completed, target));
        }
      });
      if (!mounted || _cancelled) return;
      Navigator.of(context).pop(index >= 0 ? index : null);
    } catch (error) {
      if (mounted && !_cancelled) {
        setState(() {
          _error = error.toString();
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final actionRadius = pictorial ? PictorialTheme.controlRadius : 20.0;
    final numberStyle = pictorial
        ? PictorialTheme.number(theme.textTheme.titleMedium!)
        : theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600);
    final row = math.max(48.0, LibraryLayout.searchHeight(context));
    final progress = _progress;
    final total = widget.totalPages;
    final status = widget.sourcePages
        ? total == null
              ? tr('站源页 · 当前第 {0} 页', [_selected])
              : tr('站源页 · 第 {0} / {1} 页', [_selected, total])
        : tr('第 {0} 页 · 每页 {1} 部', [_selected, widget.capacity]);
    return AlertDialog(
      scrollable: true,
      backgroundColor: isle ? colors.surfaceContainer : null,
      shape: isle
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
            )
          : null,
      insetPadding: EdgeInsets.all(LibraryLayout.inset(context)),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            tr('选择页'),
            style: pictorial
                ? theme.dialogTheme.titleTextStyle
                : theme.textTheme.titleLarge,
          ),
          Text(
            status,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: widget.television ? 300 : 280,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: row * 3,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  ListWheelScrollView.useDelegate(
                    itemExtent: row,
                    overAndUnderCenterOpacity: 0.3,
                    controller: _wheel,
                    physics: _busy
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    onSelectedItemChanged: _busy
                        ? null
                        : (index) => setState(() => _selected = index + 1),
                    childDelegate: ListWheelChildBuilderDelegate(
                      childCount: widget.pageCount,
                      builder: (context, index) => Center(
                        child: Text(
                          '${index + 1}',
                          style: numberStyle?.copyWith(
                            color: (isle || pictorial) && index + 1 == _selected
                                ? colors.primary
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: row,
                    left: 0,
                    right: 0,
                    child: Divider(
                      height: 1,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  Positioned(
                    bottom: row,
                    left: 0,
                    right: 0,
                    child: Divider(
                      height: 1,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: progress == null || progress.$2 <= 0
                    ? null
                    : (progress.$1 / progress.$2).clamp(0.0, 1.0),
              ),
              const SizedBox(height: 8),
              Text(
                progress == null
                    ? tr('正在跳页…')
                    : tr('已加载 {0} / {1} 部', [progress.$1, progress.$2]),
              ),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: actionRadius,
          child: TextButton(
            onPressed: () {
              _cancelled = true;
              Navigator.of(context).pop();
            },
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: actionRadius,
          child: FilledButton(
            onPressed: _busy ? null : _submit,
            child: Text(tr('确认')),
          ),
        ),
      ],
    );
  }
}
