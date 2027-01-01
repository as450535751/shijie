import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;

import 'app_language.dart';

const hongguoSourceId = 'hongguo';
const linkSourceId = 'link';
const linkUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

bool validSourceId(String id) => RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id);

class SourceSite {
  const SourceSite(
    this.id,
    this.name,
    this.description, {
    this.group = '',
    this.groupLabel = '',
    this.customActionLabel = '',
    this.customActionHint = '',
    this.entryLabel = '',
    this.available = true,
    this.pagedSearch = false,
    this.searchCategories = const [],
    this.searchSuggestions = false,
    this.recommends = false,
    this.danmaku = false,
    this.comments = false,
    this.live = false,
    this.imageTransform = false,
    this.siteRotation = false,
    this.devices = false,
    this.account = false,
    this.metadata = false,
    this.seasons = false,
    this.adult = false,
    this.vipPrompt = true,
    this.hosts = const [],
    this.baseUrl = '',
  });
  factory SourceSite.fromJson(Map<String, dynamic> json) => SourceSite(
    json['id'] as String? ?? '',
    json['name'] as String? ?? '',
    json['description'] as String? ?? '',
    group: json['group'] as String? ?? '',
    groupLabel: json['groupName'] as String? ?? '',
    customActionLabel:
        (json['customAction'] as Map?)?['label'] as String? ?? '',
    customActionHint:
        (json['customAction'] as Map?)?['description'] as String? ?? '',
    entryLabel: json['entryName'] as String? ?? '',
    available: json['available'] == true,
    pagedSearch: json['search'] == true,
    searchCategories: List.unmodifiable([
      for (final raw in json['searchCategories'] as List? ?? const [])
        if (raw is Map)
          CatalogCategory.fromJson(Map<String, dynamic>.from(raw)),
    ].where((item) => item.id.isNotEmpty && item.name.isNotEmpty)),
    searchSuggestions: json['suggestions'] == true,
    recommends: json['recommendations'] == true,
    danmaku: json['danmaku'] == true,
    comments: json['comments'] == true,
    live: json['live'] == true,
    imageTransform: json['imageTransform'] == true,
    siteRotation: json['siteRotation'] == true,
    devices: json['devices'] == true,
    account: json['account'] == true,
    metadata: json['metadata'] == true,
    seasons: json['seasons'] == true,
    adult: json['adult'] == true,
    vipPrompt: json['vipPrompt'] != false,
    hosts: List.unmodifiable([
      for (final raw in json['hosts'] as List? ?? const [])
        if (raw is String && raw.isNotEmpty) raw,
    ]),
    baseUrl: json['baseUrl'] as String? ?? '',
  );
  final String id;
  final String name;
  final String description;
  final String group;
  final String groupLabel;

  /// 模块声明了 customAction 时非空，长按菜单会出现这个入口。
  final String customActionLabel;
  final String customActionHint;
  bool get hasCustomAction => customActionLabel.isNotEmpty;
  final String entryLabel;
  final bool available;
  final bool pagedSearch;
  final List<CatalogCategory> searchCategories;
  final bool searchSuggestions;
  final bool recommends;
  final bool danmaku;
  final bool comments;
  final bool live;
  final bool imageTransform;
  final bool siteRotation;
  final bool devices;
  final bool account;
  final bool metadata;
  final bool seasons;
  final bool adult;
  final bool vipPrompt;
  final List<String> hosts;
  final String baseUrl;

  /// 链接主机是否落在模块声明的站点标识内（支持 `*.example.com` 通配）。
  bool matchesHost(String host) {
    final target = host.toLowerCase().trim();
    if (target.isEmpty) return false;
    bool hit(String pattern) {
      final value = pattern.toLowerCase().trim();
      if (value.isEmpty) return false;
      if (value.startsWith('*.')) {
        final base = value.substring(2);
        return target == base || target.endsWith('.$base');
      }
      return target == value;
    }

    if (hosts.any(hit)) return true;
    final base = Uri.tryParse(baseUrl)?.host ?? '';
    return base.isNotEmpty && hit(base);
  }

  /// 只按入口主机判断链接归属，忽略模块作为网络白名单声明的通配域。
  bool matchesEntryHost(String host) {
    final target = host.toLowerCase().trim();
    if (target.isEmpty) return false;
    bool hit(String pattern) {
      final value = pattern.toLowerCase().trim();
      if (value.isEmpty || value.startsWith('*.')) return false;
      return target == value;
    }

    if (hosts.any(hit)) return true;
    final base = Uri.tryParse(baseUrl)?.host ?? '';
    return base.isNotEmpty && hit(base);
  }
  bool get liveOnly => group.trim().toLowerCase() == 'live';
  bool get onlineSearch => pagedSearch;
  String get groupId => group.isEmpty ? id : group;
  String get groupName => groupLabel.isEmpty ? name : groupLabel;
  String get entryName => entryLabel.isEmpty ? name : entryLabel;

  static List<SourceSite> _installed = const [];
  static List<String> _order = const [];
  static List<SourceSite> _all = const [];
  static List<SourceSite> _available = const [];

  static void install(Iterable<SourceSite> sites) {
    _installed = List.unmodifiable(sites.where((site) => site.id.isNotEmpty));
    _arrange();
  }

  static void arrange(Iterable<String> order) {
    _order = List.unmodifiable(order);
    _arrange();
  }

  static void _arrange() {
    int rank(SourceSite site) {
      final index = _order.indexOf(site.id);
      return index < 0 ? _order.length + _installed.indexOf(site) : index;
    }

    _all = List.unmodifiable(
      [..._installed]..sort((a, b) => rank(a).compareTo(rank(b))),
    );
    _available = List.unmodifiable(_all.where((site) => site.available));
  }

  static List<SourceSite> get allValues => _all;
  static List<SourceSite> get values => _available;
  static bool isAvailable(String id) =>
      id == linkSourceId || _available.any((site) => site.id == id);
  static bool isKnown(String id) =>
      id == linkSourceId || _all.any((site) => site.id == id);
  static bool isAdult(String id) =>
      _all.any((site) => site.id == id && site.adult);
  static SourceSite byId(String id) {
    if (id == linkSourceId) {
      return SourceSite(linkSourceId, tr('链接'), '', available: true);
    }
    return _all.firstWhere(
      (site) => site.id == id,
      orElse: () => SourceSite(id, id, '', available: false),
    );
  }
}

class SourceGroup {
  const SourceGroup(this.id, this.name, this.sources);
  final String id;
  final String name;
  final List<SourceSite> sources;

  static List<SourceGroup> fromSources(Iterable<SourceSite> sources) {
    final groups = <String, List<SourceSite>>{};
    for (final source in sources) {
      (groups[source.groupId] ??= []).add(source);
    }
    return [
      for (final group in groups.entries)
        SourceGroup(group.key, group.value.first.groupName, group.value),
    ];
  }
}

class CatalogCategory {
  const CatalogCategory(
    this.id,
    this.name, {
    this.local = false,
    this.group = '',
    this.parent = '',
    this.numberedPagination = false,
  });
  static const all = CatalogCategory('', '全部');
  final String id;
  final String name;
  final bool local;
  final String group;
  final String parent;
  final bool numberedPagination;

  String get label => switch ((id, name)) {
    ('', '全部') => tr('全部'),
    ('app:recommend', '推荐') => tr('推荐'),
    ('local:未分类', '未分类') => tr('未分类'),
    ('short_play', '短剧') => tr('短剧'),
    ('listen', '听书') => tr('听书'),
    ('novel', '小说') => tr('小说'),
    _ => name,
  };
  factory CatalogCategory.fromJson(Map<String, dynamic> json) =>
      CatalogCategory(
        json['id'] as String? ?? '',
        json['name'] as String? ?? '全部',
        group: (json['group'] as String?)?.trim() ?? '',
        parent: (json['parent'] as String?)?.trim() ?? '',
        numberedPagination: json['numberedPagination'] == true,
      );
}

int intValue(Object? value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

String stringValue(Object? value) => value?.toString() ?? '';

class Drama {
  const Drama({
    required this.id,
    required this.source,
    required this.title,
    this.sourceId = '',
    this.description = '',
    this.cover = '',
    this.episodes = 0,
    this.category = '',
    this.subtitle = '',
    bool? vip,
    this.heat = '',
    this.views = '',
    this.onlineDate = '',
    this.score = '',
    this.tags = const [],
    this.releaseStatus = '',
    this.badge = '',
  }) : vipStatus = vip;
  final String id;
  final String source;
  final String sourceId;
  final String title;
  final String description;
  final String cover;
  final int episodes;
  final String category;
  final String subtitle;
  final bool? vipStatus;
  bool get vip => vipStatus == true;
  final String heat;
  final String views;
  final String onlineDate;
  final String score;
  final List<String> tags;
  final String releaseStatus;
  final String badge;
  String get subtitleLabel => subtitle.isNotEmpty
      ? subtitle
      : category.isEmpty
      ? '未分类'
      : category;

  String get releaseLabel => switch (releaseStatus) {
    'finished' || 'completed' => tr('已完结'),
    'ongoing' => tr('连载中'),
    _ => tr('状态未知'),
  };

  factory Drama.fromJson(Map<String, dynamic> json) => Drama(
    id: json['id'] as String? ?? '',
    source: json['source'] as String? ?? 'hongguo',
    sourceId: json['sourceId'] as String? ?? '',
    title: json['title'] as String? ?? '短剧',
    description: json['description'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    episodes: intValue(json['episodes']),
    category: json['category'] as String? ?? '',
    subtitle: json['subtitle'] as String? ?? '',
    vip: json['vip'] == true
        ? true
        : json['vip'] == false &&
              (json['source'] != 'huangdou' ||
                  intValue(json['metadataSchema']) >= 1)
        ? false
        : null,
    heat: json['heat']?.toString() ?? '',
    views: json['views']?.toString() ?? '',
    onlineDate: json['onlineDate'] as String? ?? '',
    score: json['score'] as String? ?? '',
    tags: (json['tags'] as List? ?? const []).whereType<String>().toList(),
    releaseStatus: json['releaseStatus'] as String? ?? '',
    badge: json['badge'] as String? ?? '',
  );
  Map<String, dynamic> toJson() => {
    'metadataSchema': 1,
    'id': id,
    'source': source,
    'sourceId': sourceId,
    'title': title,
    'description': description,
    'cover': cover,
    'episodes': episodes,
    'category': category,
    'subtitle': subtitle,
    'vip': vipStatus,
    'heat': heat,
    'views': views,
    'onlineDate': onlineDate,
    'score': score,
    'tags': tags,
    'releaseStatus': releaseStatus,
    'badge': badge,
  };

  bool _sameSnapshot(Drama other) =>
      identical(this, other) ||
      id == other.id &&
          source == other.source &&
          sourceId == other.sourceId &&
          title == other.title &&
          description == other.description &&
          cover == other.cover &&
          episodes == other.episodes &&
          category == other.category &&
          subtitle == other.subtitle &&
          vipStatus == other.vipStatus &&
          heat == other.heat &&
          views == other.views &&
          onlineDate == other.onlineDate &&
          score == other.score &&
          releaseStatus == other.releaseStatus &&
          badge == other.badge &&
          listEquals(tags, other.tags);

  Drama merge(Drama fresh, {bool preserveCover = false}) {
    if (id != fresh.id) return fresh;
    const genericCategories = {
      '短剧',
      '真人剧',
      '漫剧',
      'AI剧',
      'AI 剧',
      'AI短剧',
      'AI 短剧',
      'AI漫剧',
      'AI 漫剧',
    };
    return Drama(
      id: id,
      source: fresh.source.isEmpty ? source : fresh.source,
      sourceId: fresh.sourceId.isEmpty ? sourceId : fresh.sourceId,
      title: fresh.title.isEmpty || fresh.title == '短剧' ? title : fresh.title,
      description: fresh.description.isEmpty ? description : fresh.description,
      cover: _mergeCover(cover, fresh.cover, preserveCover: preserveCover),
      episodes: fresh.episodes > 0 ? fresh.episodes : episodes,
      category:
          fresh.category.isEmpty ||
              genericCategories.contains(fresh.category) &&
                  category.isNotEmpty &&
                  !genericCategories.contains(category)
          ? category
          : fresh.category,
      subtitle: fresh.subtitle.isEmpty ? subtitle : fresh.subtitle,
      vip: fresh.vipStatus ?? vipStatus,
      heat: fresh.heat.isEmpty ? heat : fresh.heat,
      views: fresh.views.isEmpty ? views : fresh.views,
      onlineDate: fresh.onlineDate.isEmpty ? onlineDate : fresh.onlineDate,
      score: fresh.score.isEmpty ? score : fresh.score,
      tags: fresh.tags.isEmpty ? tags : fresh.tags,
      releaseStatus:
          fresh.releaseStatus.isEmpty || fresh.releaseStatus == 'unknown'
          ? releaseStatus
          : fresh.releaseStatus,
      badge: fresh.badge.isEmpty ? badge : fresh.badge,
    );
  }
}

final _coverHeaderSuffix = RegExp(
  r'@(Referer|User-Agent|Cookie|Origin)=',
  caseSensitive: false,
);

String _coverAddress(String value) {
  final suffix = _coverHeaderSuffix.firstMatch(value);
  return suffix == null ? value : value.substring(0, suffix.start);
}

String _mergeCover(
  String current,
  String fresh, {
  required bool preserveCover,
}) {
  final freshAddress = _coverAddress(fresh);
  if (freshAddress != fresh &&
      (!preserveCover || freshAddress == _coverAddress(current))) {
    return fresh;
  }
  if (fresh.isEmpty ||
      _sameImage(current, fresh) ||
      preserveCover &&
          (_isPosterCandidate(current) || !_isPosterCandidate(fresh))) {
    return current;
  }
  return fresh;
}

bool _isPosterCandidate(String value) {
  final uri = Uri.tryParse(_coverAddress(value).trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.path.toLowerCase().contains('cover-placeholder');
}

bool _sameImage(String a, String b) {
  if (a.isEmpty) return false;
  final left = Uri.tryParse(_coverAddress(a));
  final right = Uri.tryParse(_coverAddress(b));
  return left != null &&
      right != null &&
      left.hasAuthority &&
      left.host == right.host &&
      left.path == right.path;
}

class Episode {
  Episode(this.raw, int fallback)
    : id = raw['id'] as String? ?? '',
      title = raw['title'] as String? ?? tr('第{0}集', [fallback]),
      number = intValue(raw['currentEpisode']) > 0
          ? intValue(raw['currentEpisode'])
          : fallback,
      vip = raw['vip'] == true,
      vertical = raw['vertical'] as bool?,
      audio = raw['mediaType'] == 'audio';
  final Map<String, dynamic> raw;
  final String id;
  final String title;
  final int number;
  final bool vip;
  final bool? vertical;
  final bool audio;

  static final _numbered = RegExp(
    r'^(第|ep\.?|e)?\s*(\d+|[零〇一二两三四五六七八九十百千]+)\s*[集章话話回期节節]?$',
    caseSensitive: false,
  );

  bool get named {
    final text = title.trim();
    return text.isNotEmpty && !_numbered.hasMatch(text);
  }

  /// 分集标题。带线路的标题形如「线路名 · 第01集」，展示时只留分隔符之后的部分。
  String get label {
    if (!named) return tr('第 {0} 集', [number]);
    final raw = title.trim();
    final sep = raw.indexOf(' · ');
    return sep > 0 ? raw.substring(sep + 3).trim() : raw;
  }
}

bool episodesNamed(List<Episode> episodes) =>
    episodes.where((episode) => episode.named).length * 2 > episodes.length;

class DramaDetail {
  DramaDetail(
    this.drama,
    this.episodes, {
    this.warning = '',
    this.seasons = const [],
  });
  final Drama drama;
  final List<Episode> episodes;
  final String warning;
  final List<DramaSeason> seasons;

  DramaSeason? get nextSeason {
    final index = seasons.indexWhere((season) => season.drama.id == drama.id);
    return index < 0 || index + 1 >= seasons.length ? null : seasons[index + 1];
  }

  factory DramaDetail.fromJson(Map<String, dynamic> json) {
    final rows = json['chapters'] as List? ?? const [];
    return DramaDetail(
      Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
      [
        for (var i = 0; i < rows.length; i++)
          Episode(Map<String, dynamic>.from(rows[i] as Map), i + 1),
      ],
      warning: json['warning'] as String? ?? '',
    );
  }
}

class DramaSeason {
  const DramaSeason({required this.number, required this.drama});
  final int number;
  final Drama drama;

  String get label => tr('第{0}季', [number]);

  bool get upcoming {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return drama.episodes == 0;
    final now = DateTime.now();
    return date.isAfter(DateTime(now.year, now.month, now.day));
  }

  String? get onlineLabel {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    final day = '${two(date.month)}-${two(date.day)}';
    return upcoming ? tr('{0} 待上线', [day]) : tr('{0} 上线', [day]);
  }

  factory DramaSeason.fromJson(Map<String, dynamic> json) => DramaSeason(
    number: json['number'] as int? ?? 0,
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
  );
}

class CatalogPagination {
  const CatalogPagination({required this.page, this.totalPages});

  final int page;
  final int? totalPages;

  static CatalogPagination? fromJson(Object? json) {
    if (json is! Map) return null;
    final page = json['page'];
    if (page is! int || page < 1) return null;
    final totalPages = json['totalPages'];
    return CatalogPagination(
      page: page,
      totalPages: totalPages is int && totalPages >= page ? totalPages : null,
    );
  }
}

class CatalogPage {
  CatalogPage(
    this.items, {
    this.cumulative = false,
    this.hasMore = false,
    this.warning = '',
    this.page = 1,
    this.fresh = false,
    this.pagination,
  });
  final List<Drama> items;
  final bool cumulative;
  final bool hasMore;
  final String warning;
  final int page;
  final bool fresh;
  final CatalogPagination? pagination;
  factory CatalogPage.fromJson(Map<String, dynamic> json) => CatalogPage(
    [
      for (final row in json['items'] as List? ?? const [])
        Drama.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
    hasMore: json['hasMore'] == true,
    warning: json['warning'] as String? ?? '',
    page: intValue(json['page']) > 0 ? intValue(json['page']) : 1,
    fresh: json['fresh'] == true,
    pagination: CatalogPagination.fromJson(json['pagination']),
  );
}

class PlaybackPlan {
  const PlaybackPlan({
    required this.url,
    this.decryptedUrl = '',
    this.headers = const {},
    this.decryptionKey = '',
    this.quality = 0,
    this.qualities = const [],
    this.session = '',
    this.danmakuId = '',
    this.danmakuLocal = false,
    this.prefetchedBytes = 0,
    this.expiresAt = 0,
    this.routeIndex = 0,
    this.routeCount = 1,
    this.local = false,
  });
  final String url;
  final String decryptedUrl;
  final Map<String, String> headers;
  final String decryptionKey;
  final int quality;
  final List<int> qualities;
  final String session;
  final String danmakuId;
  final bool danmakuLocal;
  final int prefetchedBytes;
  final int expiresAt;
  final int routeIndex;
  final int routeCount;
  final bool local;
  bool get hasAlternative => session.isNotEmpty && routeIndex + 1 < routeCount;
  String get decryptedOrRawUrl => decryptedUrl.isNotEmpty ? decryptedUrl : url;
  factory PlaybackPlan.fromJson(Map<String, dynamic> json) => PlaybackPlan(
    url: json['url'] as String? ?? '',
    decryptedUrl: json['decryptedUrl'] as String? ?? '',
    local: json['local'] == true,
    headers: (json['headers'] as Map? ?? {}).map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    ),
    decryptionKey: json['decryptionKey'] as String? ?? '',
    quality: intValue(json['quality']),
    qualities: (json['qualities'] as List? ?? []).map(intValue).toSet().toList()
      ..sort((a, b) => b.compareTo(a)),
    session: json['session'] as String? ?? '',
    danmakuId: json['danmakuId'] as String? ?? '',
    danmakuLocal: json['danmakuLocal'] == true,
    prefetchedBytes: intValue(json['prefetchedBytes']),
    expiresAt: intValue(json['expiresAt']),
    routeIndex: intValue(json['routeIndex']),
    routeCount: intValue(json['routeCount']) > 0
        ? intValue(json['routeCount'])
        : 1,
  );
}

class WatchEntry {
  WatchEntry({
    required this.drama,
    required this.episode,
    required this.position,
    required this.duration,
    required this.updatedAt,
    this.singleEpisode,
  });
  final Drama drama;
  final int episode;
  final double position;
  final double duration;
  final DateTime updatedAt;
  final bool? singleEpisode;
  bool get finished => duration > 1 && position >= duration - 1;
  Map<String, dynamic> toJson() => {
    'drama': drama.toJson(),
    'episode': episode,
    'position': position,
    'duration': duration,
    'updatedAt': updatedAt.toIso8601String(),
    if (singleEpisode != null) 'singleEpisode': singleEpisode,
  };
  factory WatchEntry.fromJson(Map<String, dynamic> json) => WatchEntry(
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
    episode: intValue(json['episode']),
    position: (json['position'] as num?)?.toDouble() ?? 0,
    duration: (json['duration'] as num?)?.toDouble() ?? 0,
    updatedAt:
        DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime(2000),
    singleEpisode: json['singleEpisode'] as bool?,
  );
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.drama,
    required this.episode,
    required this.state,
    this.bytes = 0,
    this.total = 0,
    this.progress = 0,
    this.quality = 0,
    this.actualQuality = 0,
    this.error = '',
    this.created = 0,
    this.revision = 0,
    this.archived = false,
    this.durationMs = 0,
    this.danmakuCached = false,
    this.danmakuCount = 0,
    this.canRestart = false,
  });
  final int created;
  final int revision;
  final bool archived;
  final int durationMs;
  final bool danmakuCached;
  final int danmakuCount;
  final bool canRestart;
  final String id;
  final Drama drama;
  final Episode episode;
  final String state;
  final int bytes;
  final int total;
  final double progress;
  final int quality;
  final int actualQuality;
  final String error;
  bool get completed => state == 'completed';
  bool get active => state == 'queued' || state == 'downloading';
  bool get resumable => state == 'paused' || state == 'failed';
  bool get converting => state == 'converting';

  bool sameSnapshot(DownloadJob other) =>
      identical(this, other) ||
      id == other.id &&
          state == other.state &&
          progress == other.progress &&
          bytes == other.bytes &&
          total == other.total &&
          quality == other.quality &&
          actualQuality == other.actualQuality &&
          error == other.error &&
          created == other.created &&
          revision == other.revision &&
          archived == other.archived &&
          durationMs == other.durationMs &&
          danmakuCached == other.danmakuCached &&
          danmakuCount == other.danmakuCount &&
          canRestart == other.canRestart &&
          drama._sameSnapshot(other.drama) &&
          episode.number == other.episode.number &&
          episode.title == other.episode.title &&
          mapEquals(episode.raw, other.episode.raw);

  String get stateLabel => switch (state) {
    'queued' => tr('等待下载'),
    'downloading' => tr('正在下载'),
    'converting' => tr('正在处理'),
    'paused' => tr('已暂停'),
    'failed' => tr('下载失败'),
    'completed' => tr('已下载'),
    'removing' => tr('正在取消'),
    _ => tr('等待更新'),
  };
  factory DownloadJob.fromJson(Map<String, dynamic> value) => DownloadJob(
    id: value['id'] as String? ?? '',
    drama: Drama.fromJson(Map<String, dynamic>.from(value['drama'] as Map)),
    episode: Episode(
      Map<String, dynamic>.from(value['chapter'] as Map),
      intValue(value['index']),
    ),
    state: value['state'] as String? ?? 'failed',
    bytes: intValue(value['bytes']),
    total: intValue(value['total']),
    progress: ((value['progress'] as num?)?.toDouble() ?? 0).clamp(0, 1),
    quality: intValue(value['quality']),
    actualQuality: intValue(value['actualQuality']),
    error: value['error'] as String? ?? '',
    created: intValue(value['created']),
    revision: intValue(value['revision']),
    archived: value['archived'] == true,
    durationMs: intValue(value['durationMs']),
    danmakuCached: value['danmakuCached'] == true,
    danmakuCount: intValue(value['danmakuCount']),
    canRestart: value['canRestart'] == true,
  );
}

typedef DownloadConversion = ({String input, String key, String output});
typedef CastDevice = ({String id, String name});
typedef CastStatus = ({String state, double position, double duration});

List<Map<String, dynamic>> readJsonList(String? value) {
  try {
    return (jsonDecode(value ?? '[]') as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  } catch (_) {
    return [];
  }
}

class CatalogFilter {
  const CatalogFilter(this.key, this.name, this.values);
  final String key;
  final String name;
  final List<CatalogFilterValue> values;
  factory CatalogFilter.fromJson(Map<String, dynamic> json) => CatalogFilter(
    json['key'] as String? ?? '',
    json['name'] as String? ?? '',
    [
      for (final row in json['values'] as List? ?? const [])
        CatalogFilterValue.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
  );
}

class CatalogFilterValue {
  const CatalogFilterValue(this.name, this.value);
  final String name;
  final String value;
  factory CatalogFilterValue.fromJson(Map<String, dynamic> json) =>
      CatalogFilterValue(
        json['name'] as String? ?? '',
        json['value'] as String? ?? '',
      );
}

class DramaComment {
  const DramaComment({
    required this.id,
    required this.user,
    required this.timeMs,
    required this.text,
  });
  final String id;
  final String user;
  final int timeMs;
  final String text;

  factory DramaComment.fromJson(Map<String, dynamic> json) {
    final id = json['id'], user = json['user'], time = json['timeMs'];
    return DramaComment(
      id: id is String ? id : '',
      user: user is String ? user : '',
      timeMs: time is int && time > 0 ? time : 0,
      text: json['text'] is String ? json['text'] as String : '',
    );
  }
}

class CommentPage {
  const CommentPage({
    required this.items,
    required this.hasMore,
    this.nextCursor = '',
    this.total = 0,
  });
  final List<DramaComment> items;
  final bool hasMore;
  final String nextCursor;
  final int total;

  factory CommentPage.fromJson(Map<String, dynamic> json) => CommentPage(
    items: [
      for (final row in json['items'] as List? ?? const [])
        if (row is Map) DramaComment.fromJson(Map<String, dynamic>.from(row)),
    ],
    hasMore: json['hasMore'] == true,
    nextCursor: json['nextCursor'] as String? ?? '',
    total: (json['total'] as num?)?.toInt() ?? 0,
  );
}

class LinkMediaInfo {
  const LinkMediaInfo({
    required this.url,
    this.title = '',
    this.fileName = '',
    this.ext = '',
    this.kind = '',
    this.referer = '',
    this.userAgent = '',
    this.page = '',
    this.size = 0,
    this.live = false,
  });
  final String url;
  final String title;
  final String fileName;
  final String ext;
  final String kind;
  final String referer;
  final String userAgent;
  final String page;
  final int size;
  final bool live;
  String get downloadDramaId {
    final digest = sha256.convert(utf8.encode(url.trim())).toString();
    return '$linkSourceId:${digest.substring(0, 32)}';
  }
  bool get isHls => kind == 'hls' || ext == 'm3u8';
  bool get isAudio => const {
    'mp3',
    'm4a',
    'aac',
    'flac',
    'wav',
    'opus',
    'ogg',
  }.contains(ext.toLowerCase());
  String get kindLabel => tr(isAudio ? '音频文件' : isHls ? 'HLS 流' : '媒体文件');
  factory LinkMediaInfo.fromJson(Map<String, dynamic> json) => LinkMediaInfo(
    url: json['url'] as String? ?? '',
    title: json['title'] as String? ?? '',
    fileName: json['fileName'] as String? ?? '',
    ext: json['ext'] as String? ?? '',
    kind: json['kind'] as String? ?? '',
    referer: json['referer'] as String? ?? '',
    userAgent: json['userAgent'] as String? ?? '',
    page: json['page'] as String? ?? '',
    size: intValue(json['size']),
    live: json['live'] == true,
  );
}

class LiveCategory {
  const LiveCategory({
    required this.id,
    required this.name,
    this.icon = '',
    this.children = const [],
  });
  final String id;
  final String name;
  final String icon;
  final List<LiveCategory> children;

  factory LiveCategory.fromJson(Map<String, dynamic> json) => LiveCategory(
    id: stringValue(json['id']),
    name: stringValue(json['name']),
    icon: stringValue(json['icon']),
    children: [
      for (final row
          in (json['children'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        LiveCategory.fromJson(row),
    ],
  );
}

class LiveRoom {
  const LiveRoom({
    required this.id,
    required this.name,
    this.logo = '',
    this.cover = '',
    this.nick = '',
    this.avatar = '',
    this.watching = 0,
    this.popularity = 0,
    this.area = '',
    this.liveStatus,
    this.shareUrl = '',
  });
  final String id;
  final String name;
  final String logo;
  final String cover;
  final String nick;
  final String avatar;
  final int watching;
  final int popularity;
  final String area;
  final bool? liveStatus;
  final String shareUrl;

  String get image => cover.isNotEmpty
      ? cover
      : logo.isNotEmpty
      ? logo
      : avatar;

  factory LiveRoom.fromJson(Map<String, dynamic> json) => LiveRoom(
    id: stringValue(json['id']),
    name: stringValue(json['name']),
    logo: stringValue(json['logo']),
    cover: stringValue(json['cover']),
    nick: stringValue(json['nick']),
    avatar: stringValue(json['avatar']),
    watching: intValue(json['watching']),
    popularity: intValue(json['popularity']),
    area: stringValue(json['area']),
    liveStatus: json['liveStatus'] as bool?,
    shareUrl: stringValue(json['shareUrl']),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (logo.isNotEmpty) 'logo': logo,
    if (cover.isNotEmpty) 'cover': cover,
    if (nick.isNotEmpty) 'nick': nick,
    if (avatar.isNotEmpty) 'avatar': avatar,
    if (watching > 0) 'watching': watching,
    if (popularity > 0) 'popularity': popularity,
    if (area.isNotEmpty) 'area': area,
    if (liveStatus != null) 'liveStatus': liveStatus,
    if (shareUrl.isNotEmpty) 'shareUrl': shareUrl,
  };
}

class LiveDirectoryPage {
  const LiveDirectoryPage({
    this.rooms = const [],
    this.hasMore = false,
    this.nextCursor = '',
    this.supported = true,
  });

  final List<LiveRoom> rooms;
  final bool hasMore;
  final String nextCursor;
  final bool supported;

  factory LiveDirectoryPage.fromJson(Map<String, dynamic> json) =>
      LiveDirectoryPage(
        rooms: [
          for (final row
              in (json['rooms'] as List? ?? const [])
                  .whereType<Map<String, dynamic>>())
            LiveRoom.fromJson(row),
          for (final row
              in (json['anchors'] as List? ?? const [])
                  .whereType<Map<String, dynamic>>())
            if (stringValue(row['roomId']).isNotEmpty)
              LiveRoom(
                id: stringValue(row['roomId']),
                name: stringValue(row['name']),
                avatar: stringValue(row['avatar']),
              ),
        ],
        hasMore: json['hasMore'] == true,
        nextCursor: stringValue(json['nextCursor']),
        supported: json['supported'] != false,
      );
}

typedef LiveQuality = ({String id, String label, int rank});

typedef LiveSuperChat = ({String id, String user, String text, String amount});

class LiveChat {
  const LiveChat(this.url, this.subscribe, {this.protocol = 'json'});
  final String protocol;
  final String url;
  final String subscribe;
}

class LiveMedia {
  const LiveMedia({
    required this.url,
    this.headers = const {},
    this.quality = 0,
    this.qualityLabel = '',
    this.audioOnly = false,
    this.variants = const [],
    this.chat,
  });
  final String url;
  final Map<String, String> headers;
  final int quality;
  final String qualityLabel;
  final bool audioOnly;
  final List<LiveMedia> variants;

  bool get likelyAudioOnly {
    if (audioOnly) return true;
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.contains('/audio/') ||
        path.contains('_audio') ||
        path.endsWith('.aac') ||
        path.endsWith('.mp3');
  }

  final LiveChat? chat;

  factory LiveMedia.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{
      if (json['referer'] case final String referer when referer.isNotEmpty)
        'Referer': referer,
      if (json['userAgent'] case final String agent when agent.isNotEmpty)
        'User-Agent': agent,
    };
    if (json['headers'] case final Map fields) {
      for (final entry in fields.entries) {
        if (entry.key case final String name when name.isNotEmpty) {
          if (entry.value case final String value when value.isNotEmpty) {
            headers.removeWhere(
              (key, _) => key.toLowerCase() == name.toLowerCase(),
            );
            headers[name] = value;
          }
        }
      }
    }
    LiveChat? chat;
    if (json['chat'] case {'url': final String url}) {
      final uri = Uri.tryParse(url);
      final polling =
          (json['chat'] as Map)['protocol'] == 'kuaishou-feed' &&
          url == 'https://livev.m.chenzhongtech.com/wap/live/feed';
      if (uri != null &&
          (uri.scheme == 'wss' || polling) &&
          uri.host.isNotEmpty) {
        final subscribe = (json['chat'] as Map)['subscribe'];
        chat = LiveChat(
          url,
          subscribe is String ? subscribe : '',
          protocol: (json['chat'] as Map)['protocol'] as String? ?? 'json',
        );
      }
    }
    return LiveMedia(
      url: json['url'] as String? ?? '',
      headers: headers,
      quality: intValue(json['quality']),
      qualityLabel: stringValue(json['qualityLabel']),
      audioOnly: json['audioOnly'] == true,
      chat: chat,
      variants: [
        if (json['variants'] case final List variants)
          for (final variant in variants.whereType<Map<String, dynamic>>())
            LiveMedia.fromJson({
              ...variant,
              'headers': {
                ...headers,
                if (variant['referer'] case final String value)
                  'Referer': value,
                if (variant['userAgent'] case final String value)
                  'User-Agent': value,
                if (variant['headers'] case final Map fields) ...fields,
              },
            }),
      ],
    );
  }
}
