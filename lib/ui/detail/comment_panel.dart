import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../danmaku_emoji.dart';
import '../../models.dart';
import '../widgets/group_card.dart';
import '../widgets/status_view.dart';

InlineSpan commentRichSpan(String text, TextStyle style, TextScaler scaler) {
  final segments = parseDanmakuSegments(text);
  if (segments.length == 1 && segments.first.text != null) {
    return TextSpan(text: text, style: style);
  }
  final extent = danmakuEmojiExtent(
    fontSize: style.fontSize ?? 14,
    textScaler: scaler,
  );
  return TextSpan(
    style: style,
    children: [
      for (final segment in segments)
        if (segment.text != null)
          TextSpan(text: segment.text, style: style)
        else
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Image.asset(
              segment.asset!,
              width: extent,
              height: extent,
              filterQuality: FilterQuality.medium,
              errorBuilder: (context, error, stackTrace) =>
                  Text('🙂', style: style),
            ),
          ),
    ],
  );
}

class CommentPanel extends StatefulWidget {
  const CommentPanel({
    super.key,
    required this.drama,
    required this.repository,
    required this.sectionSize,
    required this.bodySize,
    required this.summarySize,
    this.onCollapse,
  });

  final Drama drama;
  final AppRepository repository;
  final double sectionSize;
  final VoidCallback? onCollapse;
  final double bodySize;
  final double summarySize;

  @override
  State<CommentPanel> createState() => _CommentPanelState();
}

class _CommentPanelState extends State<CommentPanel> {
  final _items = <DramaComment>[];
  int _total = 0;
  bool _hasMore = false;
  String _nextCursor = '';
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  int get _count => _total > 0 ? _total : _items.length;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final page = await widget.repository.comments(widget.drama);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _total = page.total;
        _hasMore = page.hasMore;
        _nextCursor = page.nextCursor;
        _loading = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$failure';
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _load();
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    try {
      final page = await widget.repository.comments(
        widget.drama,
        cursor: _nextCursor,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _total = page.total;
        _hasMore = page.hasMore;
        _nextCursor = page.nextCursor;
        _loadingMore = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _error = '$failure';
      });
    }
  }

  String _relativeTime(int timeMs) {
    if (timeMs <= 0) return '';
    final at = DateTime.fromMillisecondsSinceEpoch(timeMs);
    final diff = DateTime.now().difference(at);
    if (diff.isNegative || diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes}分钟前';
    if (diff.inDays < 1) return '${diff.inHours}小时前';
    if (diff.inDays < 2) return '昨天';
    final month = at.month.toString().padLeft(2, '0');
    final day = at.day.toString().padLeft(2, '0');
    return '${at.year}-$month-$day';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(colors),
            const SizedBox(height: 10),
            if (_loading)
              const _CommentStateCard(
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            else if (_error != null && _items.isEmpty)
              StatusView(
                title: '评论加载失败',
                message: _error,
                icon: Icons.error_outline_rounded,
                action: '重试',
                onAction: _retry,
              )
            else if (_items.isEmpty)
              const _CommentStateCard(child: Text('暂无评论'))
            else
              GroupCard(
                children: [
                  for (var i = 0; i < _items.length; i++) ...[
                    _commentTile(_items[i], colors),
                    if (i < _items.length - 1)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: colors.outlineVariant.withValues(alpha: 0.6),
                      ),
                  ],
                ],
              ),
            const SizedBox(height: 10),
            _footer(colors),
            const SizedBox(height: 8),
          ],
        ),
        if (!_loading)
          Positioned(
            right: 12,
            bottom: 0,
            child: IgnorePointer(child: _countBadge(colors)),
          ),
      ],
    );
  }

  Widget _header(ColorScheme colors) => Row(
    children: [
      Text(
        '评论',
        style: TextStyle(
          fontSize: widget.sectionSize,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(width: 8),
      if (!_loading) _countBadge(colors),
      const Spacer(),
      if (widget.onCollapse != null)
        TextButton(
          onPressed: widget.onCollapse,
          style: TextButton.styleFrom(
            minimumSize: const Size(88, 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          child: const Text('收起评论'),
        ),
    ],
  );

  Widget _countBadge(ColorScheme colors) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(
      color: colors.primary.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      '$_count 条',
      style: TextStyle(
        fontSize: widget.summarySize,
        height: 1.2,
        fontWeight: FontWeight.w600,
        color: colors.primary,
      ),
    ),
  );

  Widget _commentTile(DramaComment comment, ColorScheme colors) {
    final time = _relativeTime(comment.timeMs);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  comment.user,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: widget.bodySize,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (time.isNotEmpty) ...[
                const SizedBox(width: 12),
                Text(
                  time,
                  style: TextStyle(
                    fontSize: widget.summarySize,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text.rich(
            commentRichSpan(
              comment.text,
              TextStyle(
                fontSize: widget.bodySize,
                height: 1.55,
                color: colors.onSurfaceVariant,
              ),
              MediaQuery.textScalerOf(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(ColorScheme colors) {
    if (_error != null && _items.isNotEmpty) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 4,
        children: [
          Flexible(
            child: Text(
              _error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: widget.summarySize,
                color: colors.error,
              ),
            ),
          ),
          TextButton(
            onPressed: _hasMore ? _loadMore : _retry,
            child: const Text('重试'),
          ),
        ],
      );
    }
    if (_hasMore) {
      return Center(
        child: FilledButton.tonalIcon(
          onPressed: _loadingMore ? null : _loadMore,
          icon: _loadingMore
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.expand_more_rounded, size: 18),
          label: Text(_loadingMore ? '加载中' : '加载更多'),
        ),
      );
    }
    return Center(
      child: Text(
        '没有更多评论',
        style: TextStyle(
          fontSize: widget.summarySize,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _CommentStateCard extends StatelessWidget {
  const _CommentStateCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    borderRadius: BorderRadius.circular(20),
    clipBehavior: Clip.antiAlias,
    child: SizedBox(height: 132, child: Center(child: child)),
  );
}
