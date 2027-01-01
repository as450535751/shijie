import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';
import 'storage_view.dart';

class DataCard extends StatefulWidget {
  const DataCard({
    super.key,
    required this.store,
    required this.onCleared,
    this.targetKeys = const {},
  });
  final LocalStore store;
  final VoidCallback onCleared;
  final Map<String, GlobalKey> targetKeys;

  @override
  State<DataCard> createState() => _DataCardState();
}

class _DataCardState extends State<DataCard> {
  int? _cacheBytes;
  ({int bytes, int capacity})? _videoCache;
  bool _savingCapacity = false;
  int _measurement = 0;
  bool _clearing = false;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _measure();
  }

  Future<void> _measure() async {
    final repository = AppScope.of(context).repository;
    final measurement = ++_measurement;
    ({int bytes, int capacity})? video;
    try {
      video = await repository.videoCache();
    } catch (_) {
      video = null;
    }
    final bytes = await repository.cacheBytes().catchError((Object _) => -1);
    if (!mounted || measurement != _measurement) return;
    setState(() {
      _cacheBytes = bytes;
      _videoCache = video;
    });
  }

  Future<void> _setCapacity(int bytes) async {
    if (_savingCapacity || _clearing) return;
    setState(() => _savingCapacity = true);
    final repository = AppScope.of(context).repository;
    await saveSetting(context, () => repository.setVideoCacheCapacity(bytes));
    if (!mounted) return;
    await _measure();
    if (mounted) setState(() => _savingCapacity = false);
  }

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    final messenger = ScaffoldMessenger.of(context);
    await saveSetting(context, () async {
      await AppScope.of(context).repository.clearCache();
      messenger.showSnackBar(SnackBar(content: Text(tr('缓存已清理'))));
    });
    if (!mounted) return;
    setState(() => _clearing = false);
    widget.onCleared();
    await _measure();
  }

  Future<void> _deleteAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('删除全部数据？')),
        content: Text(
          tr('将删除所有用户、追剧、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。完成后应用会退出。'),
        ),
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
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final store = widget.store;
    if (store.adminProtected &&
        !await showPasswordDialog(
          context,
          title: tr('验证管理员'),
          onSubmit: store.verifyAdmin,
        )) {
      return;
    }
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            spacing: 20,
            children: [
              CircularProgressIndicator(),
              Expanded(child: Text(tr('正在删除，请保持应用运行…'))),
            ],
          ),
        ),
      ),
    );
    List<String> leftover;
    try {
      leftover = await store.eraseAll(repository.deleteAllData);
    } catch (failure) {
      navigator.pop();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
      return;
    }
    navigator.pop();
    if (leftover.isEmpty && !Platform.isIOS) exit(0);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(tr('数据已删除')),
          content: SelectableText(
            [
              if (leftover.isNotEmpty)
                tr('以下文件没能删除，请退出后手动删除：\n{0}', [leftover.join('\n')]),
              if (Platform.isIOS) tr('请从后台划掉应用后重新打开。'),
            ].join('\n\n'),
          ),
          actions: [
            if (!Platform.isIOS)
              FilledButton(
                autofocus: true,
                onPressed: () => exit(0),
                child: Text(tr('退出应用')),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    final bytes = _cacheBytes;
    return SettingsCard(
      children: [
        if (_videoCache case final video?)
          ValueTile<int>(
            key: widget.targetKeys['storage.videoCache'],
            title: tr('视频磁盘缓存'),
            subtitle: [
              tr('已用 {0}', [storageSize(video.bytes)]),
              admin ? tr('达到上限时优先清理最久未播放的片段') : tr('需要管理员'),
            ].join(' · '),
            options: {
              0: tr('关闭'),
              256 << 20: '256 MB',
              512 << 20: '512 MB',
              for (final gb in [1, 2, 4, 8, 16]) gb << 30: '$gb GB',
            },
            value: video.capacity,
            onChanged: admin && !_clearing && !_savingCapacity
                ? _setCapacity
                : null,
          ),
        SettingsTile(
          key: widget.targetKeys['storage.cache'],
          title: tr('清理缓存'),
          subtitle: [
            if (bytes != null) tr('已用 {0}', [storageSize(bytes)]),
            tr('清理视频片段、海报、目录和榜单，保留已下载的视频'),
          ].join(' · '),
          enabled: !_clearing && !_savingCapacity,
          onTap: _clearCache,
        ),
        SettingsTile(
          key: widget.targetKeys['storage.deleteAll'],
          title: tr('删除全部数据'),
          subtitle: admin ? tr('删除用户、记录、设置、模块、缓存和已下载的视频，完成后退出应用') : tr('需要管理员'),
          enabled: admin,
          onTap: _deleteAll,
        ),
      ],
    );
  }
}
