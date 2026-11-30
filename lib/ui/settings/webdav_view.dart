import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../webdav_backup.dart';
import '../../webdav_settings.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

class WebDavView extends StatefulWidget {
  const WebDavView({super.key, required this.store});

  final LocalStore store;

  @override
  State<WebDavView> createState() => _WebDavViewState();
}

class _WebDavViewState extends State<WebDavView> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _path = TextEditingController();
  final _client = const WebDavClient();
  var _busy = false;
  var _filesLoaded = false;
  List<String> _files = const [];

  @override
  void initState() {
    super.initState();
    WebDavSettings.load().then((config) {
      if (!mounted) return;
      setState(() {
        _server.text = config.server;
        _user.text = config.user;
        _password.text = config.password;
        _path.text = config.path;
      });
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _user.dispose();
    _password.dispose();
    _path.dispose();
    super.dispose();
  }

  WebDavConfig get _config => WebDavConfig(
    server: _server.text.trim(),
    user: _user.text.trim(),
    password: _password.text,
    path: _path.text.trim(),
  );

  WebDavConfig _requireConfig() {
    final config = _config;
    if (config.server.isEmpty) throw AppFailure('请填写服务器地址');
    if (config.user.isEmpty) throw AppFailure('请填写用户名');
    if (config.password.isEmpty) throw AppFailure('请填写应用密码');
    return config;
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

  String _join(String dir, String name) {
    final prefix = dir.replaceAll(RegExp(r'/+$'), '');
    return prefix.isEmpty ? name : '$prefix/$name';
  }

  Future<String?> _test() async {
    final config = _requireConfig();
    await WebDavSettings.save(config);
    await _client.mkcol(config.server, config.path, config.user, config.password);
    return '连接成功，认证通过';
  }

  Future<String?> _backup() async {
    final config = _requireConfig();
    final repository = AppScope.of(context).repository;
    await WebDavSettings.save(config);
    final modules = [for (final module in await repository.modules()) module.id];
    final content = await widget.store.exportBackup(modules: modules);
    final now = DateTime.now();
    final stamp = now.toIso8601String();
    final fileName = '$appSlug-backup-${stamp.substring(0, 10)}.json';
    if (config.path.isNotEmpty) {
      await _client.mkcol(config.server, config.path, config.user, config.password);
    }
    await _client.put(
      config.server,
      _join(config.path, fileName),
      config.user,
      config.password,
      utf8.encode(content),
    );
    return '已备份到 WebDAV：$fileName（${stamp.substring(11, 19)}）';
  }

  Future<String?> _refresh() async {
    final config = _requireConfig();
    await WebDavSettings.save(config);
    final names = await _client.propfind(
      config.server,
      config.path,
      config.user,
      config.password,
    );
    final files = names
        .where((name) => name.endsWith('.json'))
        .toList()
      ..sort((a, b) => b.compareTo(a));
    if (!mounted) return null;
    setState(() {
      _files = files;
      _filesLoaded = true;
    });
    return files.isEmpty ? '备份目录下没有 .json 文件' : '找到 ${files.length} 个备份文件';
  }

  Future<String?> _restoreLatest() async {
    final config = _requireConfig();
    await WebDavSettings.save(config);
    var files = _files;
    if (files.isEmpty) {
      final names = await _client.propfind(
        config.server,
        config.path,
        config.user,
        config.password,
      );
      files = names
          .where((name) => name.endsWith('.json'))
          .toList()
        ..sort((a, b) => b.compareTo(a));
    }
    if (files.isEmpty) {
      throw AppFailure('备份目录下没有可恢复的 .json 文件');
    }
    return _restore(files.first);
  }

  Future<String?> _restore(String name) async {
    final config = _requireConfig();
    await WebDavSettings.save(config);
    final bytes = await _client.get(
      config.server,
      _join(config.path, name),
      config.user,
      config.password,
    );
    final content = utf8.decode(bytes);
    final data = widget.store.validateBackup(content);
    if (!mounted) return null;
    final modules = (data['modules'] as List?)?.length ?? 0;
    final accepted = await _confirm(
      title: '恢复备份？',
      message: [
        '包含 ${(data['profiles'] as List).length} 个用户${modules > 0 ? '、$modules 个模块' : ''}。',
        '设置项将被备份覆盖；追剧、观看记录、收藏与分组与本机合并，本机独有内容保留；已下载视频保留。',
        '恢复后使用备份内的管理员密码登录${modules > 0 ? '，并可选择安装本机缺少的模块' : ''}。',
      ].join(),
      action: '恢复',
    );
    if (accepted != true || !mounted) return null;
    final navigator = Navigator.of(context);
    await widget.store.importBackup(content, merge: true);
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
            child: const Text('取消'),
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
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: FormTextField(
                controller: _server,
                url: true,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://dav.jianguoyun.com/dav/',
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: FormTextField(
                controller: _user,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  hintText: '坚果云账号邮箱',
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: FormTextField(
                controller: _password,
                obscure: true,
                decoration: const InputDecoration(
                  labelText: '应用密码',
                  helperText: '坚果云「账户信息 → 安全选项」里生成的应用密码',
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: FormTextField(
                controller: _path,
                decoration: const InputDecoration(
                  labelText: '备份目录',
                  hintText: '/backups',
                  helperText: '可留空，留空时上传到 WebDAV 根目录',
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        GroupCard(
          children: [
            _action('测试连接', Icons.wifi_tethering_rounded, _test),
            _action('立即备份到 WebDAV', Icons.cloud_upload_outlined, _backup),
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
                      '从 WebDAV 恢复',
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
                      onPressed: _busy ? null : () => _run(_refresh),
                      child: const Text('刷新列表'),
                    ),
                  ),
                ],
              ),
            ),
            _action('拉取最近备份', Icons.cloud_download_outlined, _restoreLatest),
            if (!_filesLoaded)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text('点击「刷新列表」列出备份目录下的 .json 文件'),
              )
            else if (_files.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text('备份目录下没有 .json 文件'),
              )
            else
              for (final name in _files)
                SettingsTile(
                  title: name,
                  subtitle: '点击恢复此备份',
                  onTap: _busy ? null : () => _run(() => _restore(name)),
                ),
          ],
        ),
      ],
    );
  }
}
