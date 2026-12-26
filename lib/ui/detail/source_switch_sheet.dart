import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import 'detail_page.dart';

Future<void> showSourceSwitchSheet(
  BuildContext context, {
  required LocalStore store,
  required Drama drama,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _SourceSwitchSheet(store: store, drama: drama),
);

class _SourceSwitchSheet extends StatefulWidget {
  const _SourceSwitchSheet({required this.store, required this.drama});

  final LocalStore store;
  final Drama drama;

  @override
  State<_SourceSwitchSheet> createState() => _SourceSwitchSheetState();
}

class _SourceSwitchSheetState extends State<_SourceSwitchSheet> {
  final _candidates = <Drama>[];
  final _seen = <String>{};
  final _cancel = Completer<void>();
  int _done = 0;
  bool _loading = true;
  bool _started = false;

  List<SourceSite> get _sources => [
    for (final site in widget.store.sources)
      if (site.onlineSearch &&
          site.id != widget.drama.source &&
          site.id != 'quark')
        site,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_search());
  }

  @override
  void dispose() {
    if (!_cancel.isCompleted) _cancel.complete();
    super.dispose();
  }

  Future<void> _search() async {
    final repository = AppScope.of(context).repository;
    final sources = _sources;
    final title = widget.drama.title.trim();
    final wanted = normalizedSearchText(title);
    if (sources.isEmpty || wanted.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    var cursor = 0;
    Future<void> worker() async {
      while (mounted && cursor < sources.length) {
        final site = sources[cursor++];
        try {
          final page = await repository.searchCatalogPage(
            site.id,
            title,
            1,
            _cancel.future,
          );
          if (!mounted) return;
          for (final item in page.items) {
            if (item.source == widget.drama.source &&
                item.id == widget.drama.id) {
              continue;
            }
            if (normalizedSearchText(item.title) != wanted) continue;
            if (!_seen.add('${item.source}:${item.id}')) continue;
            _candidates.add(item);
          }
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _done++;
          _candidates.sort((a, b) => b.episodes.compareTo(a.episodes));
        });
      }
    }

    await Future.wait([
      for (var i = 0; i < math.min(6, sources.length); i++) worker(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  void _open(Drama item) {
    final navigator = Navigator.of(context);
    navigator.pop();
    openPage<void>(
      navigator.context,
      (_) => DetailPage(store: widget.store, drama: item),
    );
  }

  void _openFullSearch() {
    final navigator = Navigator.of(context);
    navigator.pop();
    openTitleSearch(navigator.context, widget.store, widget.drama);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final total = _sources.length;
    final progress = _loading
        ? tr('正在搜索其它站源（{0}/{1}）…', [_done, total])
        : _candidates.isEmpty
        ? tr('已搜索 {0} 个站源，没有找到同名剧集', [total])
        : tr('找到 {0} 个同名剧集', [_candidates.length]);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('换源'),
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              progress,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            if (_loading && _candidates.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_candidates.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr('可以打开完整搜索，手动挑选其它站源的结果。'),
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FocusRing(
                      radius: 20,
                      child: FilledButton.tonal(
                        onPressed: _openFullSearch,
                        child: Text(tr('打开完整搜索')),
                      ),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _candidates.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) =>
                      _candidate(_candidates[index], colors),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _candidate(Drama item, ColorScheme colors) => Material(
    color: colors.surfaceContainer,
    borderRadius: BorderRadius.circular(14),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => _open(item),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          spacing: 12,
          children: [
            SizedBox(
              width: 54,
              height: 72,
              child: DramaCover(drama: item, radius: 10),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    SourceSite.byId(item.source).name,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: colors.primary,
                    ),
                  ),
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.episodes > 0)
                    Text(
                      tr('共 {0} 集', [item.episodes]),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
          ],
        ),
      ),
    ),
  );
}
