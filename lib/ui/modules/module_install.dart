import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import 'source_controls.dart';

Future<String?> applyModuleInstall(
  AppRepository repository,
  LocalStore store,
  SourceModule module, {
  bool enable = true,
  bool allowSiteRecovery = false,
}) async {
  final admin = allowSiteRecovery ? moduleAdminKey(store) : null;
  bool stillAdmin() =>
      admin != null &&
      admin == moduleAdminKey(store) &&
      admin == repository.siteRecoveryAdminKey;
  String recoveryWarning() =>
      tr('已安装 {0}，但未能确认自动换址。请稍后在「换源」中重试。', [module.name]);

  if (allowSiteRecovery && !stillAdmin()) {
    throw AppFailure(tr('用户已切换，请重新操作'));
  }
  final id = await repository.installModule(module.token);
  if (allowSiteRecovery && (id != module.id || !stillAdmin())) {
    return recoveryWarning();
  }
  if (enable && !module.installed) {
    try {
      await store.setSourceEnabled(id, true);
    } catch (_) {
      if (allowSiteRecovery && !stillAdmin()) return recoveryWarning();
      rethrow;
    }
  }
  final notices = <String>[];
  if (allowSiteRecovery &&
      !await _enableSiteRecovery(repository, module, stillAdmin)) {
    notices.add(recoveryWarning());
  }
  if (allowSiteRecovery && !stillAdmin()) return recoveryWarning();
  if (SourceSite.byId(id).devices) {
    try {
      if (!await repository.sourceDevices(id) &&
          !await repository.sourceDevices(id, register: true)) {
        throw AppFailure(tr('设备注册未完成'));
      }
    } catch (failure) {
      notices.add(tr('{0} 已安装，但{1}；下次打开应用时会再次注册', [module.name, failure]));
    }
  }
  return notices.isEmpty ? null : notices.join('\n');
}

Future<bool> _enableSiteRecovery(
  AppRepository repository,
  SourceModule module,
  bool Function() stillAdmin,
) async {
  final preview = module.autoSiteRecovery;
  if (preview == null || preview.pinned || !stillAdmin()) return false;
  try {
    final status = ModuleSiteStatus.fromJson(
      await repository.moduleSite(module.id, 'siteStatus'),
    ).autoSiteRecovery;
    if (!stillAdmin() ||
        status == null ||
        !preview.samePolicy(status) ||
        status.pinned) {
      return false;
    }
    if (status.enabled) return true;
    final saved = ModuleSiteStatus.fromJson(
      await repository.setModuleSiteRecovery(
        module.id,
        enabled: true,
        policyId: preview.policyId,
      ),
    ).autoSiteRecovery;
    return stillAdmin() && saved?.confirms(preview, requested: true) == true;
  } catch (_) {
    return false;
  }
}

Future<String> installIndexedModules(
  AppRepository repository,
  LocalStore store,
  List<ModuleIndexEntry> entries, {
  bool enable = true,
  String Function(ModuleIndexEntry)? mirrorFor,
}) async {
  final failures = <String>[];
  final notices = <String>[];
  for (final entry in entries) {
    try {
      final warning = await applyModuleInstall(
        repository,
        store,
        (await repository.prepareModule(
          indexed: entry.id,
          bundled: entry.bundled,
          mirror: mirrorFor?.call(entry),
        )).first,
        enable: enable,
      );
      if (warning != null) notices.add(warning);
    } catch (failure) {
      failures.add(tr('{0}：{1}', [entry.name, failure]));
    }
  }
  return [
    tr('已安装 {0} 个站源', [entries.length - failures.length]),
    if (failures.isNotEmpty)
      tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
    ...notices,
  ].join(tr('，'));
}

Future<void> offerRestoredModules(
  BuildContext context,
  LocalStore store,
) async {
  final wanted = store.takeRestoredModules();
  if (wanted.isEmpty || !store.profile.admin || store.locked) return;
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  final List<ModuleIndexEntry> entries;
  final List<String> unknown;
  try {
    final installed = {
      for (final module in await repository.modules()) module.id,
    };
    final latest = <String, ModuleIndexEntry>{};
    for (final entry in (await repository.moduleIndex()).entries) {
      final current = latest[entry.id];
      if (current == null ||
          isNewerModuleVersion(entry.version, current.version)) {
        latest[entry.id] = entry;
      }
    }
    final missing = [
      for (final id in wanted)
        if (!installed.contains(id)) id,
    ];
    entries = [for (final id in missing) ?latest[id]];
    unknown = [
      for (final id in missing)
        if (!latest.containsKey(id)) id,
    ];
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(content: Text(tr('无法读取模块仓库，备份里的模块未安装：{0}', [failure]))),
    );
    return;
  }
  if (entries.isEmpty || !context.mounted) return;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (_) => BatchInstallDialog(
      entries: entries,
      title: tr('安装备份里的模块？'),
      message: [
        tr('备份里有 {0} 个模块本机还没有安装，安装后按备份里的站源开关启用。', [entries.length]),
        if (unknown.isNotEmpty) tr('另有 {0} 个模块不在仓库里，需要手动安装。', [unknown.length]),
      ].join(''),
    ),
  );
  if (accepted != true) return;
  messenger.showSnackBar(
    SnackBar(content: Text(tr('正在安装 {0} 个模块', [entries.length]))),
  );
  final summary = await installIndexedModules(
    repository,
    store,
    entries,
    enable: false,
  );
  messenger.showSnackBar(SnackBar(content: Text(summary)));
}

class BatchInstallDialog extends StatelessWidget {
  const BatchInstallDialog({
    super.key,
    required this.entries,
    required this.title,
    required this.message,
    this.confirmLabel = '全部安装',
  });
  final List<ModuleIndexEntry> entries;
  final String title;
  final String message;
  final String confirmLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final adult = entries.where((entry) => entry.adult).length;
    return SourceDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(message),
            Text(tr('各站源可访问的域名和功能，安装后可在「已安装」里查看。')),
            for (final entry in entries)
              Row(
                spacing: 8,
                children: [
                  Expanded(child: Text('${entry.name} · ${entry.version}')),
                  if (entry.adult)
                    Text(tr('限制级'), style: TextStyle(color: colors.error)),
                ],
              ),
            if (adult > 0)
              Text(
                tr('包含 {0} 个限制级站源。', [adult]),
                style: TextStyle(color: colors.error),
              ),
            Text(tr('安装失败的会跳过，完成后提示结果。')),
          ],
        ),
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
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(confirmLabel)),
          ),
        ),
      ],
    );
  }
}
