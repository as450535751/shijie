import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../home_panel_preferences.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../app_scope.dart';
import '../../detail/detail_access.dart';
import '../../settings/settings_rows.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../widgets/focus_ring.dart';
import '../../widgets/group_card.dart';
import '../../widgets/library_layout.dart';
import '../layouts/home_panel_title.dart';
import 'home_card_form.dart';
import 'home_card_menu.dart';
import 'home_panel_edits.dart';

class HomePanelSettingsPage extends StatefulWidget {
  const HomePanelSettingsPage({
    super.key,
    required this.store,
    required this.read,
    required this.update,
    this.editCardId,
    this.addCard = false,
  });

  final LocalStore store;
  final HomePanelPreferences Function() read;
  final HomePanelUpdate update;
  final String? editCardId;
  final bool addCard;

  @override
  State<HomePanelSettingsPage> createState() => _HomePanelSettingsPageState();
}

class _HomePanelSettingsPageState extends State<HomePanelSettingsPage> {
  late final LocalStore _store;
  late final int _epoch;
  HomePanelCard? _original;
  HomePanelCard? _draft;
  List<String>? _dragOrder;
  ModalRoute<dynamic>? _route;
  final _writer = HomePanelWriter();
  bool _revoked = false;
  bool _closing = false;

  bool get _saving => _writer.saving;
  bool get _allowed =>
      mounted &&
      !_revoked &&
      identical(_store, widget.store) &&
      _store.profileEpoch == _epoch &&
      _store.canBrowse;
  bool get _current => _allowed && _route?.isCurrent == true;

  bool _editable(HomePanelPreferences prefs) =>
      prefs.enabled &&
      (_saving || _closing || _original == null || prefs.unchanged(_original!));

  @override
  void initState() {
    super.initState();
    _store = widget.store;
    _epoch = _store.profileEpoch;
    _revoked = !_store.canBrowse;
    _store.addListener(_changed);
    if (!_allowed) return;
    final prefs = widget.read();
    if (widget.editCardId case final id?) {
      _draft = _original = prefs.cardById(id);
    } else if (widget.addCard &&
        prefs.enabled &&
        prefs.cards.length < HomePanelPreferences.maxCards) {
      _draft = prefs.newCard();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!_allowed) _revoked = true;
    setState(() {});
  }

  String get _limit =>
      tr('最多可添加 {0} 张卡片，隐藏的卡片也计入上限。', [HomePanelPreferences.maxCards]);

  String _message(Object error) => switch (error) {
    HomePanelEditIssue.full => _limit,
    HomePanelEditIssue.changed => tr('卡片已变更，请重新打开。'),
    HomePanelEditIssue.unavailable => tr('来源不可用 · 重新选择'),
    HomePanelEditIssue.categoryChanged => tr('分类路径已变更，请重新选择。'),
    _ => tr('保存失败，请重试。'),
  };

  Future<void> _apply(
    HomePanelChange change, {
    bool togglePanel = false,
    bool close = false,
    bool Function()? valid,
  }) async {
    if (!_current || _saving) return;
    final route = _route!;
    try {
      final result = _writer.apply(
        update: widget.update,
        active: () => _current && route.isCurrent && (valid?.call() ?? true),
        change: (current) {
          if (!togglePanel && !current.enabled) {
            throw HomePanelEditIssue.changed;
          }
          return change(current);
        },
      );
      setState(() {});
      if (await result &&
          close &&
          _current &&
          route.isCurrent &&
          !route.isFirst) {
        _closing = true;
        route.navigator?.pop();
      }
    } catch (error) {
      if (mounted && _current) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(_message(error))));
      }
    } finally {
      if (mounted && !_closing) setState(() {});
    }
  }

  void _openEditor([HomePanelCard? card]) {
    if (!_current || _saving) return;
    final page = HomePanelSettingsPage(
      store: _store,
      read: widget.read,
      update: widget.update,
      editCardId: card?.id,
      addCard: card == null,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailAccess(
          store: _store,
          allowed: () => _allowed,
          builder: (_) => page,
        ),
      ),
    );
  }

  Future<void> _delete(HomePanelCard card) async {
    if (!_current || _saving) return;
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (_) => DetailAccess(
        store: _store,
        allowed: () => _allowed && widget.read().unchanged(card),
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(tr('删除这张卡片？')),
          content: Text(tr('删除后无法恢复，站源和分类不受影响。')),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () {
                if (ModalRoute.isCurrentOf(dialog) == true) {
                  Navigator.pop(dialog, false);
                }
              },
              child: Text(tr('取消')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialog).colorScheme.error,
                foregroundColor: Theme.of(dialog).colorScheme.onError,
              ),
              onPressed: () {
                if (ModalRoute.isCurrentOf(dialog) == true) {
                  Navigator.pop(dialog, true);
                }
              },
              child: Text(tr('删除')),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !_current) return;
    await _apply((current) => current.removeCard(card), close: _draft != null);
  }

  void _move(List<HomePanelCard> order, int from, int to) {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= order.length ||
        to >= order.length) {
      return;
    }
    final id = order[from].id;
    final anchor = order[to].id;
    _apply((current) => current.moveCard(id, anchor, after: to > from));
  }

  Widget _switches(HomePanelPreferences prefs, bool pictorial) => SettingsCard(
    children: [
      SwitchTile(
        icon: pictorial ? null : Icons.dashboard_outlined,
        title: tr('启用首页'),
        subtitle: tr('在首页浏览多个站源和分类。关闭后保留卡片和顺序。'),
        value: prefs.enabled,
        onChanged: _saving
            ? null
            : (value) => _apply(
                (current) => current.copyWith(enabled: value),
                togglePanel: true,
              ),
      ),
      if (prefs.enabled)
        SwitchTile(
          icon: pictorial ? null : Icons.rocket_launch_outlined,
          title: tr('启动后进入首页'),
          subtitle: tr('已设置启动进入探索时，优先打开探索。'),
          value: prefs.launchOnStartup,
          onChanged: _saving
              ? null
              : (value) => _apply(
                  (current) => current.copyWith(launchOnStartup: value),
                ),
        ),
    ],
  );

  Widget _manager(HomePanelPreferences prefs, double inset) {
    final cards = prefs.enabled ? prefs.cards : const <HomePanelCard>[];
    final sources = prefs.enabled
        ? homePanelSources(_store.catalogSources)
        : const <String, SourceSite>{};
    final full = cards.length >= HomePanelPreferences.maxCards;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final add = sources.isEmpty || full
        ? null
        : FilledButton.icon(
            onPressed: _saving ? null : () => _openEditor(),
            icon: const Icon(Icons.add_rounded),
            label: Text(cards.isEmpty ? tr('添加第一张卡片') : tr('添加卡片')),
          );
    return ReorderableListView.builder(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 24),
      buildDefaultDragHandles: false,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          _switches(prefs, pictorial),
          if (prefs.enabled) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                header: true,
                child: Text(
                  tr('管理卡片 · {0}/{1}', [
                    cards.length,
                    HomePanelPreferences.maxCards,
                  ]),
                  style: pictorial
                      ? PictorialTheme.heading(
                          theme.textTheme.titleMedium!,
                        ).copyWith(fontSize: 19)
                      : theme.textTheme.titleMedium,
                ),
              ),
            ),
            if (sources.isEmpty)
              HomePanelNoSources(store: _store, enabled: !_saving)
            else if (cards.isEmpty)
              Text(tr('选择整个模块或指定分类，再为卡片搭配布局和外观。'))
            else if (prefs.visibleCards.isEmpty)
              Text(tr('卡片已全部隐藏。点眼睛图标可重新显示。')),
            if (full) Text(_limit, style: theme.textTheme.bodyMedium),
            if (!pictorial && add != null) add,
          ],
        ],
      ),
      footer: pictorial && add != null
          ? Padding(padding: const EdgeInsets.only(top: 16), child: add)
          : null,
      onReorderStart: (_) => _dragOrder = cards.map((card) => card.id).toList(),
      onReorderItem: (from, to) {
        final drag = _dragOrder;
        _dragOrder = null;
        if (drag != null &&
            !listEquals(drag, cards.map((card) => card.id).toList())) {
          return;
        }
        _move(cards, from, to);
      },
      proxyDecorator: (child, index, _) {
        final card = cards[index];
        return ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            if (!_allowed || !widget.read().unchanged(card)) {
              return const SizedBox.shrink();
            }
            if (sources.containsKey(card.sourceId) &&
                !homePanelSources(
                  _store.catalogSources,
                ).containsKey(card.sourceId)) {
              return const SizedBox.shrink();
            }
            return child;
          },
        );
      },
      itemCount: cards.length,
      itemBuilder: (context, index) {
        final card = cards[index];
        return _CardRow(
          key: ValueKey(card.id),
          card: card,
          source: sources[card.sourceId],
          index: index,
          enabled: !_saving,
          onUp: index == 0 ? null : () => _move(cards, index, index - 1),
          onDown: index + 1 == cards.length
              ? null
              : () => _move(cards, index, index + 1),
          onVisible: () =>
              _apply((current) => current.setCardVisible(card, !card.visible)),
          onEdit: () => _openEditor(card),
          onDelete: () => _delete(card),
        );
      },
    );
  }

  Widget _body(double inset) {
    if (!_allowed || AppScope.of(context).television) {
      return Center(child: Text(tr('当前用户已变更，请重试')));
    }
    final prefs = widget.read();
    final draft = _draft;
    if (widget.editCardId != null && draft == null ||
        draft != null && !_editable(prefs)) {
      return Center(child: Text(_message(HomePanelEditIssue.changed)));
    }
    if (draft == null) return _manager(prefs, inset);
    return HomeCardForm(
      store: _store,
      allowed: () => _allowed && _editable(widget.read()),
      initial: draft,
      original: _original,
      previewNumber: _original == null
          ? prefs.visibleCards.length + 1
          : visibleHomeNumber(prefs, draft),
      inset: inset,
      saving: _saving,
      onSave: (change, valid) => _apply(change, close: true, valid: valid),
      onDelete: _original == null ? null : () => _delete(_original!),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final background = isle ? theme.colorScheme.surfaceContainerLowest : null;
    final inset = isle || pictorial ? LibraryLayout.inset(context) : 16.0;
    final title = widget.editCardId != null
        ? tr('编辑卡片')
        : _draft != null
        ? tr('添加卡片')
        : tr('首页');
    return PopScope(
      canPop: !_saving,
      child: LibraryLayout(
        context: context,
        child: Scaffold(
          backgroundColor: background,
          appBar: AppBar(
            backgroundColor: background,
            toolbarHeight: pictorial
                ? LibraryLayout.toolbarHeight(context)
                : null,
            shape: pictorial
                ? Border(
                    bottom: BorderSide(color: theme.colorScheme.outlineVariant),
                  )
                : null,
            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          body: OperationBackdrop(
            child: SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: _draft == null ? 720 : 980,
                  ),
                  child: _body(inset),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CardRow extends StatelessWidget {
  const _CardRow({
    super.key,
    required this.card,
    required this.source,
    required this.index,
    required this.enabled,
    required this.onUp,
    required this.onDown,
    required this.onVisible,
    required this.onEdit,
    required this.onDelete,
  });

  final HomePanelCard card;
  final SourceSite? source;
  final int index;
  final bool enabled;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onVisible;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final site = source;
    final path = card.wholeSource
        ? tr('整个模块')
        : card.categoryLabel.isEmpty
        ? tr('指定分类')
        : card.categoryLabel;
    final title = site == null
        ? tr('来源不可用 · 重新选择')
        : card.title.isNotEmpty
        ? card.title
        : card.wholeSource
        ? site.name
        : path.split(' / ').last;
    final options = [
      if (!card.visible) tr('已隐藏'),
      tr(card.layout.label),
      tr(card.style.label),
      tr(card.direction.label),
    ];
    final pictorial = OperationSkin.isPictorial(theme);
    final handle = ReorderableDragStartListener(
      index: index,
      enabled: enabled && (onUp != null || onDown != null),
      child: Tooltip(
        message: tr('拖动排序'),
        child: SizedBox.square(
          dimension: 48,
          child: Icon(
            pictorial
                ? Icons.drag_indicator_rounded
                : Icons.drag_handle_rounded,
            color: pictorial ? theme.colorScheme.onSurfaceVariant : null,
          ),
        ),
      ),
    );
    final visibility = IconButton(
      tooltip: card.visible ? tr('隐藏') : tr('显示'),
      onPressed: enabled ? onVisible : null,
      icon: Icon(
        card.visible
            ? Icons.visibility_outlined
            : Icons.visibility_off_outlined,
      ),
    );
    if (pictorial) {
      final colors = theme.colorScheme;
      final muted = enabled ? colors.onSurfaceVariant : theme.disabledColor;
      final details = FocusRing(
        radius: PictorialTheme.controlRadius,
        offset: -1,
        scale: 1,
        child: InkWell(
          onTap: enabled ? onEdit : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 3,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PictorialTheme.heading(theme.textTheme.titleMedium!)
                      .copyWith(
                        color: enabled && card.visible
                            ? colors.onSurface
                            : muted,
                      ),
                ),
                if (site != null)
                  Text(
                    '${site.name} · $path',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                Text(
                  options.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ),
      );
      final actions = Wrap(
        alignment: WrapAlignment.end,
        children: [
          visibility,
          HomeCardMenu(
            enabled: enabled,
            onEdit: onEdit,
            onUp: onUp,
            onDown: onDown,
            onDelete: onDelete,
          ),
        ],
      );
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: GroupCard(
          children: [
            LayoutBuilder(
              builder: (context, bounds) {
                final stack =
                    bounds.maxWidth <
                    144 + MediaQuery.textScalerOf(context).scale(16) * 9;
                return Row(
                  children: [
                    handle,
                    Expanded(
                      child: stack
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [details, actions],
                            )
                          : details,
                    ),
                    if (!stack) actions,
                  ],
                );
              },
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: GroupCard(
        children: [
          Row(
            children: [
              Expanded(
                child: SettingsTile(
                  title: title,
                  subtitle: [
                    if (site != null) '${site.name} · $path',
                    options.join(' · '),
                  ].join('\n'),
                  enabled: enabled,
                  onTap: enabled ? onEdit : null,
                  trailing: const SizedBox.shrink(),
                ),
              ),
              handle,
            ],
          ),
          const PanelDivider(),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              IconButton(
                tooltip: tr('上移'),
                onPressed: enabled ? onUp : null,
                icon: const Icon(Icons.arrow_upward_rounded),
              ),
              IconButton(
                tooltip: tr('下移'),
                onPressed: enabled ? onDown : null,
                icon: const Icon(Icons.arrow_downward_rounded),
              ),
              visibility,
              IconButton(
                tooltip: tr('编辑卡片'),
                onPressed: enabled ? onEdit : null,
                icon: const Icon(Icons.edit_outlined),
              ),
              IconButton(
                tooltip: tr('删除'),
                color: theme.colorScheme.error,
                onPressed: enabled ? onDelete : null,
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
