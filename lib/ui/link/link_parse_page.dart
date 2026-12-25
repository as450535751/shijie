import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/download_actions.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../shell/app_shell.dart';

class LinkParsePage extends StatefulWidget {
  const LinkParsePage({super.key, required this.store});

  final LocalStore store;

  @override
  State<LinkParsePage> createState() => _LinkParsePageState();
}

class _LinkParsePageState extends State<LinkParsePage> {
  static const _supportedSites = [
    'B 站',
    '抖音',
    '快手',
    '小红书',
    '西瓜视频',
    '皮皮虾',
    '视频号',
    '腾讯视频',
    'AcFun',
    '微博',
    '网易云',
    'QQ 音乐',
    '酷我',
    '酷狗',
    'X',
    'YouTube',
    'TikTok',
    'Instagram',
    'Facebook',
    'Reddit',
    'Vimeo',
    'Dailymotion',
    '直链',
  ];

  final _controller = TextEditingController();
  final _addedUrls = <String>{};
  List<_LinkGroup> _groups = const [];
  List<String> _inputs = const [];
  bool _busy = false;
  bool _batchAdding = false;
  int _done = 0;
  String? _adding;
  String? _opening;
  String? _error;
  String _probed = '';

  List<LinkMediaInfo> get _candidates => [
    for (final group in _groups) ...group.candidates,
  ];

  int get _pendingCount => [
    for (final group in _groups)
      for (final media in group.candidates)
        if (!media.live && !_addedUrls.contains(media.url)) media,
  ].length;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty) return;
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    setState(() {
      _error = null;
    });
  }

  void _clear() {
    if (_busy || _batchAdding) return;
    _controller.clear();
    setState(() {
      _groups = const [];
      _inputs = const [];
      _error = null;
      _probed = '';
      _done = 0;
      _addedUrls.clear();
      _adding = null;
    });
  }

  List<String> _extractLinks(String raw) {
    final links = <String>[];
    for (final match in RegExp(
      r'https?://[^\s"<>，。；！？、【】《》]+',
    ).allMatches(raw)) {
      final value = match.group(0)!.replaceAll(RegExp(r'[.,;:!?)\]}>]+$'), '');
      if (value.isNotEmpty && !links.contains(value)) links.add(value);
    }
    if (links.isEmpty && !raw.contains(' ')) links.add(raw);
    return links;
  }

  Future<void> _probe() async {
    final raw = _controller.text.trim();
    if (raw.isEmpty || _busy || _batchAdding) return;
    final inputs = _extractLinks(raw);
    if (inputs.isEmpty) {
      setState(() => _error = tr('没有识别到链接'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _probed = raw;
      _inputs = inputs;
      _groups = const [];
      _done = 0;
      _addedUrls.clear();
      _adding = null;
    });
    final repository = AppScope.of(context).repository;
    for (final input in inputs) {
      List<LinkMediaInfo> found = const [];
      String? error;
      try {
        found = await repository.probeLink(input);
        if (found.isEmpty) error = tr('没有找到可下载的媒体文件');
      } catch (failure) {
        error = failure.toString();
      }
      if (!mounted) return;
      setState(() {
        _groups = [..._groups, _LinkGroup(input, found, error)];
        _done = _groups.length;
      });
    }
    if (!mounted) return;
    setState(() => _busy = false);
  }

  Future<void> _addAll() async {
    if (_busy || _batchAdding || _adding != null) return;
    final pending = [
      for (final group in _groups)
        for (final media in group.candidates)
          if (!media.live && !_addedUrls.contains(media.url)) media,
    ];
    if (pending.isEmpty) return;
    final repository = AppScope.of(context).repository;
    setState(() {
      _batchAdding = true;
      _error = null;
    });
    var added = 0;
    var failed = 0;
    for (final media in pending) {
      try {
        if (await repository.startLinkDownload(media) > 0) {
          added++;
          _addedUrls.add(media.url);
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
      if (!mounted) return;
      setState(() {});
    }
    if (!mounted) return;
    setState(() => _batchAdding = false);
    showMessage(context, tr('批量下载：已加入 {0} 个，失败 {1} 个', [added, failed]));
  }

  Future<void> _add(LinkMediaInfo media) async {
    if (_busy ||
        _batchAdding ||
        _adding != null ||
        media.live ||
        _addedUrls.contains(media.url)) {
      return;
    }
    setState(() {
      _adding = media.url;
      _error = null;
    });
    try {
      final repository = AppScope.of(context).repository;
      final added = await repository.startLinkDownload(media);
      if (!mounted) return;
      if (added > 0) {
        setState(() => _addedUrls.add(media.url));
        showMessage(context, tr('已加入下载列表，可在「我的 › 下载」查看进度。'));
      } else {
        setState(() => _error = tr('这个链接已在下载列表中'));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _adding = null);
    }
  }

  Future<void> _play(LinkMediaInfo media) async {
    if (_busy || _batchAdding || _adding != null || _opening != null) return;
    final app = AppScope.of(context);
    final store = widget.store;
    final title = media.title.isEmpty ? tr('链接视频') : media.title;
    final id = 'link:direct-${media.url.hashCode}';
    final drama = Drama(
      id: id,
      source: linkSourceId,
      sourceId: id,
      title: title,
      episodes: 1,
    );
    final episode = Episode({
      'id': '$id:1',
      'title': title,
      'currentEpisode': 1,
    }, 1);
    final plan = PlaybackPlan(
      url: media.url,
      headers: {
        'User-Agent': media.userAgent.isEmpty ? linkUserAgent : media.userAgent,
        if (media.referer.isNotEmpty) 'Referer': media.referer,
      },
      routeCount: 1,
    );
    final handle = PlaybackHandle(
      repository: app.repository,
      store: store,
      detail: DramaDetail(drama, [episode]),
      index: 0,
      preopen: false,
      television: app.television,
      initialPlan: plan,
    );
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => PlaybackPage(store: store, handle: handle),
      ),
    );
  }

  String _hostOf(String address) {
    final uri = Uri.tryParse(address);
    return (uri?.host ?? '').toLowerCase();
  }

  String _inputURL() => _inputs.isNotEmpty ? _inputs.first : '';

  String _pageURL() {
    for (final media in _candidates) {
      if (media.page.isNotEmpty) return media.page;
    }
    if (_candidates.isNotEmpty) return _candidates.first.url;
    return _inputURL();
  }

  List<SourceSite> _matchedSources() {
    if (_inputs.length != 1) return const [];
    final host = _hostOf(_inputs.first);
    if (host.isEmpty) return const [];
    return [
      for (final site in SourceSite.values)
        if (!site.live &&
            site.matchesEntryHost(host) &&
            widget.store.allowsSource(site.id))
          site,
    ];
  }

  static const _moduleIDReserved = {
    'index.php', 'vod', 'voddetail', 'vodplay', 'vodtype', 'vodsearch', 'detail',
    'play', 'video', 'videos', 'v', 'p', 'd', 's', 'html', 'htm', 'php', 'watch',
    'view_video', 'view', 'post', 'article', 'movie', 'anime', 'archives', 'show',
    'list', 'search', 'page', 'id', 'ids', 'sid', 'nid', 'type', 'cn', 'zh', 'en',
    'enter', 'theme', 'category', 'categories', 'genres', 'genre', 'tags',
    'artists', 'new-releases', 'player', 'index', 'api', 'info', 'xiangqing',
    'vos', 'bangumi', 'content', 'ep', 'episode', 'short-drama', 'live', 'web',
    'pages', 'finder-preview', 'sph', 'share', 'download', 'mobile', 'm',
  };

  List<String> _moduleIDCandidates(String address) {
    final ids = <String>[];
    void add(String? value) {
      final text = value?.trim() ?? '';
      if (text.isEmpty || text.length > 64) return;
      if (_moduleIDReserved.contains(text.toLowerCase())) return;
      if (ids.contains(text)) return;
      ids.add(text);
    }

    final uri = Uri.tryParse(address);
    if (uri == null) return ids;
    final target = uri.path + (uri.fragment.isEmpty ? '' : '#${uri.fragment}');

    final pair = RegExp(
      r'/detail/([a-z0-9]+)/([a-z0-9]+)\.html',
      caseSensitive: false,
    ).firstMatch(target);
    if (pair != null &&
        !_moduleIDReserved.contains(pair.group(1)!.toLowerCase())) {
      add('${pair.group(1)}|${pair.group(2)}');
    }

    final content = RegExp(
      r'/zh/([A-Za-z0-9-]+_content)/(\d+)/([^/]+)\.html',
      caseSensitive: false,
    ).firstMatch(target);
    if (content != null) {
      add('${content.group(1)}|${content.group(2)}|${content.group(3)}');
    }

    for (final pattern in [
      RegExp(r'/vod/(?:detail|play)/id/(\d+)', caseSensitive: false),
      RegExp(r'/vod(?:detail|play)/(\d+)', caseSensitive: false),
      RegExp(r'/v/(\d+)\.html', caseSensitive: false),
      RegExp(r'/detail/(\d+)', caseSensitive: false),
      RegExp(r'/(?:play|p)/(\d+)-\d+-\d+', caseSensitive: false),
      RegExp(r'/d-(\d+)\.html', caseSensitive: false),
      RegExp(r'/content/(\d+)', caseSensitive: false),
      RegExp(r'/bangumi/play/ep(\d+)', caseSensitive: false),
      RegExp(r'/video/(?:[a-z]+/)?(\d+)', caseSensitive: false),
      RegExp(r'/videos/([0-9A-Za-z_-]{2,64})', caseSensitive: false),
      RegExp(r'/archives/(\d+)', caseSensitive: false),
      RegExp(r'/anime/([0-9A-Za-z_-]{2,64})', caseSensitive: false),
      RegExp(r'/vos/(\d+)', caseSensitive: false),
      RegExp(r'/xiangqing/(\d+)', caseSensitive: false),
      RegExp(r'/(\d+)-\d+-\d+\.html', caseSensitive: false),
    ]) {
      add(pattern.firstMatch(target)?.group(1));
    }

    final query = uri.queryParameters;
    final source = query['source'];
    final queryID = query['id'];
    if (source != null && queryID != null) add('$source|$queryID');
    final aid = query['aid'];
    final idsParam = query['ids'];
    if (aid != null && idsParam != null) {
      add('$aid:$idsParam:${query['t'] ?? '0'}');
    }
    final channel = query['u'];
    final key = query['k'];
    if (channel != null && key != null) add('$channel|$key');
    for (final name in [
      'id',
      'vid',
      'video_id',
      'videoId',
      'uid',
      'series_id',
      'seriesId',
      'short_id',
      'shortId',
      'code',
      'play_id',
      'viewkey',
      'v',
    ]) {
      final value = query[name];
      if (value != null && RegExp(r'^[0-9A-Za-z_-]{1,64}$').hasMatch(value)) {
        add(value);
      }
    }

    final bvid = RegExp(r'BV[0-9A-Za-z]{10}').firstMatch(address);
    if (bvid != null) add(bvid.group(0));

    if (ids.isEmpty) {
      for (final segment in uri.pathSegments) {
        final value = _stripPageExtension(segment);
        if (value.length < 2 || value.length > 64) continue;
        if (RegExp(r'^\d{2,}$').hasMatch(value)) {
          add(value);
          continue;
        }
        final prefixed = RegExp(r'^[A-Za-z]-(\d{2,})$').firstMatch(value);
        if (prefixed != null) {
          add(prefixed.group(1));
          continue;
        }
        if (RegExp(r'^(?=.*\d)[0-9A-Za-z_-]{3,}$').hasMatch(value)) add(value);
      }
    }
    return ids.take(6).toList();
  }

  String _stripPageExtension(String segment) =>
      segment.replaceAll(RegExp(r'\.(html?|php)$', caseSensitive: false), '');

  List<String> _moduleSearchQueries(String title) {
    final queries = <String>[];
    void add(String value) {
      final text = value.trim();
      if (text.isNotEmpty && !queries.contains(text)) queries.add(text);
    }

    add(title);
    var cleaned = title.replaceAll(RegExp('[《》「」]'), '');
    for (final separator in [' - ', '｜', '|', '_', '-']) {
      final index = cleaned.indexOf(separator);
      if (index > 0) {
        cleaned = cleaned.substring(0, index);
        break;
      }
    }
    add(cleaned);
    add(cleaned.replaceAll(RegExp(r'第\s*\d+\s*[集期话]'), ''));
    return queries;
  }

  Future<void> _openModuleDetail(SourceSite site) async {
    if (_opening != null || _busy || _batchAdding) return;
    final repository = AppScope.of(context).repository;
    final store = widget.store;
    final input = _inputURL();
    final page = input.isNotEmpty ? input : _pageURL();
    final title = _candidates.isNotEmpty ? _candidates.first.title : '';
    setState(() {
      _opening = site.id;
      _error = null;
    });
    try {
      for (final id in _moduleIDCandidates(page)) {
        try {
          final detail = await repository.detail(
            Drama(id: '${site.id}:$id', source: site.id, title: title),
          );
          if (detail.episodes.isEmpty) continue;
          if (!mounted) return;
          await openPage<void>(
            context,
            (_) => DetailPage(
              store: store,
              drama: detail.drama,
              initialDetail: detail,
            ),
          );
          return;
        } catch (_) {}
      }
      for (final query in _moduleSearchQueries(title)) {
        try {
          final result = await repository.searchCatalogPage(
            site.id,
            query,
            1,
            Future<void>.value(),
          );
          if (result.items.isEmpty) continue;
          if (!mounted) return;
          await openPage<void>(
            context,
            (_) => DetailPage(store: store, drama: result.items.first),
          );
          return;
        } catch (_) {}
      }
      if (!mounted) return;
      setState(
        () => _error = tr(
          _candidates.isEmpty
              ? '该模块无法识别此链接，请稍后重试。'
              : '该模块无法识别此链接，请使用下方解析结果。',
        ),
      );
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  String _sourceLabel(LinkMediaInfo media, String input) {
    final host = _hostOf(
      input.isNotEmpty
          ? input
          : (media.page.isNotEmpty ? media.page : media.url),
    );
    if (host.contains('bilibili') || host.contains('b23.tv')) return tr('B 站');
    if (host.contains('douyin') || host.contains('iesdouyin')) return tr('抖音');
    if (host.contains('xiaohongshu') ||
        host.contains('xhslink') ||
        host.contains('rednote')) {
      return tr('小红书');
    }
    if (host.contains('qq.com') && host.contains('v.')) return tr('腾讯视频');
    if (host.contains('acfun')) return tr('AcFun');
    if (host.contains('weibo')) return tr('微博');
    if (host.contains('kuaishou') || host.contains('chenzhongtech')) {
      return tr('快手');
    }
    if (host.contains('ixigua')) return tr('西瓜视频');
    if (host.contains('pipix')) return tr('皮皮虾');
    if (host.contains('weixin.qq.com')) return tr('视频号');
    if (host.contains('music.163')) return tr('网易云');
    if (host.contains('y.qq.com')) return tr('QQ 音乐');
    if (host.contains('kuwo')) return tr('酷我');
    if (host.contains('kugou')) return tr('酷狗');
    if (host == 'x.com' ||
        host.endsWith('.x.com') ||
        host == 'twitter.com' ||
        host.endsWith('.twitter.com') ||
        host == 't.co') {
      return tr('X');
    }
    if (host == 'youtube.com' ||
        host.endsWith('.youtube.com') ||
        host == 'youtu.be') {
      return tr('YouTube');
    }
    if (host.contains('tiktok')) return tr('TikTok');
    if (host.contains('instagram') || host.contains('instagr.am')) {
      return tr('Instagram');
    }
    if (host.contains('facebook') ||
        host.contains('fb.watch') ||
        host.endsWith('fb.com')) {
      return tr('Facebook');
    }
    if (host == 'reddit.com' ||
        host.endsWith('.reddit.com') ||
        host == 'redd.it') {
      return tr('Reddit');
    }
    if (host.contains('vimeo')) return tr('Vimeo');
    if (host.contains('dailymotion') || host == 'dai.ly') {
      return tr('Dailymotion');
    }
    if (media.page.isNotEmpty && media.page != media.url) return tr('网页视频');
    return tr('直链');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final single = _inputs.length == 1;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr('解析'),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        centerTitle: false,
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
              children: [
                _hero(context, colors),
                const SizedBox(height: 16),
                _inputCard(context, colors),
                if (_error case final error?) ...[
                  const SizedBox(height: 12),
                  _errorCard(error, colors),
                ],
                if (single && _matchedSources().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _moduleCard(_matchedSources(), colors),
                ],
                if (_groups.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _resultHeader(colors),
                  const SizedBox(height: 10),
                  for (final group in _groups) ...[
                    _groupHeader(group, colors),
                    if (group.error case final error?) ...[
                      _errorCard(error, colors),
                      const SizedBox(height: 12),
                    ],
                    for (final media in group.candidates)
                      _candidateCard(media, group.input, colors),
                  ],
                ] else if (_probed.isEmpty && !_busy) ...[
                  const SizedBox(height: 20),
                  _tips(colors),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _hero(BuildContext context, ColorScheme colors) => Container(
    padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(26),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          colors.primaryContainer,
          Color.lerp(colors.primaryContainer, colors.secondaryContainer, .6)!,
          colors.secondaryContainer,
        ],
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: colors.surface.withValues(alpha: .62),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.travel_explore_rounded,
                size: 28,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr('链接解析'),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr('粘贴视频、音乐分享链接或直链，解析后可直接播放或下载。'),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: colors.onPrimaryContainer.withValues(alpha: .82),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            for (final site in _supportedSites)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.surface.withValues(alpha: .58),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  tr(site),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _inputCard(BuildContext context, ColorScheme colors) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: colors.outlineVariant.withValues(alpha: .55)),
    ),
    child: Column(
      children: [
        TextField(
          controller: _controller,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.search,
          minLines: 1,
          maxLines: 6,
          onSubmitted: (_) => _probe(),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: tr('粘贴一个或多个视频或音乐链接'),
            prefixIcon: const Icon(Icons.link_rounded),
            filled: true,
            fillColor: colors.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_controller.text.isNotEmpty)
                  IconButton(
                    tooltip: tr('清空'),
                    onPressed: _busy ? null : _clear,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                IconButton(
                  tooltip: tr('粘贴'),
                  onPressed: _busy ? null : _paste,
                  icon: const Icon(Icons.content_paste_rounded, size: 20),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: FilledButton.icon(
            onPressed: _busy ? null : _probe,
            icon: _busy
                ? const SizedBox.square(
                    dimension: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome_rounded, size: 19),
            label: Text(
              _busy
                  ? tr('解析中 {0}/{1}', [_done, _inputs.length])
                  : tr('开始解析'),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _errorCard(String error, ColorScheme colors) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: colors.errorContainer.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 20, color: colors.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            error,
            style: TextStyle(fontSize: 13, height: 1.4, color: colors.error),
          ),
        ),
      ],
    ),
  );

  Widget _moduleCard(List<SourceSite> sources, ColorScheme colors) => Container(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    decoration: BoxDecoration(
      color: colors.secondaryContainer.withValues(alpha: .42),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: colors.outlineVariant.withValues(alpha: .5)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.extension_rounded, size: 18, color: colors.primary),
            const SizedBox(width: 6),
            Text(
              tr('已安装站源模块'),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          tr('该链接来自已安装的站源，可直接打开模块剧集详情。'),
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        for (final site in sources)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    site.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _opening != null || _busy
                      ? null
                      : () => _openModuleDetail(site),
                  icon: _opening == site.id
                      ? const SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(tr('打开剧集详情')),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _resultHeader(ColorScheme colors) => Row(
    children: [
      Icon(Icons.playlist_play_rounded, color: colors.primary),
      const SizedBox(width: 8),
      Text(
        tr('解析结果'),
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
      ),
      const SizedBox(width: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: colors.primaryContainer,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          '${_candidates.length}',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: colors.onPrimaryContainer,
          ),
        ),
      ),
      if (_inputs.length > 1) ...[
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            tr('{0} 个链接', [_inputs.length]),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: colors.onSecondaryContainer,
            ),
          ),
        ),
      ],
      const Spacer(),
      if (_pendingCount > 0)
        FilledButton.tonalIcon(
          onPressed: _busy || _batchAdding || _adding != null ? null : _addAll,
          icon: _batchAdding
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.download_for_offline_rounded, size: 19),
          label: Text(_batchAdding ? tr('加入中') : tr('批量下载')),
        ),
    ],
  );

  Widget _groupHeader(_LinkGroup group, ColorScheme colors) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Icon(Icons.link_rounded, size: 16, color: colors.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            group.input,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ),
      ],
    ),
  );

  Widget _pill(String label, ColorScheme colors, {Color? color}) {
    final tint = color ?? colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: tint,
        ),
      ),
    );
  }

  Widget _candidateCard(LinkMediaInfo media, String input, ColorScheme colors) {
    final added = _addedUrls.contains(media.url);
    final adding = _adding == media.url;
    final accent = media.isAudio
        ? colors.tertiary
        : media.live
        ? colors.error
        : colors.primary;
    final host = _hostOf(media.url);
    final title = media.title.isEmpty ? tr('未命名媒体') : media.title;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .55)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .13),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    media.isAudio
                        ? Icons.music_note_rounded
                        : media.isHls
                        ? Icons.stream_rounded
                        : Icons.movie_rounded,
                    color: accent,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          height: 1.3,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _pill(
                            _sourceLabel(media, input),
                            colors,
                            color: accent,
                          ),
                          _pill(media.kindLabel, colors),
                          if (!media.isHls && media.size > 0)
                            _pill(formatBytes(media.size), colors),
                          if (media.live)
                            _pill(tr('直播'), colors, color: colors.error),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (host.isNotEmpty)
                    Row(
                      children: [
                        Icon(
                          Icons.public_rounded,
                          size: 14,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            host,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (host.isNotEmpty) const SizedBox(height: 4),
                  Text(
                    media.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.35,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (media.live) ...[
              const SizedBox(height: 8),
              Text(
                tr('直播流仅支持播放'),
                style: TextStyle(fontSize: 12, color: colors.error),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy || _batchAdding || _adding != null
                      ? null
                      : () => _play(media),
                  icon: const Icon(Icons.play_arrow_rounded, size: 19),
                  label: Text(tr('播放')),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed:
                      _busy ||
                          _batchAdding ||
                          _adding != null ||
                          media.live ||
                          added
                      ? null
                      : () => _add(media),
                  icon: adding
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          added
                              ? Icons.check_rounded
                              : Icons.download_rounded,
                          size: 19,
                        ),
                  label: Text(
                    adding
                        ? tr('加入中')
                        : added
                        ? tr('已加入')
                        : tr('下载'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tips(ColorScheme colors) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('使用方式'),
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        for (final (index, text) in [
          tr('复制视频、音乐或网页分享链接'),
          tr('粘贴到上方输入框，点击「开始解析」'),
          tr('选择「播放」直接观看，或「下载」保存到本地'),
          tr('支持一次粘贴多个链接，解析后可批量下载'),
        ].indexed) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          if (index < 3) const SizedBox(height: 10),
        ],
      ],
    ),
  );
}

class _LinkGroup {
  const _LinkGroup(this.input, this.candidates, this.error);
  final String input;
  final List<LinkMediaInfo> candidates;
  final String? error;
}
