import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';

Future<T> _runFilePicker<T>(Future<T> Function() work) async {
  try {
    return await work();
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
    }
    rethrow;
  }
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) async {
  final repository = AppScope.of(context).repository;
  final List<String> modules;
  try {
    modules = [for (final module in await repository.modules()) module.id];
  } catch (failure) {
    throw StateError(tr('无法读取已安装模块，尚未写出备份文件：{0}', [failure]));
  }
  final content = await store.exportBackup(
    modules: modules,
    subscriptions: await readBackupSubscriptions(repository),
  );
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName:
          '$appSlug-backup-${DateTime.now().toIso8601String().substring(0, 10)}.json',
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'application/json',
    ),
  );
  return saved == null ? null : tr('备份已保存');
}

Future<List<Map<String, String>>> readBackupSubscriptions(
  AppRepository repository,
) async {
  try {
    final status = await repository.tvboxStatus();
    return [
      for (final item in status['subscriptions'] as List? ?? const [])
        if (item is Map &&
            item['url'] is String &&
            (item['url'] as String).trim().isNotEmpty)
          {
            'url': item['url'] as String,
            'name': item['name'] is String ? item['name'] as String : '',
          },
    ];
  } catch (_) {
    return const [];
  }
}

Future<String?> restoreBackupSubscriptions(
  AppRepository repository,
  Map<String, dynamic> data,
) async {
  final wanted = [
    for (final item in data['subscriptions'] as List? ?? const [])
      if (item is Map && item['url'] is String)
        (
          url: (item['url'] as String).trim(),
          name: item['name'] is String ? item['name'] as String : '',
        ),
  ].where((item) => item.url.isNotEmpty).toList();
  if (wanted.isEmpty) return null;
  final existing = {
    for (final item in await readBackupSubscriptions(repository)) item['url']!,
  };
  var added = 0;
  final failed = <String>[];
  for (final item in wanted) {
    if (existing.contains(item.url)) continue;
    try {
      await repository.tvboxSubscribe(item.url, name: item.name);
      added++;
    } catch (_) {
      failed.add(item.url);
    }
  }
  if (failed.isNotEmpty) {
    return tr('有 {0} 条订阅地址没能重新添加：{1}', [failed.length, failed.first]);
  }
  return added > 0 ? tr('已重新添加 {0} 条订阅地址', [added]) : null;
}

Future<String?> _pickBackup() async {
  final file = await _runFilePicker(
    () =>
        FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']),
  );
  if (file == null) return null;
  final size = await file.length();
  if (size == null || size > 8 * 1024 * 1024) {
    throw FormatException(tr('备份文件过大或无法读取'));
  }
  return utf8.decode(await file.readAsBytes());
}

Future<String?> restoreBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  final modules = (data['modules'] as List?)?.length ?? 0;
  final accepted = await _confirm(
    context,
    title: tr('恢复备份？'),
    message: [
      '包含 ${(data['profiles'] as List).length} 个用户${modules > 0 ? '、$modules 个模块' : ''}。',
      '设置项将被备份覆盖；追剧、观看记录、收藏与分组与本机合并，本机独有内容保留；已下载视频保留。',
      '恢复后使用备份内的管理员密码登录${modules > 0 ? '，并可选择安装本机缺少的模块' : ''}。',
    ].join(),
    action: tr('恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  final navigator = Navigator.of(context);
  final repository = AppScope.of(context).repository;
  await store.importBackup(content, merge: true);
  final message = await restoreBackupSubscriptions(repository, data);
  if (message != null && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
  navigator.popUntil((route) => route.isFirst);
  return null;
}

Future<String?> recoverBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  store.validateBackup(content);
  final accepted = await _confirm(
    context,
    title: tr('从备份恢复用户与记录？'),
    message: tr('将使用这份备份替换损坏的用户配置、追剧、观看记录和偏好设置；已下载视频保留。建议先导出原始配置。'),
    action: tr('继续恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  await showPasswordDialog(
    context,
    title: tr('验证管理员'),
    helper: tr('原配置或备份中的管理员密码'),
    onSubmit: (pin) => store.recoverBackup(content, pin: pin),
  );
  return null;
}

Future<String?> exportRecoveryFile(LocalStore store) async {
  final content = await store.exportRecoveryData();
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName: '$appSlug-recovery.json',
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'application/json',
    ),
  );
  return saved == null ? null : tr('原始配置已保存');
}

Future<bool?> _confirm(
  BuildContext context, {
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
