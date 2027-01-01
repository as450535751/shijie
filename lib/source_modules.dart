import 'package:flutter/foundation.dart' show listEquals;

import 'app_language.dart';

class DynamicHostPolicy {
  const DynamicHostPolicy({
    required this.mode,
    this.sources = const [],
    this.max = 4,
    this.httpsOnly = true,
    this.includeSubdomains = false,
    this.active = const [],
  });
  factory DynamicHostPolicy.fromJson(Map<String, dynamic> json) =>
      DynamicHostPolicy(
        mode: json['mode'] as String? ?? '',
        sources: (json['sources'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        max: json['max'] as int? ?? 4,
        httpsOnly: json['httpsOnly'] != false,
        includeSubdomains: json['includeSubdomains'] == true,
        active: (json['active'] as List? ?? const [])
            .whereType<String>()
            .toList(),
      );
  final String mode;
  final List<String> sources;
  final int max;
  final bool httpsOnly;
  final bool includeSubdomains;
  final List<String> active;

  bool get isScript => mode == 'script';
  bool get isDiscovered => mode == 'discovered';
}

class ModuleSiteRecovery {
  const ModuleSiteRecovery._({
    required this.publishPages,
    required this.policyId,
    required this.enabled,
    required this.pinned,
    required this.activeSite,
  });

  final List<String> publishPages;
  final String policyId;
  final bool enabled;
  final bool pinned;
  final String activeSite;

  static final _host = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*$',
  );

  static bool _validAddress(Object? value, {bool origin = false}) {
    if (value is! String) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        _host.hasMatch(uri.host) &&
        value == 'https://${uri.host}${uri.path}' &&
        !uri.path.contains('//') &&
        (!origin || uri.path.isEmpty);
  }

  static ModuleSiteRecovery? tryParse(Object? data, {bool preview = false}) {
    if (data is! Map) return null;
    final policy = data['policyId'];
    final pages = data['publishPages'];
    final active = data['activeSite'] ?? '';
    if (policy is! String ||
        policy.trim().isEmpty ||
        pages is! List ||
        pages.isEmpty ||
        pages.length > 3 ||
        pages.any((page) => !_validAddress(page)) ||
        pages.toSet().length != pages.length ||
        active is! String ||
        (active.isNotEmpty && !_validAddress(active, origin: true)) ||
        (data['enabled'] != null && data['enabled'] is! bool) ||
        (data['pinned'] != null && data['pinned'] is! bool)) {
      return null;
    }
    return ModuleSiteRecovery._(
      publishPages: List<String>.unmodifiable(pages),
      policyId: policy,
      enabled: !preview && data['enabled'] == true,
      pinned: data['pinned'] == true,
      activeSite: preview ? '' : active,
    );
  }

  bool samePolicy(ModuleSiteRecovery other) =>
      policyId == other.policyId &&
      listEquals(publishPages, other.publishPages);

  bool confirms(ModuleSiteRecovery shown, {required bool requested}) =>
      samePolicy(shown) && enabled == requested && !(requested && pinned);

  String get disclosure => [
    tr('仅对本机的此模块生效。使用时，应用可以检查以下发布页。站点迁移或不可用时，可能会访问新的公网域名。'),
    ...publishPages,
  ].join('\n');
}

class ModuleSiteStatus {
  ModuleSiteStatus.fromJson(Map<String, dynamic> json)
    : site = json['site'] is String ? json['site'] as String : '',
      publishPage = json['publishPage'] is String
          ? json['publishPage'] as String
          : '',
      autoSiteRecovery = json['error'] == null && json['site'] is String
          ? ModuleSiteRecovery.tryParse(json['autoSiteRecovery'])
          : null;

  final String site;
  final String publishPage;
  final ModuleSiteRecovery? autoSiteRecovery;
}

class SourceModule {
  const SourceModule({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.baseUrl = '',
    this.api = 1,
    this.hosts = const [],
    this.dynamicHosts,
    this.autoSiteRecovery,
    this.capabilities = const [],
    this.adult = false,
    this.installed = false,
    this.previous = '',
    this.token = '',
    this.error = '',
  });
  factory SourceModule.fromJson(
    Map<String, dynamic> json, {
    bool preview = false,
  }) => SourceModule(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    description: json['description'] as String? ?? '',
    baseUrl: json['baseUrl'] as String? ?? '',
    api: json['api'] as int? ?? 1,
    hosts: (json['hosts'] as List? ?? const []).whereType<String>().toList(),
    dynamicHosts: json['dynamicHosts'] is Map<String, dynamic>
        ? DynamicHostPolicy.fromJson(
            json['dynamicHosts'] as Map<String, dynamic>,
          )
        : null,
    autoSiteRecovery: ModuleSiteRecovery.tryParse(
      json['autoSiteRecovery'],
      preview: preview || (json['token'] as String? ?? '').isNotEmpty,
    ),
    capabilities: (json['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    adult: json['adult'] == true,
    installed: json['installed'] == true,
    previous: json['previous'] as String? ?? '',
    token: json['token'] as String? ?? '',
    error: json['error'] as String? ?? '',
  );
  final String id;
  final String name;
  final String version;
  final String description;
  final String baseUrl;
  final int api;
  final List<String> hosts;
  final DynamicHostPolicy? dynamicHosts;
  final ModuleSiteRecovery? autoSiteRecovery;
  final List<String> capabilities;
  final bool adult;
  final bool installed;
  final String previous;
  final String token;
  final String error;
}

class ModuleHealth {
  const ModuleHealth({
    required this.source,
    required this.checkedAt,
    required this.ok,
    required this.latencyMs,
    required this.failures,
    required this.statusCode,
    required this.error,
    this.inconclusive = false,
    this.basis = '',
  });

  factory ModuleHealth.fromJson(Map<String, dynamic> json) => ModuleHealth(
    source: json['source'] as String? ?? '',
    checkedAt: DateTime.tryParse(json['checkedAt'] as String? ?? '')?.toLocal(),
    ok: json['ok'] == true,
    latencyMs: json['latencyMs'] as int? ?? 0,
    failures: json['failures'] as int? ?? 0,
    statusCode: json['statusCode'] as int? ?? 0,
    error: json['error'] as String? ?? '',
    inconclusive: json['inconclusive'] == true,
    basis: json['basis'] as String? ?? '',
  );

  final String source;
  final DateTime? checkedAt;
  final bool ok;
  final int latencyMs;
  final int failures;
  final int statusCode;
  final String error;

  final bool inconclusive;
  final String basis;

  bool get playbackChecked => basis == 'playback';

  String get label => switch (this) {
    ModuleHealth(playbackChecked: true, ok: true) => '已取得播放链接 · $latencyMs ms',
    ModuleHealth(playbackChecked: true) => '取流未通过',
    ModuleHealth(ok: true, basis: 'catalog') => '列表或搜索可用 · $latencyMs ms',
    ModuleHealth(ok: true, basis: 'probe') => '站点已响应 · $latencyMs ms',
    ModuleHealth(ok: true) => '$latencyMs ms',
    ModuleHealth(inconclusive: true) => '状态待确认',
    ModuleHealth(failures: >= 2) => '可能失效',
    _ => '连接失败',
  };
}

String describeDynamicHostPolicy(SourceModule module) {
  final policy = module.dynamicHosts;
  if (policy == null) return '';
  final protocol = policy.httpsOnly ? 'HTTPS' : 'HTTP / HTTPS';
  final summary = policy.isScript
      ? (policy.includeSubdomains
            ? tr('模块可自行注册任意 {0} 公网域名及子域名（最多 {1} 个），请仅安装信任来源的模块', [
                protocol,
                policy.max,
              ])
            : tr('模块可自行注册任意 {0} 公网域名（最多 {1} 个），请仅安装信任来源的模块', [
                protocol,
                policy.max,
              ]))
      : (policy.includeSubdomains
            ? tr('由 {0} 动态发现的 {1} 公网域名及子域名（最多 {2} 个）', [
                policy.sources.join(tr('、')),
                protocol,
                policy.max,
              ])
            : tr('由 {0} 动态发现的 {1} 公网域名（最多 {2} 个）', [
                policy.sources.join(tr('、')),
                protocol,
                policy.max,
              ]));
  if (!module.capabilities.contains('account')) return summary;
  return '$summary\n${tr('注意：该模块支持账号登录，账号凭证可能发往动态域名')}';
}

bool isDynamicHostWarning(SourceModule module) {
  final policy = module.dynamicHosts;
  if (policy == null) return false;
  return policy.isScript ||
      !policy.httpsOnly ||
      module.capabilities.contains('account');
}

class ModuleIndexEntry {
  const ModuleIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.repo = '',
    this.adult = false,
    this.bundled = false,
  });
  factory ModuleIndexEntry.fromJson(Map<String, dynamic> json) =>
      ModuleIndexEntry(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        description: json['description'] as String? ?? '',
        repo: json['repo'] as String? ?? '',
        adult: json['adult'] == true,
        bundled: json['bundled'] == true,
      );
  final String id;
  final String name;
  final String version;
  final String description;
  final String repo;
  final bool adult;
  final bool bundled;
}

class ModuleStore {
  const ModuleStore(this.entries, {this.warning = '', this.mirrorNotice = ''});

  factory ModuleStore.fromJson(Map<String, dynamic> json) => ModuleStore(
    [
      for (final row in json['items'] as List? ?? const [])
        ModuleIndexEntry.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
    warning: json['warning'] as String? ?? '',
    mirrorNotice: json['mirrorNotice'] as String? ?? '',
  );

  final List<ModuleIndexEntry> entries;
  final String warning;
  final String mirrorNotice;
}

bool isNewerModuleVersion(String latest, String installed) {
  List<int>? parse(String version) {
    final parts = version.split('.').map(int.tryParse).toList();
    return parts.length == 3 && !parts.contains(null)
        ? parts.cast<int>()
        : null;
  }

  final next = parse(latest);
  final current = parse(installed);
  if (next == null) return false;
  if (current == null) return latest != installed;
  for (var index = 0; index < 3; index++) {
    if (next[index] != current[index]) return next[index] > current[index];
  }
  return false;
}

Map<String, String> get moduleCapabilityNames => {
  'search': tr('搜索'),
  'account': tr('账号登录'),
  'suggestions': tr('搜索联想'),
  'recommendations': tr('推荐'),
  'danmaku': tr('弹幕'),
  'devices': tr('设备注册'),
  'rankings': tr('榜单'),
  'seasons': tr('分季'),
  'cover': tr('封面'),
  'metadata': tr('补充信息'),
  'catalogState': tr('目录状态'),
};

String? missingSourceHint(Map<String, int> counts, String unit) {
  final total = counts.values.fold(0, (sum, count) => sum + count);
  return total == 0
      ? null
      : tr('有 {0} {1}来自未安装的站源，在 我的 › 模块 安装后恢复显示', [total, unit]);
}
