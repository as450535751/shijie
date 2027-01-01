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
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import 'detail_access.dart';
import 'detail_page.dart';

Future<void> showSourceSwitchSheet(
  BuildContext context, {
  required LocalStore store,
  required Drama drama,
}) async {
  final epoch = store.profileEpoch;
  bool allowed() =>
      store.profileEpoch == epoch &&
      store.canBrowse &&
      store.allowsSource(drama.source);
  if (!allowed()) return;
  await showOperationSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => DetailAccess(
      store: store,
      allowed: allowed,
      builder: (_) =>
          _SourceSwitchSheet(store: store, drama: drama, epoch: epoch),
    ),
  );
}

class _SourceSwitchSheet extends StatefulWidget {
  const _SourceSwitchSheet({
    required this.store,
    required this.drama,
    required this.epoch,
  });

  final LocalStore store;
  final Drama drama;
  final int epoch;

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

  bool get _active =>
      mounted &&
      !_cancel.isCompleted &&
      widget.store.profileEpoch == widget.epoch &&
      widget.store.canBrowse &&
      widget.store.allowsSource(widget.drama.source);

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
      while (_active && cursor < sources.length) {
        final site = sources[cursor++];
        if (!widget.store.allowsSource(site.id)) continue;
        try {
          final page = await repository.searchCatalogPage(
            site.id,
            title,
            1,
            _cancel.future,
          );
          if (!_active) return;
          final allowed = _sources.map((source) => source.id).toSet();
          for (final item in page.items) {
            if (!allowed.contains(item.source)) continue;
            if (normalizedSearchText(item.title) != wanted) continue;
            if (!_seen.add('${item.source}:${item.id}')) continue;
            _candidates.add(item);
          }
        } catch (_) {}
        if (!_active) return;
        setState(() {
          _done++;
          _candidates.sort((a, b) => b.episodes.compareTo(a.episodes));
        });
      }
    }

    await Future.wait([
      for (var i = 0; i < math.min(6, sources.length); i++) worker(),
    ]);
    if (_active) setState(() => _loading = false);
  }

  void _open(Drama item) {
    if (!_active ||
        ModalRoute.isCurrentOf(context) != true ||
        !_sources.any((source) => source.id == item.source)) {
      return;
    }
    final store = widget.store;
    final navigator = Navigator.of(context);
    navigator.pop();
    openPage<void>(
      navigator.context,
      (_) => DetailPage(store: store, drama: item),
    );
  }

  void _openFullSearch() {
    if (!_active || ModalRoute.isCurrentOf(context) != true) return;
    final navigator = Navigator.of(context);
    navigator.pop();
    openTitleSearch(navigator.context, widget.store, widget.drama);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final allowed = _sources.map((source) => source.id).toSet();
    final candidates = _candidates
        .where((item) => allowed.contains(item.source))
        .toList();
    final total = allowed.length;
    final inset = pictorial
        ? PictorialTheme.pageInset
        : isle
        ? IsleTheme.pageInset
        : 20.0;
    final progress = _loading
        ? tr('正在搜索其它站源（{0}/{1}）…', [math.min(_done, total), total])
        : candidates.isEmpty
        ? tr('已搜索 {0} 个站源，没有找到同名剧集', [total])
        : tr('找到 {0} 个同名剧集', [candidates.length]);
    return SafeArea(
      top: false,
      child: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('换源'),
                          style: pictorial
                              ? theme.appBarTheme.titleTextStyle
                              : isle
                              ? theme.textTheme.titleLarge
                              : const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                ),
                        ),
                      ),
                      if (isle)
                        IconButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).closeButtonTooltip,
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close_rounded),
                        ),
                    ],
                  ),
                  if (isle)
                    Text(
                      widget.drama.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge,
                    ),
                  const SizedBox(height: 4),
                  Text(
                    progress,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (_loading && candidates.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (candidates.isEmpty)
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
                            radius: pictorial
                                ? PictorialTheme.controlRadius
                                : isle
                                ? IsleTheme.groupRadius
                                : 20,
                            child: FilledButton.tonal(
                              onPressed: _openFullSearch,
                              style: isle
                                  ? IsleTheme.tonalButton(colors)
                                  : null,
                              child: Text(tr('打开完整搜索')),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (candidates.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 16),
              sliver: SliverList.separated(
                itemCount: candidates.length,
                separatorBuilder: (_, _) => isle || pictorial
                    ? Divider(
                        height: 1,
                        indent: 66,
                        color: colors.outlineVariant,
                      )
                    : const SizedBox(height: 8),
                itemBuilder: (context, index) =>
                    _candidate(candidates[index], theme),
              ),
            ),
        ],
      ),
    );
  }

  Widget _candidate(Drama item, ThemeData theme) {
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final compact = OperationSkin.isIsle(theme) || pictorial;
    return Material(
      key: ValueKey((item.source, item.id)),
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(
        pictorial ? PictorialTheme.controlRadius : 14,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(item),
        child: Padding(
          padding: compact
              ? const EdgeInsets.symmetric(vertical: 12)
              : const EdgeInsets.all(12),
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
                        fontSize: compact ? 13 : 11,
                        fontWeight: FontWeight.w700,
                        color: colors.primary,
                      ),
                    ),
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compact ? 16 : 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (item.episodes > 0)
                      Text(
                        tr('共 {0} 集', [item.episodes]),
                        style: TextStyle(
                          fontSize: compact ? 13 : 12,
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
}
