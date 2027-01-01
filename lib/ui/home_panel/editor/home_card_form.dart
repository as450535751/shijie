import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../category_tree.dart';
import '../../../core_bridge.dart' show AppRepository;
import '../../../home_panel_preferences.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../app_scope.dart';
import '../../detail/detail_access.dart';
import '../../modules/modules_page.dart';
import '../../settings/settings_rows.dart';
import '../../shell/app_shell.dart' show ShellForeground;
import '../../theme/operation_skin.dart';
import '../../widgets/category_tree_picker.dart';
import '../../widgets/choice_panel.dart';
import '../../widgets/focus_ring.dart';
import '../../widgets/form_text_field.dart';
import '../../widgets/group_card.dart';
import '../layouts/home_panel_title.dart';
import 'home_card_appearance.dart';
import 'home_panel_edits.dart';

class HomePanelNoSources extends StatelessWidget {
  const HomePanelNoSources({
    super.key,
    required this.store,
    required this.enabled,
  });

  final LocalStore store;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final epoch = store.profileEpoch;
    final admin = store.profile.admin;
    return GroupCard(
      children: [
        SettingsTile(
          title: tr('暂无可用点播站源'),
          subtitle: admin ? tr('管理模块') : tr('请联系管理员开放站源权限。'),
          enabled: enabled,
          onTap: admin
              ? () {
                  if (!enabled ||
                      store.profileEpoch != epoch ||
                      !store.canBrowse ||
                      !store.profile.admin ||
                      ModalRoute.isCurrentOf(context) != true) {
                    return;
                  }
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ModulesPage(store: store),
                    ),
                  );
                }
              : null,
        ),
      ],
    );
  }
}

class HomeCardForm extends StatefulWidget {
  const HomeCardForm({
    super.key,
    required this.store,
    required this.allowed,
    required this.initial,
    required this.original,
    required this.previewNumber,
    required this.inset,
    required this.saving,
    required this.onSave,
    required this.onDelete,
  });

  final LocalStore store;
  final bool Function() allowed;
  final HomePanelCard initial;
  final HomePanelCard? original;
  final int? previewNumber;
  final double inset;
  final bool saving;
  final Future<void> Function(HomePanelChange change, bool Function() valid)
  onSave;
  final VoidCallback? onDelete;

  @override
  State<HomeCardForm> createState() => _HomeCardFormState();
}

class _HomeCardFormState extends State<HomeCardForm>
    with WidgetsBindingObserver {
  final _loader = HomePanelCategoryLoader();
  late final LocalStore _store;
  late final TextEditingController _title;
  late HomePanelCard _draft;
  SourceSite? _site;
  AppRepository? _repository;
  ModalRoute<dynamic>? _route;
  CategoryTree? _tree;
  bool _specific = false;
  bool _failed = false;
  bool _submitting = false;
  bool _closed = false;
  bool _shellVisible = false;

  bool get _active =>
      mounted && !_closed && widget.allowed() && _route?.isActive == true;
  bool get _current {
    final state = WidgetsBinding.instance.lifecycleState;
    return _active &&
        _shellVisible &&
        _route!.isCurrent &&
        (state == null || state == AppLifecycleState.resumed);
  }

  bool get _busy => widget.saving || _submitting;
  Map<String, SourceSite> get _sources =>
      homePanelSources(_store.catalogSources);
  bool get _valid =>
      _site != null && (!_specific || _draft.matchesCategory(_tree));

  @override
  void initState() {
    super.initState();
    _store = widget.store;
    _draft = widget.initial;
    _site = _sources[_draft.sourceId];
    if (_site == null) _draft = _draft.clearSource();
    _specific = !_draft.wholeSource;
    _title = TextEditingController(text: _draft.title);
    _store.addListener(_checkSource);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _shellVisible =
        ShellForeground.of(context) &&
        !ShellForeground.otherTabSelectedOf(context);
    final repository = AppScope.of(context).repository;
    if (!identical(repository, _repository)) {
      _repository = repository;
      _resetCategories();
    }
    _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(_syncVisibility);
  }

  void _syncVisibility() {
    if (!_current) {
      _loader.cancel();
    } else if (!_failed && _tree == null && !_loader.loading) {
      _checkInitialPath();
    }
  }

  void _checkInitialPath() {
    if (!_specific) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current && _specific && !_loader.loading && _tree == null) {
        _loadCategories();
      }
    });
  }

  void _resetCategories() {
    _loader.cancel();
    _tree = null;
    _failed = false;
  }

  void _checkSource() {
    if (!widget.allowed()) {
      _resetCategories();
      _closed = true;
      return;
    }
    final sources = _sources;
    final next = sources[_draft.sourceId];
    if (widget.original case final original?) {
      if (original.title.isNotEmpty &&
          !sources.containsKey(original.sourceId) &&
          _title.text == original.title) {
        _title.clear();
        _draft = _draft.copyWith(title: '');
      }
    }
    if (identical(_site, next)) return;
    setState(() {
      _resetCategories();
      _site = next;
      if (next == null) {
        _title.clear();
        _draft = _draft.clearSource();
        _specific = false;
      } else {
        _checkInitialPath();
      }
    });
  }

  @override
  void dispose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    _store.removeListener(_checkSource);
    _loader.cancel();
    _title.dispose();
    super.dispose();
  }

  Future<void> _chooseSource(BuildContext anchor) async {
    if (!_current || _busy) return;
    FocusScope.of(context).unfocus();
    final result = await showChoicePanel<SourceSite>(
      context: anchor,
      library: true,
      title: tr('选择站源'),
      grid: ChoiceGrid.sources,
      selected: _site,
      options: const [],
      showCount: false,
      body: (_) => DetailAccess(
        store: _store,
        allowed: () => _active && _sources.isNotEmpty,
        builder: (panel) {
          final sites = _sources.values.toList();
          return ListView.builder(
            shrinkWrap: true,
            itemCount: sites.length,
            itemBuilder: (context, index) {
              final site = sites[index];
              return TileFocus(
                builder: (focus) => ListTile(
                  focusNode: focus,
                  title: Text(site.name),
                  selected: site.id == _site?.id,
                  trailing: site.id == _site?.id
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () {
                    if (ModalRoute.isCurrentOf(panel) == true) {
                      Navigator.pop(panel, site);
                    }
                  },
                ),
              );
            },
          );
        },
      ),
    );
    if (!_current ||
        result == null ||
        !identical(_sources[result.id], result) ||
        identical(result, _site)) {
      return;
    }
    _selectWhole(result);
  }

  void _selectWhole(SourceSite site) {
    if (!_current || _busy || !identical(_sources[site.id], site)) return;
    setState(() {
      _resetCategories();
      _site = site;
      _specific = false;
      _draft = _draft.selectSource(site.id);
    });
  }

  Future<CategoryTree?> _loadCategories() async {
    final site = _site;
    if (!_current || site == null || !identical(_sources[site.id], site)) {
      return null;
    }
    final repository = _repository!;
    bool accepted() =>
        _current &&
        _specific &&
        identical(repository, _repository) &&
        identical(_site, site) &&
        identical(_sources[site.id], site);
    final request = _loader.load(
      (scope, cancelled) => repository.explorationCategories(
        site.id,
        scope: scope,
        cancelled: cancelled,
        foreground: true,
      ),
    );
    setState(() {
      _specific = true;
      _failed = false;
      _tree = null;
    });
    try {
      final tree = await request;
      if (tree == null || !accepted()) return null;
      setState(() => _tree = tree);
      return tree;
    } catch (_) {
      if (accepted()) setState(() => _failed = true);
      return null;
    }
  }

  Future<void> _chooseCategory(BuildContext anchor) async {
    if (!_current || _busy || _loader.loading) return;
    FocusScope.of(context).unfocus();
    final tree = _tree?.roots.isNotEmpty == true
        ? _tree
        : await _loadCategories();
    if (!_current || !anchor.mounted || tree == null || tree.roots.isEmpty) {
      return;
    }
    bool allowed() =>
        _active &&
        _specific &&
        identical(tree, _tree) &&
        identical(_sources[_draft.sourceId], _site);
    final selected = _draft.matchesCategory(tree) ? _draft.category : '';
    final id = await showChoicePanel<String>(
      context: anchor,
      library: true,
      title: tr('指定分类'),
      grid: ChoiceGrid.categories,
      options: const [],
      selected: selected,
      showCount: false,
      body: (_) => DetailAccess(
        store: _store,
        allowed: allowed,
        builder: (panel) => CategoryTreePicker(
          tree: tree,
          roots: tree.roots,
          selected: selected,
          labelOf: (item) => item.label,
          onSelected: (id) {
            if (allowed() && ModalRoute.isCurrentOf(panel) == true) {
              Navigator.pop(panel, id);
            }
          },
        ),
      ),
    );
    if (!_current || !allowed() || id == null || tree.byId(id) == null) return;
    setState(() => _draft = _draft.selectCategory(tree, id));
  }

  Future<void> _save() async {
    if (!_current || _busy || !_valid) return;
    FocusScope.of(context).unfocus();
    final site = _site!;
    final draft = _draft.copyWith(title: _title.text);
    setState(() => _submitting = true);
    try {
      final tree = _specific ? await _loadCategories() : null;
      if (!mounted || !_current || !identical(site, _site)) return;
      if (!draft.wholeSource && !draft.matchesCategory(tree)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tree == null ? tr('分类读取失败') : tr('分类路径已变更，请重新选择。')),
          ),
        );
        return;
      }
      await widget.onSave(
        (current) => current.saveCard(
          draft,
          original: widget.original,
          catalog: _store.catalogSources,
          tree: tree,
        ),
        () =>
            _current &&
            identical(site, _site) &&
            identical(_sources[site.id], site) &&
            identical(tree, _tree) &&
            _title.text == draft.title,
      );
    } finally {
      if (mounted && !_closed) setState(() => _submitting = false);
    }
  }

  String get _categoryLabel {
    if (_loader.loading) return tr('正在读取分类…');
    if (_failed) return tr('分类读取失败，点此重试。');
    if (_tree?.roots.isEmpty == true) return tr('暂无分类，点此重试。');
    if (_draft.wholeSource || _tree == null) return tr('选择分类');
    if (!_draft.matchesCategory(_tree)) return tr('分类路径已变更，请重新选择。');
    return _draft.selectCategory(_tree!, _draft.category).categoryLabel;
  }

  Widget _target() {
    final site = _site;
    if (_sources.isEmpty) {
      return HomePanelNoSources(store: _store, enabled: !_busy);
    }
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    Widget choice({
      required String title,
      required bool selected,
      required VoidCallback onTap,
      String? subtitle,
      bool loading = false,
    }) {
      final tile = SettingsTile(
        title: title,
        subtitle: subtitle,
        enabled: !_busy && !loading,
        trailing: loading
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: pictorial && selected && !_busy
                    ? theme.colorScheme.primary
                    : null,
              ),
        onTap: onTap,
      );
      return pictorial
          ? Semantics(
              checked: selected,
              inMutuallyExclusiveGroup: true,
              child: tile,
            )
          : tile;
    }

    return SettingsCard(
      children: [
        Builder(
          builder: (anchor) => SettingsTile(
            title: tr('站源模块'),
            subtitle:
                site?.name ??
                (widget.original != null ? tr('来源不可用 · 重新选择') : tr('选择站源')),
            icon: pictorial ? null : Icons.extension_outlined,
            enabled: !_busy,
            onTap: () => _chooseSource(anchor),
          ),
        ),
        if (site != null) ...[
          choice(
            title: tr('整个模块'),
            selected: !_specific,
            onTap: () => _selectWhole(site),
          ),
          Builder(
            builder: (anchor) => choice(
              title: tr('指定分类'),
              subtitle: _specific ? _categoryLabel : null,
              selected: _specific,
              loading: _loader.loading,
              onTap: () => _chooseCategory(anchor),
            ),
          ),
        ],
      ],
    );
  }

  Widget _preview(double availableHeight) => ValueListenableBuilder(
    valueListenable: _title,
    builder: (context, title, _) {
      if (OperationSkin.isPictorial(Theme.of(context))) {
        final site = _site;
        if (site == null ||
            !widget.allowed() ||
            !identical(_sources[_draft.sourceId], site)) {
          return const SizedBox.shrink();
        }
        final caption = homePanelCaption(
          title: title.text.trim(),
          source: site.name,
          wholeSource: !_specific,
          path: _specific && _valid
              ? _tree!
                    .pathTo(_draft.category)
                    .map((node) => node.label)
                    .toList()
              : const [],
        );
        return HomeCardPreview(
          card: _draft,
          availableHeight: availableHeight,
          title: caption.title,
          subtitle: _specific && !_valid ? _categoryLabel : caption.subtitle,
          number: widget.previewNumber,
        );
      }
      final fallback = _specific && _valid
          ? _tree!.byId(_draft.category)!.label
          : _site?.name ?? tr('卡片预览');
      return HomeCardPreview(
        card: _draft,
        availableHeight: availableHeight,
        title: title.text.trim().isEmpty ? fallback : title.text.trim(),
      );
    },
  );

  Widget _actions() {
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final save = FilledButton(
      onPressed: _busy || !_valid ? null : _save,
      child: _busy
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(tr('保存')),
    );
    final actions = Wrap(
      alignment: pictorial ? WrapAlignment.spaceBetween : WrapAlignment.end,
      spacing: 10,
      runSpacing: 8,
      children: [
        if (widget.onDelete != null)
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: _busy ? null : widget.onDelete,
            child: Text(tr('删除')),
          ),
        OutlinedButton(
          onPressed: widget.saving
              ? null
              : () {
                  if (_current) _route!.navigator?.maybePop();
                },
          child: Text(tr('取消')),
        ),
        if (!pictorial) save,
      ],
    );
    if (!pictorial) return actions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [save, actions],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        _closed = true;
        _loader.cancel();
      }
    },
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: widget.inset),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final theme = Theme.of(context);
          final pictorial = OperationSkin.isPictorial(theme);
          final wide =
              bounds.maxWidth >= 720 &&
              MediaQuery.textScalerOf(context).scale(16) <= 22;
          final form = SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                _target(),
                if (_site != null) ...[
                  FormTextField(
                    controller: _title,
                    enabled: !_busy,
                    maxLength: 40,
                    decoration: InputDecoration(
                      filled: pictorial ? true : null,
                      fillColor: pictorial
                          ? theme.colorScheme.surfaceContainer
                          : null,
                      labelText: tr('标题'),
                      hintText: tr('留空使用站源或分类名'),
                    ),
                  ),
                  HomeCardAppearance(
                    card: _draft,
                    onChanged: _busy
                        ? null
                        : (card) {
                            if (_current && !_busy && card.sameTarget(_draft)) {
                              setState(() => _draft = card);
                            }
                          },
                  ),
                  if (!wide) _preview(bounds.maxHeight),
                ],
                _actions(),
              ],
            ),
          );
          if (!wide) return form;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: form),
              const SizedBox(width: 24),
              SizedBox(
                width: bounds.maxWidth * .38,
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: _preview(bounds.maxHeight),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
