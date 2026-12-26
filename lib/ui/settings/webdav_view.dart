import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../webdav_sync.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'backup_actions.dart';

class WebDavView extends StatefulWidget {
  const WebDavView({super.key, required this.store});

  final LocalStore store;

  @override
  State<WebDavView> createState() => _WebDavViewState();
}

class _WebDavViewState extends State<WebDavView> {
  var _busy = false;
  var _filesLoaded = false;
  var _started = false;
  List<String> _files = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final controller = AppScope.of(context).webDavSync;
    if (controller == null ||
        !controller.configured ||
        !widget.store.profile.admin) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_preload(controller));
    });
  }

  Future<void> _preload(WebDavSyncController controller) async {
    try {
      final files = await controller.listFullBackups();
      if (!mounted) return;
      setState(() {
        _files = files;
        _filesLoaded = true;
      });
    } catch (_) {}
  }

  WebDavSyncController _requireController() {
    final controller = AppScope.of(context).webDavSync;
    if (controller == null) throw AppFailure(tr('WebDAV 服务不可用'));
    if (!widget.store.profile.admin) {
      throw AppFailure(tr('仅管理员可以备份或恢复完整数据'));
    }
    if (!controller.configured) {
      throw AppFailure(tr('请先配置 WebDAV 云同步'));
    }
    return controller;
  }

  Future<void> _run(Future<String?> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<String?> _backup() async {
    final controller = _requireController();
    final repository = AppScope.of(context).repository;
    final modules = [
      for (final module in await repository.modules()) module.id,
    ];
    final content = await widget.store.exportBackup(
      modules: modules,
      subscriptions: await readBackupSubscriptions(repository),
    );
    final now = DateTime.now();
    final stamp = now.toIso8601String();
    final fileName = WebDavSyncController.fullBackupFileName(now);
    await controller.uploadFullBackup(fileName, content);
    if (!mounted) return null;
    if (_filesLoaded) {
      final files = {..._files, fileName}.toList()
        ..sort((a, b) => b.compareTo(a));
      setState(() => _files = files);
    }
    return tr('已备份到 WebDAV：{0}（{1}）', [fileName, stamp.substring(11, 19)]);
  }

  Future<String?> _reload() async {
    final controller = _requireController();
    final files = await controller.listFullBackups();
    if (!mounted) return null;
    setState(() {
      _files = files;
      _filesLoaded = true;
    });
    return files.isEmpty
        ? tr('备份目录下没有可恢复的备份文件')
        : tr('找到 {0} 个备份文件', [files.length]);
  }

  Future<String?> _restoreLatest() async {
    final controller = _requireController();
    final files = await controller.listFullBackups();
    if (!mounted) return null;
    setState(() {
      _files = files;
      _filesLoaded = true;
    });
    if (files.isEmpty) throw AppFailure(tr('备份目录下没有可恢复的备份文件'));
    return _restore(files.first);
  }

  Future<String?> _restore(String name) async {
    final controller = _requireController();
    final content = await controller.downloadFullBackup(name);
    final data = widget.store.validateBackup(content);
    if (!mounted) return null;
    final profiles = (data['profiles'] as List).length;
    final modules = (data['modules'] as List?)?.length ?? 0;
    final accepted = await _confirm(
      title: tr('恢复备份？'),
      message: [
        if (modules > 0)
          tr('包含 {0} 个用户、{1} 个模块。', [profiles, modules])
        else
          tr('包含 {0} 个用户。', [profiles]),
        tr('设置项将被备份覆盖；追剧、观看记录、收藏与分组与本机合并，本机独有内容保留；已下载视频保留。'),
        if (modules > 0)
          tr('恢复后使用备份内的管理员密码登录，并可选择安装本机缺少的模块。')
        else
          tr('恢复后使用备份内的管理员密码登录。'),
      ].join(),
      action: tr('恢复'),
    );
    if (accepted != true || !mounted) return null;
    final navigator = Navigator.of(context);
    final repository = AppScope.of(context).repository;
    await widget.store.importBackup(content, merge: true);
    final message = await restoreBackupSubscriptions(repository, data);
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    navigator.popUntil((route) => route.isFirst);
    return null;
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    required String action,
  }) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ),
      ],
    ),
  );

  Widget _action(String text, IconData icon, Future<String?> Function() task) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _busy ? null : () => _run(task),
            icon: Icon(icon),
            label: Text(text),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final controller = AppScope.of(context).webDavSync;
    final location = controller?.config.displayLocation ?? '';
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    tr('使用「WebDAV 云同步」中的服务器与目录'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colors.onSurface,
                    ),
                  ),
                  if (location.isNotEmpty)
                    Text(
                      location,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                  Text(
                    tr(
                      '完整备份包含所有用户、偏好设置、收藏、追剧和观看记录；云同步只同步当前用户的追剧、历史和搜索。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        GroupCard(
          children: [
            _action(tr('立即完整备份'), Icons.cloud_upload_outlined, _backup),
          ],
        ),
        const SizedBox(height: 12),
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('从 WebDAV 恢复'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                  FocusRing(
                    radius: 999,
                    child: TextButton(
                      onPressed: _busy ? null : () => _run(_reload),
                      child: Text(tr('刷新列表')),
                    ),
                  ),
                ],
              ),
            ),
            _action(
              tr('拉取最近备份'),
              Icons.cloud_download_outlined,
              _restoreLatest,
            ),
            if (!_filesLoaded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text(tr('点击「刷新列表」列出备份目录下的完整备份文件')),
              )
            else if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text(tr('备份目录下没有完整备份文件')),
              )
            else
              for (final name in _files)
                SettingsTile(
                  title: name,
                  subtitle: tr('点击恢复此备份'),
                  onTap: _busy ? null : () => _run(() => _restore(name)),
                ),
          ],
        ),
      ],
    );
  }
}
