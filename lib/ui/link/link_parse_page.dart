import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../download_export.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/download_actions.dart';
import '../modules/lan_transfer_dialog.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/choice_panel.dart';
import '../widgets/library_layout.dart';

class LinkParsePage extends StatelessWidget {
  const LinkParsePage({
    super.key,
    required this.store,
    required this.converter,
  });

  final LocalStore store;
  final DownloadConverter converter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skin = OperationSkin.of(theme);
    final panelTheme =
        skin.skin == InterfaceSkin.isle || OperationSkin.isPictorial(theme)
        ? theme
        : AppTheme.build(
            skin.seed ?? theme.colorScheme.primary,
            theme.brightness,
            television: skin.television,
            pureBlack: skin.pureBlack,
            skin: InterfaceSkin.isle,
          );
    return Theme(
      data: panelTheme,
      child: ColoredBox(
        color: panelTheme.colorScheme.surfaceContainerLowest,
        child: SafeArea(
          top: false,
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: _LinkParsePanel(store: store, converter: converter),
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkParsePanel extends StatefulWidget {
  const _LinkParsePanel({required this.store, required this.converter});

  final LocalStore store;
  final DownloadConverter converter;

  @override
  State<_LinkParsePanel> createState() => _LinkParsePanelState();
}

class _LinkParsePanelState extends State<_LinkParsePanel> {
  static const _supportedSiteGroups = [
    (
      '国内视频',
      [
        'B 站',
        '抖音',
        '快手',
        '小红书',
        '腾讯视频',
        '爱奇艺',
        '优酷',
        '芒果TV',
        '搜狐视频',
        '1905电影网',
        '风行视频',
        '央视网',
        'AcFun',
        '西瓜视频',
        '皮皮虾',
        '视频号',
        '今日头条',
        '乐视视频',
        '百度视频',
        '微博',
      ],
    ),
    (
      '国际视频',
      [
        'YouTube',
        'TikTok',
        'Instagram',
        'Facebook',
        'X',
        'Reddit',
        'Vimeo',
        'Dailymotion',
        'TED',
        'CGTN',
      ],
    ),
    ('音乐平台', ['网易云', 'QQ 音乐', '酷我', '酷狗']),
    ('其他链接', ['网页视频', '苹果 CMS', '直链']),
  ];

  final _controller = TextEditingController();
  final _addedUrls = <String>{};
  final _exportingUrls = <String>{};
  List<_LinkGroup> _groups = const [];
  List<String> _inputs = const [];
  bool _busy = false;
  bool _batchAdding = false;
  String? _adding;
  String? _choosingExport;
  String? _opening;
  String? _error;

  List<LinkMediaInfo> get _candidates => [
    for (final group in _groups) ...group.candidates,
  ];

  bool get _hasPending => _groups.any((group) => group.candidates.any(_canAdd));

  bool get _inputBlocked => _busy || _batchAdding;

  bool _canAdd(LinkMediaInfo media) =>
      !media.live &&
      !_addedUrls.contains(media.url) &&
      !_exportingUrls.contains(media.url);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    _fillInput(data?.text);
  }

  Future<void> _scan() async {
    _fillInput(await showLanAddressDialog(context));
  }

  void _fillInput(String? input) {
    final text = input?.trim() ?? '';
    if (!mounted || _inputBlocked || text.isEmpty) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (_error != null) setState(() => _error = null);
  }

  void _clear() {
    if (_inputBlocked) return;
    _controller.clear();
    setState(() {
      _groups = const [];
      _inputs = const [];
      _error = null;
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
    if (raw.isEmpty || _inputBlocked) return;
    final inputs = _extractLinks(raw);
    if (inputs.isEmpty) {
      setState(() => _error = tr('没有识别到链接'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _inputs = inputs;
      _groups = const [];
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
          if (_canAdd(media)) media,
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
    if (_busy || _batchAdding || _adding != null || !_canAdd(media)) {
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

  Future<void> _cacheAndExport(LinkMediaInfo media) async {
    if (_busy ||
        _batchAdding ||
        _adding == media.url ||
        _choosingExport != null ||
        _exportingUrls.contains(media.url)) {
      return;
    }
    final converter = widget.converter;
    final store = widget.store;
    final epoch = store.profileEpoch;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _exportingUrls.add(media.url);
      _choosingExport = media.url;
    });
    try {
      final destination = await chooseDownloadExportTarget();
      if (destination == null || !mounted || epoch != store.profileEpoch) {
        return;
      }
      setState(() => _choosingExport = null);
      await converter.cacheAndExportLink(
        media,
        directory: destination.directory,
      );
      if (mounted) setState(() => _addedUrls.add(media.url));
      if (messenger.mounted && epoch == store.profileEpoch) {
        final directory = destination.directory;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              directory == null
                  ? tr('已导出到 Movies')
                  : tr('已保存到 {0}', [directory]),
            ),
          ),
        );
      }
    } catch (error) {
      if (messenger.mounted && epoch == store.profileEpoch) {
        messenger.showSnackBar(
          SnackBar(content: Text(tr('缓存或导出失败：{0}', ['$error']))),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          if (_choosingExport == media.url) _choosingExport = null;
          _exportingUrls.remove(media.url);
        });
      }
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
    final directPlan = PlaybackPlan(
      url: media.url,
      headers: {
        'User-Agent': media.userAgent.isEmpty ? linkUserAgent : media.userAgent,
        if (media.referer.isNotEmpty) 'Referer': media.referer,
      },
      routeCount: 1,
    );
    final plan = await app.repository.playLink(media) ?? directPlan;
    if (!mounted) return;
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
    'index.php',
    'vod',
    'voddetail',
    'vodplay',
    'vodtype',
    'vodsearch',
    'detail',
    'play',
    'video',
    'videos',
    'v',
    'p',
    'd',
    's',
    'html',
    'htm',
    'php',
    'watch',
    'view_video',
    'view',
    'post',
    'article',
    'movie',
    'anime',
    'archives',
    'show',
    'list',
    'search',
    'page',
    'id',
    'ids',
    'sid',
    'nid',
    'type',
    'cn',
    'zh',
    'en',
    'enter',
    'theme',
    'category',
    'categories',
    'genres',
    'genre',
    'tags',
    'artists',
    'new-releases',
    'player',
    'index',
    'api',
    'info',
    'xiangqing',
    'vos',
    'bangumi',
    'content',
    'ep',
    'episode',
    'short-drama',
    'live',
    'web',
    'pages',
    'finder-preview',
    'sph',
    'share',
    'download',
    'mobile',
    'm',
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
          _candidates.isEmpty ? '该模块无法识别此链接，请稍后重试。' : '该模块无法识别此链接，请使用下方解析结果。',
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
    if (host.contains('iqiyi')) return tr('爱奇艺');
    if (host.contains('youku') || host.contains('tudou')) return tr('优酷');
    if (host.contains('toutiao')) return tr('今日头条');
    if (host.contains('le.com') || host.contains('letv')) return tr('乐视视频');
    if (host.contains('haokan.baidu') ||
        host == 'v.baidu.com' ||
        host.startsWith('v.baidu.')) {
      return tr('百度视频');
    }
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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (_, _) => LayoutBuilder(builder: _page),
  );

  bool get _pictorial => OperationSkin.isPictorial(Theme.of(context));

  BorderRadius get _controlCorners => BorderRadius.circular(
    _pictorial ? PictorialTheme.controlRadius : IsleTheme.thumbnailRadius,
  );

  BoxDecoration _card(Color background) {
    final pictorial = _pictorial;
    final colors = Theme.of(context).colorScheme;
    return BoxDecoration(
      color: pictorial ? colors.surfaceContainer : background,
      borderRadius: BorderRadius.circular(
        pictorial ? PictorialTheme.groupRadius : IsleTheme.groupRadius,
      ),
      border: pictorial
          ? Border.all(
              color: MediaQuery.highContrastOf(context)
                  ? colors.outline
                  : colors.outlineVariant,
            )
          : null,
    );
  }

  TextStyle? get _sectionTitle {
    final theme = Theme.of(context);
    return _pictorial
        ? theme.appBarTheme.titleTextStyle
        : theme.textTheme.titleLarge;
  }

  ButtonStyle _tonalButton(ColorScheme colors) => _pictorial
      ? FilledButton.styleFrom(
          backgroundColor: colors.primaryContainer,
          foregroundColor: colors.onPrimaryContainer,
        )
      : IsleTheme.tonalButton(colors);

  Widget _page(BuildContext context, BoxConstraints constraints) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final app = AppScope.of(context);
    final inset = _pictorial
        ? LibraryLayout.inset(context)
        : app.television
        ? IsleTheme.televisionInset
        : IsleTheme.pageInset;
    final compact =
        constraints.maxWidth <
        (englishActive ? 480 : 350) *
            MediaQuery.textScalerOf(context).scale(14) /
            14;
    final showDownloads =
        widget.store.canDownload && app.repository.supportsDownloads;
    final sources = _matchedSources();
    return Scaffold(
      backgroundColor: colors.surfaceContainerLowest,
      appBar: AppBar(
        backgroundColor: colors.surfaceContainerLowest,
        toolbarHeight: _pictorial ? LibraryLayout.toolbarHeight(context) : null,
        titleSpacing: inset,
        title: Text(
          tr('链接解析'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: compact ? _sectionTitle : theme.textTheme.headlineLarge,
        ),
        centerTitle: false,
        actions: [
          Builder(
            builder: (anchor) => compact
                ? IconButton(
                    tooltip: tr('支持站点'),
                    color: colors.primary,
                    style: IsleTheme.iconOverlay(context),
                    onPressed: () => _showSupportedSites(anchor),
                    icon: const Icon(Icons.info_outline_rounded),
                  )
                : TextButton.icon(
                    onPressed: () => _showSupportedSites(anchor),
                    icon: const Icon(Icons.info_outline_rounded, size: 18),
                    label: Text(tr('支持站点')),
                  ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 36),
          children: [
            Text(
              showDownloads
                  ? tr('粘贴视频、音乐分享链接或直链，解析后可直接播放或下载。')
                  : tr('粘贴一个或多个链接，解析后可直接播放。'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            _inputCard(theme, television: app.television),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              _errorCard(error, colors),
            ],
            if (sources.isNotEmpty) ...[
              const SizedBox(height: 16),
              _moduleCard(sources, colors),
            ],
            if (_groups.isNotEmpty) ...[
              const SizedBox(height: 20),
              _resultHeader(colors, showDownloads: showDownloads),
              const SizedBox(height: 10),
              for (final group in _groups) ...[
                _groupHeader(group, colors),
                if (group.error case final error?) ...[
                  _errorCard(error, colors),
                  const SizedBox(height: 12),
                ],
                for (final media in group.candidates)
                  _candidateCard(
                    media,
                    group.input,
                    colors,
                    showDownload: showDownloads && !media.live,
                  ),
              ],
            ] else if (!_busy) ...[
              const SizedBox(height: 20),
              _tips(colors, showDownloads: showDownloads),
            ],
          ],
        ),
      ),
    );
  }

  void _showSupportedSites(BuildContext anchor) {
    showChoicePanel<void>(
      context: anchor,
      panelTheme: Theme.of(context),
      title: tr('支持站点'),
      options: const [],
      selected: null,
      grid: ChoiceGrid.sources,
      showCount: false,
      body: (context) {
        final text = Theme.of(context).textTheme;
        final colors = Theme.of(context).colorScheme;
        final separator = englishActive ? ', ' : '、';
        return ListView.separated(
          shrinkWrap: true,
          primary: false,
          padding: const EdgeInsets.only(top: 4),
          itemCount: _supportedSiteGroups.length,
          separatorBuilder: (_, _) => const Divider(height: 20),
          itemBuilder: (_, index) {
            final (group, sites) = _supportedSiteGroups[index];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  tr(group),
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  sites.map((site) => tr(site)).join(separator),
                  style: text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _inputCard(ThemeData theme, {required bool television}) {
    final colors = theme.colorScheme;
    final border = OutlineInputBorder(
      borderRadius: _controlCorners,
      borderSide: BorderSide.none,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _card(colors.surfaceContainerLow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          TextField(
            controller: _controller,
            enabled: !_inputBlocked,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.search,
            minLines: 2,
            maxLines: 6,
            style: theme.textTheme.bodyLarge,
            onSubmitted: (_) => _probe(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: tr('粘贴一个或多个视频或音乐链接'),
              hintMaxLines: 2,
              filled: true,
              fillColor: colors.surfaceContainerHigh,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 14,
              ),
              border: border,
              focusedBorder: border.copyWith(
                borderSide: BorderSide(color: colors.primary, width: 2),
              ),
            ),
          ),
          ValueListenableBuilder(
            valueListenable: _controller,
            builder: (_, value, _) => _inputActions(value.text, television),
          ),
        ],
      ),
    );
  }

  Widget _inputActions(String text, bool television) => OverflowBar(
    alignment: MainAxisAlignment.spaceBetween,
    overflowAlignment: OverflowBarAlignment.end,
    spacing: 8,
    overflowSpacing: 4,
    children: [
      Wrap(
        spacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextButton.icon(
            onPressed: _inputBlocked ? null : _paste,
            icon: const Icon(Icons.content_paste_rounded, size: 19),
            label: Text(tr('粘贴')),
          ),
          if (television)
            TextButton.icon(
              onPressed: _inputBlocked ? null : _scan,
              icon: const Icon(Icons.qr_code_rounded, size: 20),
              label: Text(tr('扫码输入')),
            ),
          if (text.isNotEmpty || _groups.isNotEmpty || _error != null)
            IconButton(
              tooltip: tr('清空'),
              onPressed: _inputBlocked ? null : _clear,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
        ],
      ),
      FilledButton.icon(
        onPressed: _inputBlocked || text.trim().isEmpty ? null : _probe,
        icon: _busy
            ? const SizedBox.square(
                dimension: 17,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.auto_awesome_rounded, size: 19),
        label: Text(
          _busy
              ? tr('解析中 {0}/{1}', [_groups.length, _inputs.length])
              : tr('开始解析'),
        ),
      ),
    ],
  );

  Widget _errorCard(String error, ColorScheme colors) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(
        _pictorial ? PictorialTheme.groupRadius : IsleTheme.groupRadius,
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 20, color: colors.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            error,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: colors.onErrorContainer,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _moduleCard(List<SourceSite> sources, ColorScheme colors) => Container(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    decoration: _card(colors.surfaceContainer),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.extension_outlined, size: 18, color: colors.primary),
            const SizedBox(width: 6),
            Flexible(child: Text(tr('已安装站源模块'), style: _sectionTitle)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          tr('该链接来自已安装的站源，可直接打开模块剧集详情。'),
          style: TextStyle(
            fontSize: 14,
            height: 1.4,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        for (final site in sources)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _moduleAction(site, colors),
          ),
      ],
    ),
  );

  Widget _moduleAction(SourceSite site, ColorScheme colors) {
    final name = Text(
      site.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    );
    final open = FilledButton.tonalIcon(
      style: _tonalButton(colors),
      onPressed: _opening != null || _busy || _batchAdding
          ? null
          : () => _openModuleDetail(site),
      icon: _opening == site.id
          ? const SizedBox.square(
              dimension: 15,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.open_in_new_rounded, size: 18),
      label: Text(tr('打开剧集详情')),
    );
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [name, open],
      ),
    );
  }

  Widget _countBadge(String label, ColorScheme colors) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: ShapeDecoration(
      color: colors.primaryContainer,
      shape: _pictorial
          ? RoundedRectangleBorder(borderRadius: _controlCorners)
          : const StadiumBorder(),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: colors.onPrimaryContainer,
      ),
    ),
  );

  Widget _resultHeader(ColorScheme colors, {required bool showDownloads}) =>
      OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        spacing: 8,
        overflowSpacing: 6,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Semantics(
                header: true,
                child: Text(tr('解析结果'), style: _sectionTitle),
              ),
              _countBadge('${_candidates.length}', colors),
              if (_inputs.length > 1)
                _countBadge(tr('{0} 个链接', [_inputs.length]), colors),
            ],
          ),
          if (showDownloads && _hasPending)
            FilledButton.tonalIcon(
              style: _tonalButton(colors),
              onPressed: _busy || _batchAdding || _adding != null
                  ? null
                  : _addAll,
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
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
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
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: tint,
        ),
      ),
    );
  }

  Widget _candidateCard(
    LinkMediaInfo media,
    String input,
    ColorScheme colors, {
    required bool showDownload,
  }) {
    final added = _addedUrls.contains(media.url);
    final adding = _adding == media.url;
    final exporting = _exportingUrls.contains(media.url);
    final accent = media.isAudio
        ? colors.tertiary
        : media.live
        ? colors.error
        : colors.primary;
    final host = _hostOf(media.url);
    final title = media.title.isEmpty ? tr('未命名媒体') : media.title;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: _card(colors.surfaceContainerLow),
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
                    color: colors.surfaceContainerHigh,
                    borderRadius: _controlCorners,
                  ),
                  child: Icon(
                    media.isAudio
                        ? Icons.music_note_rounded
                        : media.isHls
                        ? Icons.stream_rounded
                        : Icons.movie_outlined,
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
                          fontSize: 16,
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
                color: colors.surfaceContainerHigh,
                borderRadius: _controlCorners,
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
                              fontSize: 13,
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
                      fontSize: 13,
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
                style: TextStyle(fontSize: 13, color: colors.error),
              ),
            ],
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed:
                        _busy ||
                            _batchAdding ||
                            _adding != null ||
                            _opening != null
                        ? null
                        : () => _play(media),
                    icon: const Icon(Icons.play_arrow_rounded, size: 19),
                    label: Text(tr('播放')),
                  ),
                  if (showDownload)
                    FilledButton.tonalIcon(
                      style: _tonalButton(colors),
                      onPressed:
                          _busy ||
                              _batchAdding ||
                              _adding != null ||
                              !_canAdd(media)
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
                  if (showDownload && supportsDownloadExport)
                    FilledButton.tonalIcon(
                      style: _tonalButton(colors),
                      onPressed:
                          _busy ||
                              _batchAdding ||
                              adding ||
                              exporting ||
                              _choosingExport != null
                          ? null
                          : () => _cacheAndExport(media),
                      icon: exporting
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(
                              Icons.drive_folder_upload_outlined,
                              size: 19,
                            ),
                      label: Text(tr(exporting ? '缓存并导出中' : '缓存并导出')),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tips(ColorScheme colors, {required bool showDownloads}) => Container(
    padding: const EdgeInsets.all(16),
    decoration: _card(colors.surfaceContainerLow),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Text(tr('使用方式'), style: _sectionTitle),
        for (final (index, text) in [
          tr('复制视频、音乐或网页分享链接'),
          tr('粘贴到上方输入框，点击「开始解析」'),
          if (showDownloads) ...[
            tr('选择「播放」直接观看，或「下载」保存到本地'),
            tr('支持一次粘贴多个链接，解析后可批量下载'),
          ] else
            tr('选择「播放」直接观看'),
        ].indexed)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: MediaQuery.textScalerOf(context).scale(13) + 10,
                height: MediaQuery.textScalerOf(context).scale(13) + 10,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: _pictorial
                      ? PictorialTheme.number(
                          TextStyle(
                            fontSize: 13,
                            height: 1,
                            color: colors.onPrimaryContainer,
                          ),
                        )
                      : TextStyle(
                          fontSize: 13,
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
                    fontSize: 14,
                    height: 1.45,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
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
