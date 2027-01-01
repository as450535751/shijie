import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../episode_download_selection.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../player/episode_download_marks.dart';
import '../player/episode_grid.dart';
import '../search/library_controls.dart';
import '../theme/motion.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import 'download_actions.dart';
import 'download_skin.dart';

class DownloadPickerPage extends StatefulWidget {
  const DownloadPickerPage({
    super.key,
    required this.store,
    required this.detail,
    this.initialRouteName,
  });
  final LocalStore store;
  final DramaDetail detail;
  final String? initialRouteName;

  @override
  State<DownloadPickerPage> createState() => _DownloadPickerPageState();
}

class _DownloadPickerPageState extends State<DownloadPickerPage> {
  late final EpisodeDownloadSelection _selection;
  late final EpisodeDownloadMarks _marks;
  late final int _profileEpoch;
  ModalRoute<dynamic>? _route;
  bool _invalidated = false;
  bool _submitting = false;

  List<Episode> get _episodes => widget.detail.episodes;
  bool get _allowed =>
      !_invalidated &&
      _profileEpoch == widget.store.profileEpoch &&
      widget.store.canDownload &&
      widget.store.allowsSource(widget.detail.drama.source);

  @override
  void initState() {
    super.initState();
    _profileEpoch = widget.store.profileEpoch;
    widget.store.addListener(_storeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_route != null) return;
    _route = ModalRoute.of(context);
    _marks = EpisodeDownloadMarks(AppScope.of(context).repository)
      ..addListener(_marksChanged);
    _selection = EpisodeDownloadSelection(
      _episodes,
      routeName: widget.initialRouteName,
      includeVip: widget.store.downloadPreferences.includeVip,
      locked: _marks.locked,
    );
    if (_allowed && _marks.repository.supportsDownloads) {
      _marks.watch(widget.detail);
    } else {
      _invalidate();
    }
  }

  void _marksChanged() {
    if (mounted && _allowed) setState(_selection.removeLocked);
  }

  void _storeChanged() {
    if (mounted && !_allowed) _invalidate();
  }

  void _invalidate() {
    if (_invalidated) return;
    _invalidated = true;
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _marks.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final route = _route;
    if (_submitting || !_allowed || route == null || !route.isCurrent) return;
    final indexes = _selection.selectedIndexes;
    if (indexes.isEmpty) return;
    setState(() => _submitting = true);
    final added = await downloadEpisodes(context, widget.store, widget.detail, [
      for (final index in indexes) _episodes[index],
    ]);
    if (!mounted || !_allowed || !route.isActive) return;
    if (added && route.isCurrent) {
      route.navigator?.pop();
    } else {
      setState(() => _submitting = false);
    }
  }

  Widget _selectAllButton({bool compact = false}) {
    final all = _selection.allSelected;
    final label = all ? tr('取消全选') : tr('全选');
    final toggle = _submitting ? null : () => setState(_selection.toggleAll);
    return LibraryButtonFocus(
      child: compact
          ? IconButton(
              tooltip: label,
              onPressed: toggle,
              icon: Icon(
                all ? Icons.deselect_rounded : Icons.select_all_rounded,
              ),
            )
          : TextButton(
              onPressed: toggle,
              child: FadeSwitcher(
                duration: Motion.short,
                child: Text(label, key: ValueKey(all)),
              ),
            ),
    );
  }

  Widget _submitButton() => LibraryButtonFocus(
    child: FilledButton.icon(
      onPressed: _selection.count == 0 || _submitting ? null : _submit,
      icon: ToggleIconSwitcher(
        child: _submitting
            ? const SizedBox.square(
                key: ValueKey(true),
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(
                Icons.download_rounded,
                key: ValueKey(false),
                size: 18,
              ),
      ),
      label: AnimatedSize(
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        child: Text(
          _selection.count == 0 ? tr('下载') : tr('下载 {0} 集', [_selection.count]),
        ),
      ),
    ),
  );

  Widget _legend(double inset) {
    final colors = Theme.of(context).colorScheme;
    final pictorial = isPictorialDownloadSkin(context);
    final style = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    Widget mark(IconData icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(icon, size: 14, color: colors.onSurfaceVariant),
        Flexible(
          flex: pictorial ? 1 : 0,
          child: Text(label, style: style),
        ),
      ],
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 0),
      child: Wrap(
        spacing: 16,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          mark(Icons.check_rounded, tr('已下载')),
          mark(Icons.arrow_downward_rounded, tr('下载中')),
          if (_episodes.any((episode) => episode.vip))
            Text(
              tr('VIP 集可能只包含试看内容'),
              style: style.copyWith(color: colors.tertiary),
            ),
        ],
      ),
    );
  }

  Widget _grid({
    required double inset,
    required double minCellWidth,
    required bool touch,
  }) => EpisodeGrid(
    episodes: _episodes,
    current: -1,
    selection: _selection,
    selectionEnabled: !_submitting,
    downloaded: _marks.downloaded,
    downloading: _marks.downloading,
    minCellWidth: minCellWidth,
    inset: inset,
    touch: touch,
    header: _legend(inset),
    onSelectionChanged: () => setState(() {}),
    onPick: (_) {},
  );

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const SizedBox.shrink();
    final form = AppScope.formFactorOf(context);
    final pictorial = isPictorialDownloadSkin(context);
    if (form == FormFactor.phone) {
      final inset = downloadPageInset(context, phone: true);
      final compact =
          pictorial &&
          MediaQuery.sizeOf(context).width -
                  MediaQuery.paddingOf(context).horizontal <
              124 +
                  MediaQuery.textScalerOf(context).scale(14) *
                      (englishActive ? 22 : 13);
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: pictorial
              ? LibraryLayout.toolbarHeight(context)
              : null,
          title: Text(tr('下载选集')),
          actions: [
            _selectAllButton(compact: compact),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: _grid(inset: inset, minCellWidth: 60, touch: true),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset, 8, inset, 12),
            child: ConstrainedBox(
              constraints: pictorial
                  ? const BoxConstraints(minHeight: 48)
                  : const BoxConstraints.tightFor(height: 48),
              child: _submitButton(),
            ),
          ),
        ),
      );
    }
    final inset = downloadPageInset(context, phone: false);
    final title = Text(
      tr('下载选集'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: downloadPageTitle(context),
    );
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (pictorial)
              LibraryToolbar(
                leading: const BackButton(),
                title: title,
                actions: [_selectAllButton(), _submitButton()],
              )
            else
              Padding(
                padding: downloadHeaderPadding(context),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 8,
                    children: [
                      const BackButton(),
                      Expanded(child: Semantics(header: true, child: title)),
                      _selectAllButton(),
                      _submitButton(),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: _grid(
                inset: inset,
                minCellWidth: 76,
                touch: form != FormFactor.window,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
