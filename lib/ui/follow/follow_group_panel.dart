import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../follow_groups.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../detail/detail_access.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/library_layout.dart';
import '../widgets/search_field.dart';

enum _Action { rename, up, down, delete }

Future<bool> showFollowGroups(
  BuildContext context,
  LocalStore store, {
  Set<String>? selection,
}) async {
  if (store.locked || selection?.isEmpty == true) return false;
  final epoch = store.profileEpoch;
  final previous = selection == null
      ? null
      : {for (final id in selection) id: store.followGroupOf(id)};
  ScrollChromeLock.acquire();
  try {
    final group = await showChoicePanel<String>(
      context: context,
      library: true,
      title: selection == null ? tr('分组管理') : tr('归入分组'),
      options: const [],
      selected: null,
      grid: ChoiceGrid.sources,
      showCount: false,
      body: (_) => DetailAccess(
        store: store,
        allowed: () => !store.locked && store.profileEpoch == epoch,
        builder: (_) =>
            _GroupPanel(store: store, epoch: epoch, previous: previous),
      ),
    );
    if (!context.mounted ||
        store.locked ||
        store.profileEpoch != epoch ||
        previous == null ||
        group == null) {
      return false;
    }
    await store.assignFollowGroups(
      {for (final id in previous.keys) id: group},
      epoch: epoch,
      previous: previous,
    );
    if (!context.mounted || store.locked || store.profileEpoch != epoch) {
      return false;
    }
    final name = store.followGroups.names[group] ?? tr('未分组');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(tr('已将 {0} 部追剧移至「{1}」', [previous.length, name])),
        ),
      );
    return true;
  } catch (error) {
    if (context.mounted && store.profileEpoch == epoch) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
    return false;
  } finally {
    ScrollChromeLock.release();
  }
}

class _GroupPanel extends StatelessWidget {
  const _GroupPanel({
    required this.store,
    required this.epoch,
    required this.previous,
  });

  final LocalStore store;
  final int epoch;
  final Map<String, String>? previous;

  bool get _active => !store.locked && store.profileEpoch == epoch;

  Future<void> _name(BuildContext context, {String? id}) async {
    final initial = store.followGroups.names[id];
    final name = await showDialog<String>(
      context: context,
      builder: (_) => DetailAccess(
        store: store,
        allowed: () =>
            _active && (id == null || store.followGroups.names[id] == initial),
        builder: (_) => _NameDialog(groups: store.followGroups, id: id),
      ),
    );
    if (!context.mounted || !_active || name == null || name == initial) return;
    await saveSetting(context, () async {
      String? created;
      await store.updateFollowGroups((groups) {
        if (id != null && groups.names[id] != initial) {
          throw StateError(tr('分组已变更，请重试'));
        }
        final next = groups.saveName(name, id: id);
        if (id == null) created = next.names.keys.last;
        return next;
      }, epoch: epoch);
      if (context.mounted && _active && previous != null && created != null) {
        Navigator.pop(context, created);
      }
    });
  }

  Future<void> _action(BuildContext context, String id, _Action action) async {
    if (!_active) return;
    final name = store.followGroups.names[id];
    if (name == null) return;
    switch (action) {
      case _Action.rename:
        await _name(context, id: id);
      case _Action.up || _Action.down:
        await saveSetting(
          context,
          () => store.updateFollowGroups((groups) {
            final order = groups.names.keys.toList();
            final index = order.indexOf(id);
            final target = index + (action == _Action.up ? -1 : 1);
            if (index < 0 || target < 0 || target >= order.length) {
              throw StateError(tr('分组已变更，请重试'));
            }
            order.insert(target, order.removeAt(index));
            return groups.reorder(order);
          }, epoch: epoch),
        );
      case _Action.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => DetailAccess(
            store: store,
            allowed: () => _active && store.followGroups.names[id] == name,
            builder: (context) => AlertDialog(
              scrollable: true,
              title: Text(tr('删除分组「{0}」？', [name])),
              content: Text(tr('组内剧集将移至「未分组」，追剧和观看记录会保留。')),
              actions: [
                TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('取消')),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(tr('删除')),
                ),
              ],
            ),
          ),
        );
        if (!context.mounted || !_active || confirmed != true) return;
        await saveSetting(
          context,
          () => store.updateFollowGroups((groups) {
            if (groups.names[id] != name) throw StateError(tr('分组已变更，请重试'));
            return groups.remove(id);
          }, epoch: epoch),
        );
    }
  }

  Future<void> _members(BuildContext context, String id) async {
    final favorites = store.favorites;
    final before = {
      for (final drama in favorites) drama.id: store.followGroupOf(drama.id),
    };
    final follows = [
      for (final drama in favorites)
        if (before[drama.id] == id) drama,
      for (final drama in favorites)
        if (before[drama.id] != id) drama,
    ];
    final changes = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => DetailAccess(
        store: store,
        allowed: () => _active && store.followGroups.names.containsKey(id),
        builder: (context) => LibraryLayout(
          context: context,
          child: _MemberDialog(
            store: store,
            groupId: id,
            follows: follows,
            before: before,
          ),
        ),
      ),
    );
    if (!context.mounted || !_active || changes == null || changes.isEmpty) {
      return;
    }
    await saveSetting(
      context,
      () => store.assignFollowGroups(changes, epoch: epoch, previous: before),
    );
  }

  @override
  Widget build(BuildContext context) {
    final moving = previous != null;
    final groups = store.followGroups.names;
    final ids = [if (moving) '', ...groups.keys];
    final counts = <String, int>{};
    for (final drama in store.favorites) {
      final id = store.followGroupOf(drama.id);
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final current = previous?.values.toSet();
    return ListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: ids.length + 1,
      itemBuilder: (_, index) {
        if (index == 0) {
          return TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              autofocus: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: const Icon(Icons.create_new_folder_outlined),
              title: Text(tr('新建分组')),
              textColor: Theme.of(context).colorScheme.primary,
              iconColor: Theme.of(context).colorScheme.primary,
              onTap: () => _name(context),
            ),
          );
        }
        final id = ids[index - 1];
        final selected =
            current != null && current.length == 1 && current.contains(id);
        final count = tr('{0} 部', [counts[id] ?? 0]);
        return TileFocus(
          key: ValueKey(id),
          builder: (focusNode) => ListTile(
            focusNode: focusNode,
            contentPadding: const EdgeInsets.only(left: 8),
            leading: Icon(
              id.isEmpty ? Icons.inbox_outlined : Icons.folder_outlined,
            ),
            selected: selected,
            title: Text(
              groups[id] ?? tr('未分组'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(moving ? count : '$count · ${tr('选择追剧')}'),
            onTap: moving
                ? () => Navigator.pop(context, id)
                : () => _members(context, id),
            trailing: moving
                ? (selected ? const Icon(Icons.check_rounded) : null)
                : PopupMenuButton<_Action>(
                    tooltip: tr('更多'),
                    onSelected: (action) => _action(context, id, action),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: _Action.rename,
                        child: Text(tr('重命名')),
                      ),
                      if (index > 1)
                        PopupMenuItem(value: _Action.up, child: Text(tr('上移'))),
                      if (index < ids.length)
                        PopupMenuItem(
                          value: _Action.down,
                          child: Text(tr('下移')),
                        ),
                      PopupMenuItem(
                        value: _Action.delete,
                        child: Text(tr('删除')),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.groups, required this.id});
  final FollowGroups groups;
  final String? id;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(
    text: widget.groups.names[widget.id],
  );
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final error = widget.groups.nameError(_name.text, except: widget.id);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.id == null ? tr('新建分组') : tr('重命名分组')),
    content: FormTextField(
      controller: _name,
      autofocus: true,
      maxLength: FollowGroups.maxNameLength,
      decoration: InputDecoration(labelText: tr('分组名称'), errorText: _error),
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      FilledButton(onPressed: _save, child: Text(tr('确定'))),
    ],
  );
}

class _MemberDialog extends StatefulWidget {
  const _MemberDialog({
    required this.store,
    required this.groupId,
    required this.follows,
    required this.before,
  });

  final LocalStore store;
  final String groupId;
  final List<Drama> follows;
  final Map<String, String> before;

  @override
  State<_MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends State<_MemberDialog> {
  final _index = TitleSearchIndex();
  final _query = TextEditingController();
  final _changes = <String, String>{};

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final groups = store.followGroups.names;
    final matches = _index.matcher(_query.text);
    final shown = [
      for (final drama in widget.follows)
        if (store.isFavorite(drama.id) && matches(drama.title)) drama,
    ];
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: Text(
        groups[widget.groupId]!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 420,
        height: MediaQuery.sizeOf(context).height * 0.55,
        child: Column(
          children: [
            SearchField(
              hint: tr('搜索追剧'),
              controller: _query,
              height: LibraryLayout.searchHeight(context),
              onSubmitted: (_) => setState(() {}),
              onChanged: (_) => setState(() {}),
              letterKeyboard: store.televisionKeyboard,
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(child: Text(tr('没有匹配的追剧')))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, index) {
                        final drama = shown[index];
                        final id = drama.id;
                        final old = widget.before[id]!;
                        final group = _changes[id] ?? old;
                        return CheckboxListTile(
                          key: ValueKey(id),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            drama.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${SourceSite.byId(drama.source).name} · ${groups[group] ?? tr('未分组')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: group == widget.groupId,
                          onChanged: (checked) => setState(() {
                            if ((checked == true) == (old == widget.groupId)) {
                              _changes.remove(id);
                            } else {
                              _changes[id] = checked == true
                                  ? widget.groupId
                                  : '';
                            }
                          }),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: _changes.isEmpty
              ? null
              : () => Navigator.pop(context, _changes),
          child: Text(tr('保存')),
        ),
      ],
    );
  }
}
