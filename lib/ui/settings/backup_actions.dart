import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../../app_build.dart';
import '../../app_language.dart';
import '../../backup_codec.dart';
import '../../backup_sources.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../webdav_client.dart';
import '../../webdav_sync.dart';
import '../../webdav_sync_data.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';

export '../../backup_sources.dart';

String backupFailureMessage(Object failure) => switch (failure) {
  BackupDecodeException() => tr(failure.message),
  AppFailure() => failure.message,
  WebDavException() => failure.message,
  StateError() => failure.message,
  FormatException(source: null, :final message) when message.isNotEmpty =>
    message,
  FormatException() || TypeError() => tr('不支持的备份格式'),
  _ => tr('备份或恢复失败，请检查文件和访问权限后重试'),
};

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

void _requireAdmin(LocalStore store, int epoch) {
  if (store.profileEpoch != epoch) {
    throw AppFailure(tr('当前用户已变更，请重试'));
  }
  if (store.locked || !store.profile.admin) {
    throw AppFailure(tr('仅管理员可以备份或恢复完整数据'));
  }
}

Future<({String name, String content})> _prepareBackup(
  LocalStore store,
  AppRepository repository,
) async {
  final epoch = store.profileEpoch;
  _requireAdmin(store, epoch);
  final content = await exportFullBackup(store, repository);
  _requireAdmin(store, epoch);
  return (
    name: WebDavSyncController.fullBackupFileName(DateTime.now()),
    content: content,
  );
}

Future<String> uploadBackupFile(
  WebDavSyncController controller,
  AppRepository repository,
) async {
  final config = controller.config;
  final file = await _prepareBackup(controller.store, repository);
  if (controller.config != config) {
    throw AppFailure(tr('WebDAV 配置已变更，请重新备份'));
  }
  await controller.uploadFullBackup(file.name, file.content);
  return file.name;
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) =>
    saveLocalBackup(store, AppScope.of(context).repository);

Future<String?> saveLocalBackup(
  LocalStore store,
  AppRepository repository,
) async {
  final file = await _prepareBackup(store, repository);
  final bytes = utf8.encode(file.content);
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName: file.name,
      bytes: bytes,
      mimeType: 'application/json',
    ),
  );
  if (saved == null) return null;
  if (saved.isScheme('file') && await _matchesFile(saved, bytes)) {
    return tr('备份已保存');
  }
  return tr('本地备份未验证，请在保存位置核对文件');
}

Future<bool> _matchesFile(Uri uri, Uint8List bytes) async {
  try {
    var offset = 0;
    await for (final chunk in File.fromUri(uri).openRead()) {
      final end = offset + chunk.length;
      if (end > bytes.length ||
          !listEquals(chunk, Uint8List.sublistView(bytes, offset, end))) {
        return false;
      }
      offset = end;
    }
    return offset == bytes.length;
  } catch (_) {
    return false;
  }
}

Future<BackupSelection?> pickBackupFile(LocalStore store) async {
  final epoch = store.profileEpoch;
  if (store.configurationError == null) _requireAdmin(store, epoch);
  final file = await _runFilePicker(
    () => Platform.isAndroid
        ? FilePicker.pickFile()
        : FilePicker.pickFile(
            type: FileType.custom,
            allowedExtensions: const ['json', 'gz'],
          ),
  );
  if (file == null) return null;
  final size = await file.length();
  if (size == null || size < 0 || size > backupMaxBytes) {
    throw AppFailure(tr('备份文件过大或无法读取'));
  }
  final bytes = Uint8List(size);
  var offset = 0;
  await for (final chunk in file.readAsByteStream()) {
    final end = offset + chunk.length;
    if (end > backupMaxBytes) throw BackupDecodeException.tooLarge;
    if (end > size) throw BackupDecodeException.damaged;
    bytes.setRange(offset, end, chunk);
    offset = end;
  }
  if (offset != size) throw BackupDecodeException.damaged;
  if (store.profileEpoch != epoch) {
    throw AppFailure(tr('当前用户已变更，请重试'));
  }
  final content = decodeBackupBytes(bytes, maxBytes: backupMaxBytes);
  return BackupSelection(store, file.name, content);
}

class BackupSelection {
  factory BackupSelection(LocalStore store, String name, String content) {
    final data = store.validateBackup(content);
    final modules = {
      ...?data['modules'] as List?,
      for (final item in data['modulePackages'] as List? ?? const [])
        item['id'],
    };
    return BackupSelection._(
      store,
      content,
      name,
      (data['profiles'] as List).length,
      modules.length,
      (data['subscriptions'] as List?)?.length ?? 0,
    );
  }

  BackupSelection._(
    this._store,
    this._content,
    this.name,
    this.profiles,
    this.modules,
    this.subscriptions,
  ) : _epoch = _store.profileEpoch;

  final LocalStore _store;
  final String _content;
  final int _epoch;
  final String name;
  final int profiles;
  final int modules;
  final int subscriptions;

  Future<List<String>?> restore(
    AppRepository repository, {
    required Future<bool?> Function() confirm,
  }) async {
    _requireAdmin(_store, _epoch);
    if (await confirm() != true) return null;
    _requireAdmin(_store, _epoch);
    final results = await applyFullBackup(_store, repository, _content);
    if (_store.configurationError case final error?) throw AppFailure(error);
    return {tr('用户、设置和记录已恢复'), ...results}.toList();
  }

  Future<void> recover(String pin) async {
    if (_store.profileEpoch != _epoch) {
      throw AppFailure(tr('当前用户已变更，请重试'));
    }
    try {
      await _store.recoverBackup(_content, pin: pin);
      if (_store.configurationError case final error?) throw AppFailure(error);
    } catch (failure) {
      throw AppFailure(backupFailureMessage(failure));
    }
  }
}

String get backupRestoreSummary =>
    tr('恢复会覆盖本机设置，保留本机独有用户，合并追剧、收藏和分组。观看和搜索记录按时间合并。');

String _selectedFile(BackupSelection backup) => tr('所选备份：{0}', [
  backup.name.replaceAll(
    RegExp(r'[\x00-\x1f\x7f\u2028-\u202e\u2066-\u2069]'),
    '',
  ),
]);

Future<String?> restoreBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final backup = await pickBackupFile(store);
  if (backup == null || !context.mounted) return null;
  return restoreSelectedBackup(context, backup);
}

Future<String?> restoreSelectedBackup(
  BuildContext context,
  BackupSelection backup,
) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final messages = await backup.restore(
    AppScope.of(context).repository,
    confirm: () async {
      final accepted = await _confirm(
        context,
        title: tr('恢复备份？'),
        message: [
          _selectedFile(backup),
          tr('包含 {0} 个用户、{1} 个模块、{2} 条订阅，不含视频文件。', [
            backup.profiles,
            backup.modules,
            backup.subscriptions,
          ]),
          backupRestoreSummary,
          tr('合并时会考虑删除和清空时间。每位用户最多保留最近 {0} 条观看记录和 {1} 条搜索记录。', [
            webDavMaxHistory,
            webDavMaxRecentSearches,
          ]),
          tr('优先保留本机已设置的管理员密码。管理员保护冲突或用户、追剧数量超限时，恢复将中止。'),
          if (backup.modules > 0 || backup.subscriptions > 0)
            tr('将去重添加订阅并尝试安装站源模块。部分失败时会列出结果，已恢复的用户、设置和记录仍会保留。'),
        ].join('\n\n'),
        action: tr('恢复'),
      );
      return accepted == true && context.mounted;
    },
  );
  if (messages == null) return null;
  if (navigator.mounted) navigator.popUntil((route) => route.isFirst);
  if (messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(messages.join('\n')),
        duration: Duration(seconds: messages.length > 1 ? 10 : 4),
      ),
    );
  }
  return null;
}

Future<String?> recoverBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final BackupSelection? backup;
  try {
    backup = await pickBackupFile(store);
  } catch (failure) {
    return backupFailureMessage(failure);
  }
  if (backup == null || !context.mounted) return null;
  final accepted = await _confirm(
    context,
    title: tr('从备份恢复用户与记录？'),
    message: [
      _selectedFile(backup),
      tr('包含 {0} 个用户。', [backup.profiles]),
      tr('此操作会替换本机用户、追剧、记录和设置，不会合并本机独有用户。建议先导出原始配置。'),
      tr('备份不含视频文件。修复配置时不会自动添加订阅或安装站源模块。'),
      tr('如果能读取原管理员的密码设置，必须验证原密码；否则需要验证备份中的管理员密码。'),
    ].join('\n\n'),
    action: tr('继续恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  final restored = await showPasswordDialog(
    context,
    title: tr('验证管理员'),
    helper: tr('原配置或备份中的管理员密码'),
    onSubmit: backup.recover,
  );
  return restored ? tr('用户、设置和记录已恢复') : null;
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
    scrollable: true,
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
