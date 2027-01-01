import 'app_language.dart';
import 'core_bridge.dart';
import 'local_store.dart';
import 'models.dart';

Future<String> exportFullBackup(
  LocalStore store,
  AppRepository repository,
) async {
  final packages = await readBackupModules(repository);
  final subscriptions = await readBackupSubscriptions(repository);
  return store.exportBackup(
    modules: packages.map((package) => package['id']!),
    modulePackages: packages,
    subscriptions: subscriptions,
  );
}

Future<List<Map<String, String>>> readBackupModules(
  AppRepository repository,
) async {
  try {
    final packages = <Map<String, String>>[];
    final ids = <String>{};
    for (final module in await repository.modules()) {
      if (!validSourceId(module.id) || !ids.add(module.id)) {
        throw const FormatException();
      }
      final files = await repository.moduleRead(module.id);
      final manifest = files['manifest'];
      final code = files['code'];
      if (manifest == null ||
          manifest.trim().isEmpty ||
          code == null ||
          code.trim().isEmpty) {
        throw const FormatException();
      }
      packages.add({'id': module.id, 'manifest': manifest, 'code': code});
    }
    return packages;
  } catch (_) {
    throw AppFailure(tr('无法完整读取已安装模块，已停止备份'));
  }
}

List<Map<String, String>> _subscriptions(Map<String, dynamic> status) {
  final rows = status['subscriptions'];
  final count = status['count'];
  if (status['error'] != null ||
      status['ok'] == false ||
      rows is! List ||
      status.containsKey('count') && (count is! int || count != rows.length)) {
    throw const FormatException();
  }
  if (rows.isEmpty &&
      ((status['supportedCount'] ?? 0) != 0 ||
          (status['skippedCount'] ?? 0) != 0)) {
    throw const FormatException();
  }
  final subscriptions = <Map<String, String>>[];
  for (final row in rows) {
    if (row is! Map ||
        row['url'] is! String ||
        (row['url'] as String).trim().isEmpty ||
        row.containsKey('name') && row['name'] is! String) {
      throw const FormatException();
    }
    subscriptions.add({
      'url': (row['url'] as String).trim(),
      'name': row['name'] as String? ?? '',
    });
  }
  if (status.containsKey('url')) {
    final first = status['url'];
    if (first is! String ||
        first.trim() != (subscriptions.firstOrNull?['url'] ?? '')) {
      throw const FormatException();
    }
  }
  return subscriptions;
}

Future<List<Map<String, String>>?> _currentSubscriptions(
  AppRepository repository,
) async {
  final status = await repository.tvboxStatus();
  if (status.isEmpty && !repository.supportsSourceManagement) return null;
  return _subscriptions(status);
}

Future<List<Map<String, String>>> readBackupSubscriptions(
  AppRepository repository,
) async {
  try {
    return await _currentSubscriptions(repository) ?? const [];
  } catch (_) {
    throw AppFailure(tr('无法完整读取订阅列表，已停止备份'));
  }
}

class _SourceResult {
  const _SourceResult(this.message, {this.incomplete = false});

  final String message;
  final bool incomplete;
}

Future<String?> restoreBackupModules(
  AppRepository repository,
  Map<String, dynamic> data,
) async => (await _restoreModules(repository, data))?.message;

Future<_SourceResult?> _restoreModules(
  AppRepository repository,
  Map<String, dynamic> data,
) async {
  final missing = (data['modules'] as List? ?? const []).toSet();
  final packages = data['modulePackages'] as List? ?? const [];
  var restored = 0;
  for (final package in packages) {
    if (package case {
      'id': final String id,
      'manifest': final String manifest,
      'code': final String code,
    }) {
      missing.remove(id);
      if (manifest.trim().isEmpty || code.trim().isEmpty) continue;
      try {
        await repository.moduleWrite(id, code: code, manifest: manifest);
        restored++;
      } catch (_) {
        continue;
      }
    }
  }
  final failed = packages.length - restored + missing.length;
  if (failed > 0) {
    return _SourceResult(
      tr('已恢复 {0} 个站源模块，{1} 个未恢复，可尝试补装', [restored, failed]),
      incomplete: true,
    );
  }
  return restored == 0 ? null : _SourceResult(tr('已恢复 {0} 个站源模块', [restored]));
}

Future<String?> restoreBackupSubscriptions(
  AppRepository repository,
  Map<String, dynamic> data,
) async => (await _restoreSubscriptions(repository, data))?.message;

Future<_SourceResult?> _restoreSubscriptions(
  AppRepository repository,
  Map<String, dynamic> data,
) async {
  final wanted = <String, String>{};
  for (final row in data['subscriptions'] as List? ?? const []) {
    if (row case {'url': final String url} when url.trim().isNotEmpty) {
      final name = row['name'];
      wanted.putIfAbsent(url.trim(), () => name is String ? name : '');
    }
  }
  if (wanted.isEmpty) return null;
  final List<Map<String, String>>? current;
  try {
    current = await _currentSubscriptions(repository);
  } catch (_) {
    return _SourceResult(
      tr('无法读取本机订阅，已跳过备份中的 {0} 条订阅', [wanted.length]),
      incomplete: true,
    );
  }
  if (current == null) {
    return _SourceResult(
      tr('订阅功能未启用，已跳过备份中的 {0} 条订阅', [wanted.length]),
      incomplete: true,
    );
  }
  final existing = {for (final item in current) item['url']!};
  var kept = 0;
  var added = 0;
  for (final entry in wanted.entries) {
    if (existing.contains(entry.key)) {
      kept++;
      continue;
    }
    try {
      final result = await repository.tvboxSubscribe(
        entry.key,
        name: entry.value,
      );
      if (result['error'] != null || result['ok'] == false) continue;
      if (result.containsKey('subscriptions') &&
          !_subscriptions(result).any((item) => item['url'] == entry.key)) {
        continue;
      }
      added++;
    } catch (_) {
      continue;
    }
  }
  final failed = wanted.length - kept - added;
  if (failed > 0) {
    return _SourceResult(
      tr('订阅已添加 {0} 条，保留已有 {1} 条，{2} 条未恢复', [added, kept, failed]),
      incomplete: true,
    );
  }
  return added > 0
      ? _SourceResult(tr('已重新添加 {0} 条订阅地址', [added]))
      : _SourceResult(tr('已保留本机已有的 {0} 条订阅', [kept]));
}

Future<List<String>> applyFullBackup(
  LocalStore store,
  AppRepository repository,
  String content,
) async {
  final results = <_SourceResult>[];
  await store.importBackup(
    content,
    merge: true,
    restoreSources: (data) async {
      results.addAll([
        ?await _restoreModules(repository, data),
        ?await _restoreSubscriptions(repository, data),
      ]);
    },
  );
  return [
    if (results.any((result) => result.incomplete)) tr('用户、设置和记录已恢复'),
    for (final result in results) result.message,
  ];
}
