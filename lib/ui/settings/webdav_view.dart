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
        widget.store.locked ||
        !widget.store.profile.admin) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_preload(controller));
    });
  }

  Future<void> _preload(WebDavSyncController controller) async {
    try {
      await _loadFiles(controller);
    } catch (_) {}
  }

  Future<List<String>> _loadFiles(WebDavSyncController controller) async {
    final files = await controller.listFullBackups();
    if (mounted) {
      setState(() {
        _files = files;
        _filesLoaded = true;
      });
    }
    return files;
  }

  WebDavSyncController _requireController() {
    final controller = AppScope.of(context).webDavSync;
    if (controller == null) throw AppFailure(tr('WebDAV 服务不可用'));
    if (widget.store.locked || !widget.store.profile.admin) {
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
      message = backupFailureMessage(failure);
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
    final fileName = await uploadBackupFile(
      controller,
      AppScope.of(context).repository,
    );
    if (!mounted) return null;
    if (_filesLoaded) {
      setState(() {
        _files = WebDavSyncController.sortFullBackups([..._files, fileName]);
      });
    }
    return tr('WebDAV 备份已回读验证：{0}', [fileName]);
  }

  Future<String?> _reload() async {
    final files = await _loadFiles(_requireController());
    return files.isEmpty
        ? tr('备份目录下没有可恢复的备份文件')
        : tr('找到 {0} 个备份文件', [files.length]);
  }

  Future<String?> _restoreLatest() async {
    final files = await _loadFiles(_requireController());
    if (!mounted) return null;
    if (files.isEmpty) throw AppFailure(tr('备份目录下没有可恢复的备份文件'));
    return _restore(files.first);
  }

  Future<String?> _restore(String name) async {
    final controller = _requireController();
    final content = await controller.downloadFullBackup(name);
    if (!mounted) return null;
    return restoreSelectedBackup(
      context,
      BackupSelection(widget.store, name, content),
    );
  }

  String _backupSubtitle(String name) {
    final time = WebDavSyncController.fullBackupTime(name);
    final action = tr('点击恢复此备份');
    if (time == null) return action;
    final local = time.toLocal();
    final labels = MaterialLocalizations.of(context);
    final date = labels.formatMediumDate(local);
    if (!time.isUtc) return '$date · $action';
    final clock = labels.formatTimeOfDay(TimeOfDay.fromDateTime(local));
    return '$date $clock · $action';
  }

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
                      style: Theme.of(
                        context,
                      ).textTheme.bodyMedium?.copyWith(color: colors.onSurface),
                    ),
                  Text(
                    [
                      tr('每次完整备份会新建文件，包含所有用户、设置、订阅、模块仓库、站源模块和记录，不含视频文件。'),
                      tr('自动同步仅处理当前用户的记录，不能代替完整备份。'),
                      backupRestoreSummary,
                    ].join('\n'),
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
                  subtitle: _backupSubtitle(name),
                  onTap: _busy ? null : () => _run(() => _restore(name)),
                ),
          ],
        ),
      ],
    );
  }
}
