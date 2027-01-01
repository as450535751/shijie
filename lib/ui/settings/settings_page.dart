import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../playback_preferences.dart';
import '../../resource_settings_editor.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../users/users_view.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/isle_controls.dart';
import 'appearance_settings.dart';
import 'interface_skin_picker.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

typedef _Subpage = ({String title, WidgetBuilder body});

class _SettingsSearchTarget {
  const _SettingsSearchTarget({
    required this.id,
    required this.group,
    required this.label,
    this.terms = const [],
    this.desktopOnly = false,
    this.enhancementOnly = false,
  });

  final String id;
  final SettingsGroup group;
  final String label;
  final List<String> terms;
  final bool desktopOnly;
  final bool enhancementOnly;
}

class _SettingsSearchResult {
  const _SettingsSearchResult({
    required this.id,
    required this.group,
    this.target,
  });

  final String id;
  final SettingsGroup group;
  final _SettingsSearchTarget? target;
}

Color? _settingsBackground(BuildContext context) {
  final theme = Theme.of(context);
  return OperationSkin.isIsle(theme)
      ? theme.colorScheme.surfaceContainerLowest
      : null;
}

void openUsers(BuildContext context, LocalStore store) => openPage<void>(
  context,
  (context) => settingsSplit(context)
      ? SettingsPage(store: store, initialGroup: SettingsGroup.users)
      : Scaffold(
          backgroundColor: _settingsBackground(context),
          appBar: AppBar(title: Text(SettingsGroup.users.label)),
          body: OperationBackdrop(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [
                UsersView(
                  store: store,
                  open: (title, body) => _openFullPage(context, title, body),
                ),
              ],
            ),
          ),
        ),
);

Future<void> openProxySettings(BuildContext context, LocalStore store) =>
    openPage<void>(context, (_) => _ProxySettingsPage(store: store));

Widget _sectionBody(SettingsSection section, {EdgeInsets? panePadding}) {
  final padding = panePadding ?? const EdgeInsets.fromLTRB(16, 4, 16, 16);
  final content = panePadding == null
      ? section
      : Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: section,
          ),
        );
  if (section.group == SettingsGroup.proxy) {
    return Padding(padding: padding, child: content);
  }
  return panePadding == null
      ? ListView(padding: padding, children: [content])
      : SingleChildScrollView(padding: padding, child: content);
}

class _ProxySettingsPage extends StatefulWidget {
  const _ProxySettingsPage({required this.store});
  final LocalStore store;

  @override
  State<_ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<_ProxySettingsPage> {
  ResourceSettingsEditor? _editor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _settingsBackground(context),
    appBar: AppBar(title: Text(SettingsGroup.proxy.label)),
    body: OperationBackdrop(
      child: _sectionBody(
        SettingsSection(
          group: SettingsGroup.proxy,
          store: widget.store,
          editor: _editor!,
          open: (title, body) => _openFullPage(context, title, body),
        ),
      ),
    ),
  );
}

void _openFullPage(BuildContext context, String title, WidgetBuilder body) =>
    openPage<void>(
      context,
      (context) => Scaffold(
        backgroundColor: _settingsBackground(context),
        appBar: AppBar(title: Text(title)),
        body: OperationBackdrop(child: body(context)),
      ),
    );

class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final inset = IsleTheme.contentInset(context);
    return Scaffold(
      backgroundColor: _settingsBackground(context),
      appBar: AppBar(title: Text(SettingsGroup.appearance.label)),
      body: SafeArea(
        child: OperationBackdrop(
          child: ListView(
            children: [
              Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 720),
                  padding: EdgeInsets.fromLTRB(inset, 4, inset, 32),
                  child: ListenableBuilder(
                    listenable: store,
                    builder: (context, _) => AppearanceSettings(store: store),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.store,
    this.initialGroup = SettingsGroup.appearance,
    this.fromSidebar = false,
  });
  final LocalStore store;
  final SettingsGroup initialGroup;
  final bool fromSidebar;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _groupTileMinHeight = 68.0;
  static const _sidebarGroupTileHeight = 58.0;

  ResourceSettingsEditor? _editor;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'settings-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'settings-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in SettingsGroup.values) FocusNode()];
  final _searchFocus = <String, FocusNode>{};
  final _targetKeys = <String, GlobalKey>{};
  late var _group = widget.initialGroup;
  _Subpage? _subpage;
  FocusNode? _opener;
  var _detailFocused = false;
  final _search = TextEditingController();
  var _query = '';

  static const _searchIndex = <String, SettingsGroup>{
    '主题': SettingsGroup.appearance,
    '颜色': SettingsGroup.appearance,
    '深色': SettingsGroup.appearance,
    'oled': SettingsGroup.appearance,
    '纯黑': SettingsGroup.appearance,
    '界面模式': SettingsGroup.appearance,
    '显示模式': SettingsGroup.appearance,
    '模糊': SettingsGroup.appearance,
    '横幅': SettingsGroup.appearance,
    '历史': SettingsGroup.appearance,
    '渲染': SettingsGroup.appearance,
    'skia': SettingsGroup.appearance,
    'impeller': SettingsGroup.appearance,
    '倍速': SettingsGroup.playback,
    '清晰度': SettingsGroup.playback,
    '画质': SettingsGroup.playback,
    '解码': SettingsGroup.playback,
    '持续刷新': SettingsGroup.playback,
    '车机': SettingsGroup.playback,
    '预开': SettingsGroup.playback,
    '预加载': SettingsGroup.playback,
    '自动追剧': SettingsGroup.playback,
    '保存历史': SettingsGroup.playback,
    '自动下一集': SettingsGroup.playback,
    '换线路': SettingsGroup.playback,
    '横屏': SettingsGroup.playback,
    '竖屏': SettingsGroup.playback,
    '直接播放': SettingsGroup.playback,
    '双击': SettingsGroup.playback,
    '快进': SettingsGroup.playback,
    '快退': SettingsGroup.playback,
    '滑动': SettingsGroup.playback,
    '亮度': SettingsGroup.playback,
    '音量': SettingsGroup.playback,
    '切换剧集': SettingsGroup.playback,
    '隐藏播控': SettingsGroup.playback,
    '进度线': SettingsGroup.playback,
    '显示时间': SettingsGroup.playback,
    '网速': SettingsGroup.playback,
    '后台播放': SettingsGroup.playback,
    '画中画': SettingsGroup.playback,
    '小窗': SettingsGroup.playback,
    '置顶': SettingsGroup.playback,
    '弹幕': SettingsGroup.danmaku,
    '屏蔽词': SettingsGroup.danmaku,
    '老板键': SettingsGroup.bindings,
    '快捷键': SettingsGroup.bindings,
    '滚轮': SettingsGroup.bindings,
    '键盘': SettingsGroup.bindings,
    '摸鱼': SettingsGroup.slacking,
    '贴边': SettingsGroup.slacking,
    '下载': SettingsGroup.download,
    '导出': SettingsGroup.download,
    '存储': SettingsGroup.storage,
    '缓存': SettingsGroup.storage,
    '清理': SettingsGroup.storage,
    '目录': SettingsGroup.storage,
    '备份': SettingsGroup.backup,
    '恢复': SettingsGroup.backup,
    'webdav': SettingsGroup.backup,
    '坚果云': SettingsGroup.backup,
    '代理': SettingsGroup.proxy,
    'socks': SettingsGroup.proxy,
    '连接方式': SettingsGroup.proxy,
    '用户': SettingsGroup.users,
    '管理员': SettingsGroup.users,
    '诊断': SettingsGroup.diagnostics,
    '日记': SettingsGroup.diagnostics,
    '崩溃': SettingsGroup.diagnostics,
    '免责声明': SettingsGroup.disclaimer,
    '使用条款': SettingsGroup.disclaimer,
    'disclaimer': SettingsGroup.disclaimer,
    'gpl': SettingsGroup.disclaimer,
  };

  static const _searchTargets = <_SettingsSearchTarget>[
    _SettingsSearchTarget(
      id: 'appearance.language',
      group: SettingsGroup.appearance,
      label: '语言',
      terms: ['language'],
    ),
    _SettingsSearchTarget(
      id: 'appearance.theme',
      group: SettingsGroup.appearance,
      label: '主题模式',
      terms: [
        '主题',
        '颜色',
        '浅色',
        '深色',
        '纯黑',
        '跟随系统',
        'oled',
        'theme',
        'color',
        'light',
        'dark',
        'pure black',
        'follow system',
      ],
    ),
    _SettingsSearchTarget(
      id: 'appearance.frosted',
      group: SettingsGroup.appearance,
      label: '界面皮肤',
      terms: [
        '经典',
        '毛玻璃',
        '毛玻璃皮肤',
        '玻璃',
        '晴屿',
        '画报',
        '画报皮肤',
        '皮肤',
        'classic',
        'frosted',
        'frosted glass',
        'frosted glass skin',
        'glass',
        'isle',
        'pictorial',
        'pictorial skin',
        'skin',
        'interface skin',
      ],
    ),
    _SettingsSearchTarget(
      id: 'appearance.systemColor',
      group: SettingsGroup.appearance,
      label: '跟随系统取色',
      terms: ['取色', '强调色', 'system color', 'accent'],
    ),
    _SettingsSearchTarget(
      id: 'appearance.displayMode',
      group: SettingsGroup.appearance,
      label: '界面模式',
      terms: ['显示模式', 'interface mode', 'display mode'],
    ),
    _SettingsSearchTarget(
      id: 'appearance.desktopCardSize',
      group: SettingsGroup.appearance,
      label: '视频卡片大小',
      terms: ['卡片', '海报', '封面', '网格', '列数', 'poster', 'grid', 'density'],
      desktopOnly: true,
    ),
    _SettingsSearchTarget(
      id: 'appearance.exploreContinueWatching',
      group: SettingsGroup.appearance,
      label: '发现页显示继续观看',
    ),
    _SettingsSearchTarget(
      id: 'appearance.exploreBanner',
      group: SettingsGroup.appearance,
      label: '发现页显示今日推荐',
      terms: ['横幅卡片', 'banner'],
    ),
    _SettingsSearchTarget(
      id: 'appearance.dockOrder',
      group: SettingsGroup.appearance,
      label: '导航与排序',
      terms: [
        '底栏排序',
        '在主页底栏显示首页',
        '在主页底栏显示探索',
        '侧栏',
        'bottom bar',
        'show home',
        'show exploration',
        'sidebar',
        'navigation',
      ],
    ),
    _SettingsSearchTarget(
      id: 'playback.speed',
      group: SettingsGroup.playback,
      label: '默认倍速',
      terms: ['倍速', 'speed', 'playback speed'],
    ),
    _SettingsSearchTarget(
      id: 'playback.quality',
      group: SettingsGroup.playback,
      label: '默认清晰度',
      terms: ['清晰度', '画质', 'quality', 'resolution'],
    ),
    _SettingsSearchTarget(
      id: 'playback.enhancement',
      group: SettingsGroup.playback,
      label: '画质增强',
      terms: [
        '超分',
        '超分辨率',
        'ai',
        'anime4k',
        'fsrcnnx',
        'upscale',
        'rtx',
        'vsr',
      ],
      enhancementOnly: true,
    ),
    _SettingsSearchTarget(
      id: 'playback.liveEnhancement',
      group: SettingsGroup.playback,
      label: '直播画质增强',
      terms: ['直播超分', '超分', 'live', 'upscale', 'rtx', 'vsr'],
      enhancementOnly: true,
    ),
    _SettingsSearchTarget(
      id: 'playback.decoder',
      group: SettingsGroup.playback,
      label: '解码方式',
      terms: ['解码', '硬解', '软解', 'decoder', 'hardware', 'software'],
    ),
    _SettingsSearchTarget(
      id: 'playback.frameRefresh',
      group: SettingsGroup.playback,
      label: '持续刷新界面',
      terms: ['车机', '刷新', 'display refresh', 'car'],
    ),
    _SettingsSearchTarget(
      id: 'playback.preopen',
      group: SettingsGroup.playback,
      label: '预开下一集',
      terms: ['预开', 'pre-open', 'preopen'],
    ),
    _SettingsSearchTarget(
      id: 'playback.preload',
      group: SettingsGroup.playback,
      label: '预加载下一集',
      terms: ['预加载', 'preload'],
    ),
    _SettingsSearchTarget(
      id: 'playback.autoAdvance',
      group: SettingsGroup.playback,
      label: '播完自动下一集',
      terms: ['自动下一集', 'auto-play', 'autoplay'],
    ),
    _SettingsSearchTarget(
      id: 'playback.autoFollow',
      group: SettingsGroup.playback,
      label: '自动追剧',
      terms: ['追剧', 'auto-follow', 'follow'],
    ),
    _SettingsSearchTarget(
      id: 'playback.route',
      group: SettingsGroup.playback,
      label: '播放失败自动换线路',
      terms: ['换线路', 'route', 'retry'],
    ),
    _SettingsSearchTarget(
      id: 'playback.landscape',
      group: SettingsGroup.playback,
      label: '横屏视频默认横屏播放',
      terms: ['横屏', 'landscape'],
    ),
    _SettingsSearchTarget(
      id: 'playback.directPlay',
      group: SettingsGroup.playback,
      label: '点开剧集直接播放',
      terms: ['直接播放', 'direct play'],
    ),
    _SettingsSearchTarget(
      id: 'playback.gesture',
      group: SettingsGroup.playback,
      label: '滑动调节亮度/音量',
      terms: ['滑动', '亮度', '音量', 'gesture', 'brightness', 'volume'],
    ),
    _SettingsSearchTarget(
      id: 'playback.background',
      group: SettingsGroup.playback,
      label: '后台播放',
      terms: ['后台', 'background'],
    ),
    _SettingsSearchTarget(
      id: 'playback.pictureInPicture',
      group: SettingsGroup.playback,
      label: '离开应用时自动小窗',
      terms: ['小窗', '画中画', 'picture-in-picture', 'pip'],
    ),
    _SettingsSearchTarget(
      id: 'playback.alwaysOnTop',
      group: SettingsGroup.playback,
      label: '窗口置顶',
      terms: ['置顶', 'always on top'],
    ),
    _SettingsSearchTarget(
      id: 'download.quality',
      group: SettingsGroup.download,
      label: '默认画质',
      terms: ['下载画质', 'download quality'],
    ),
    _SettingsSearchTarget(
      id: 'download.vip',
      group: SettingsGroup.download,
      label: '默认包含 VIP 集',
      terms: ['vip'],
    ),
    _SettingsSearchTarget(
      id: 'download.followUpdates',
      group: SettingsGroup.download,
      label: '自动下载追更新集',
      terms: ['更新集', 'auto download', 'new episodes'],
    ),
    _SettingsSearchTarget(
      id: 'download.wifiOnly',
      group: SettingsGroup.download,
      label: '自动下载仅限 Wi-Fi',
      terms: ['wifi', 'wi-fi'],
    ),
    _SettingsSearchTarget(
      id: 'download.schedule',
      group: SettingsGroup.download,
      label: '自动下载时段',
      terms: ['时段', 'schedule', 'charging'],
    ),
    _SettingsSearchTarget(
      id: 'download.danmaku',
      group: SettingsGroup.download,
      label: '下载时同时缓存弹幕',
      terms: ['弹幕', 'danmaku'],
    ),
    _SettingsSearchTarget(
      id: 'download.concurrency',
      group: SettingsGroup.download,
      label: '同时下载数量',
      terms: ['并发', 'concurrent', 'concurrency'],
    ),
    _SettingsSearchTarget(
      id: 'download.speedLimit',
      group: SettingsGroup.download,
      label: '下载限速',
      terms: ['限速', 'speed limit'],
    ),
    _SettingsSearchTarget(
      id: 'download.bySource',
      group: SettingsGroup.download,
      label: '按站源分类保存',
      terms: ['站源分类', 'source folder'],
    ),
    _SettingsSearchTarget(
      id: 'download.autoExport',
      group: SettingsGroup.download,
      label: '下载完成后自动导出',
      terms: ['导出', 'export'],
    ),
    _SettingsSearchTarget(
      id: 'storage.directory',
      group: SettingsGroup.storage,
      label: '当前下载目录',
      terms: ['存储目录', '下载目录', 'folder', 'directory'],
    ),
    _SettingsSearchTarget(
      id: 'storage.videoCache',
      group: SettingsGroup.storage,
      label: '视频磁盘缓存',
      terms: ['缓存容量', '播放缓存', 'video cache', 'disk cache'],
    ),
    _SettingsSearchTarget(
      id: 'storage.cache',
      group: SettingsGroup.storage,
      label: '清理缓存',
      terms: ['缓存', 'cache'],
    ),
    _SettingsSearchTarget(
      id: 'storage.deleteAll',
      group: SettingsGroup.storage,
      label: '删除全部数据',
      terms: ['清理', '删除数据', 'delete data'],
    ),
    _SettingsSearchTarget(
      id: 'backup.webdav',
      group: SettingsGroup.backup,
      label: 'WebDAV 云同步',
      terms: ['webdav', '云同步', 'cloud sync'],
    ),
    _SettingsSearchTarget(
      id: 'backup.export',
      group: SettingsGroup.backup,
      label: '导出备份',
      terms: ['备份', 'backup', 'export backup'],
    ),
    _SettingsSearchTarget(
      id: 'proxy.mode',
      group: SettingsGroup.proxy,
      label: '连接方式',
      terms: ['代理', 'proxy', 'connection'],
    ),
    _SettingsSearchTarget(
      id: 'proxy.address',
      group: SettingsGroup.proxy,
      label: '代理地址',
      terms: ['socks', 'proxy address'],
    ),
    _SettingsSearchTarget(
      id: 'proxy.sources',
      group: SettingsGroup.proxy,
      label: '站源代理',
      terms: ['模块代理', '批量设置代理', 'source proxy', 'module proxy'],
    ),
    _SettingsSearchTarget(
      id: 'diagnostics.playbackLog',
      group: SettingsGroup.diagnostics,
      label: '播放调试日记',
      terms: ['日记', '日志', '诊断包', '导出诊断', 'log', 'debug', 'diagnostic bundle'],
    ),
    _SettingsSearchTarget(
      id: 'diagnostics.crash',
      group: SettingsGroup.diagnostics,
      label: '崩溃与退出记录',
      terms: ['崩溃', 'crash', 'exit'],
    ),
    _SettingsSearchTarget(
      id: 'diagnostics.modules',
      group: SettingsGroup.diagnostics,
      label: '模块调试',
      terms: ['模块', 'module diagnostics'],
    ),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    _search.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    for (final node in _searchFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  String _summary(SettingsGroup group) {
    final store = widget.store;
    final scope = AppScope.of(context);
    return switch (group) {
      SettingsGroup.appearance => [
        interfaceSkinLabel(store.interfaceSkin),
        themeModes[store.themeChoice],
        scope.systemColorAvailable && store.followSystemColor
            ? tr('系统取色')
            : store.themeColor.label,
        displayModes[platformDisplayMode(store.displayMode)],
      ].join(' · '),
      SettingsGroup.playback => tr('倍速、清晰度、解码与手势'),
      SettingsGroup.danmaku => tr('字号、颜色、显示区域与屏蔽词'),
      SettingsGroup.bindings =>
        Platform.isWindows || Platform.isMacOS
            ? tr('老板键、播放器键位与鼠标控制')
            : tr('播放器键位与鼠标控制'),
      SettingsGroup.slacking =>
        Platform.isWindows ? tr('老板键开关、小窗贴边隐藏') : tr('老板键开关'),
      SettingsGroup.download =>
        Platform.isAndroid ? tr('默认画质、同时下载数量、自动导出') : tr('默认画质、VIP 集、同时下载数量'),
      SettingsGroup.storage => tr('下载目录、清理缓存、删除全部数据'),
      SettingsGroup.backup => tr('本地备份与恢复、WebDAV 网盘备份'),
      SettingsGroup.proxy => tr('连接方式、代理地址、站源代理'),
      SettingsGroup.users => tr('当前：{0}', [store.profile.name]),
      SettingsGroup.diagnostics => tr('播放调试日记、备份与恢复'),
      SettingsGroup.disclaimer => tr('内容授权、第三方服务与数据隐私'),
    };
  }

  SettingsSection _section(SettingsGroup group) {
    for (final target in _searchTargets) {
      _targetKey(target.id);
    }
    return SettingsSection(
      group: group,
      store: widget.store,
      editor: _editor!,
      open: _open,
      targetKeys: _targetKeys,
    );
  }

  void _open(String title, WidgetBuilder body) {
    if (!settingsSplit(context)) {
      _openFullPage(context, title, body);
      return;
    }
    _opener = FocusManager.instance.primaryFocus;
    setState(() => _subpage = (title: title, body: body));
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusDetail());
  }

  void _closeSubpage() {
    final opener = _opener;
    _opener = null;
    setState(() => _subpage = null);
    if (!AppScope.of(context).television) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (opener != null && opener.context != null) revealFocus(opener);
    });
  }

  void _select(SettingsGroup group) {
    if (group == _group) return;
    setState(() {
      _group = group;
      _subpage = null;
      _opener = null;
    });
  }

  GlobalKey _targetKey(String id) => _targetKeys.putIfAbsent(id, GlobalKey.new);

  FocusNode _searchFocusNode(String id) =>
      _searchFocus.putIfAbsent(id, FocusNode.new);

  List<_SettingsSearchResult> _searchResults(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final hits = <_SettingsSearchResult>[];
    final targetGroups = <SettingsGroup>{};
    final television = AppScope.of(context).television;
    for (final target in _searchTargets) {
      if (!target.group.visibleFor(television: television)) continue;
      if (target.desktopOnly && (!desktopPlatform || television)) continue;
      if (target.enhancementOnly && !VideoEnhancement.supported) continue;
      final words = [target.label, tr(target.label), ...target.terms];
      if (words.any((word) => word.toLowerCase().contains(q))) {
        hits.add(
          _SettingsSearchResult(
            id: target.id,
            group: target.group,
            target: target,
          ),
        );
        targetGroups.add(target.group);
      }
    }
    for (final group in SettingsGroup.values) {
      if (group.label.contains(q) ||
          _summary(group).toLowerCase().contains(q)) {
        if (!targetGroups.contains(group)) {
          hits.add(_SettingsSearchResult(id: group.name, group: group));
        }
      }
    }
    for (final entry in _searchIndex.entries) {
      if (entry.key.contains(q) && !targetGroups.contains(entry.value)) {
        if (!hits.any((result) => result.group == entry.value)) {
          hits.add(
            _SettingsSearchResult(id: entry.value.name, group: entry.value),
          );
        }
      }
    }
    return hits;
  }

  void _revealTarget(String? id) {
    if (id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final targetContext = _targetKeys[id]?.currentContext;
      if (targetContext == null) return;
      Scrollable.ensureVisible(
        targetContext,
        alignment: 0.12,
        duration: Motion.of(context, Motion.medium),
      );
    });
  }

  void _openSearchResult(_SettingsSearchResult result) {
    _search.clear();
    if (settingsSplit(context)) {
      setState(() {
        _query = '';
        _group = result.group;
        _subpage = null;
        _opener = null;
      });
      _revealTarget(result.target?.id);
      return;
    }
    setState(() => _query = '');
    _openGroup(result.group, target: result.target?.id);
  }

  Widget _searchField({required bool television}) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final standalone = isle && !settingsSplit(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        television
            ? televisionInset
            : standalone
            ? 0
            : 12,
        television ? 4 : 0,
        television
            ? 16
            : standalone
            ? 0
            : 12,
        television ? 8 : 6,
      ),
      child: SizedBox(
        height: isle && television ? 52 : 44,
        child: TextField(
          controller: _search,
          onChanged: (value) => setState(() => _query = value),
          decoration: InputDecoration(
            hintText: standalone ? tr('搜索设置，例如「毛玻璃」') : tr('查找设置项'),
            hintMaxLines: 1,
            fillColor: isle ? theme.colorScheme.surfaceContainer : null,
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                  ),
            filled: true,
            isDense: true,
            contentPadding: EdgeInsets.zero,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(isle ? 11 : 22),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  void _focusDetail() {
    if (!mounted || !AppScope.of(context).television) return;
    if (_detailTarget(resume: false) case final target?) revealFocus(target);
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (!AppScope.of(context).television ||
        event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_group.index]);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      settingsSplit(context) ? _split(context) : _phone(context);

  Widget _phone(BuildContext context) {
    final scope = AppScope.of(context);
    final television = scope.television;
    if (OperationSkin.isIsle(Theme.of(context))) return _isleIndex(context);
    return Scaffold(
      backgroundColor: _settingsBackground(context),
      appBar: AppBar(title: Text(tr('设置'))),
      body: OperationBackdrop(
        child: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) {
            final query = _query;
            final results = _searchResults(query);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [
                _searchField(television: television),
                if (query.isEmpty)
                  GroupCard(
                    spacing: 0,
                    children: [
                      for (final (index, group)
                          in SettingsGroup.values
                              .where(
                                (group) =>
                                    group.visibleFor(television: television),
                              )
                              .toList()
                              .indexed) ...[
                        if (index > 0) const PanelDivider(),
                        SettingsTile(
                          icon: group.icon,
                          title: group.label,
                          subtitle: _summary(group),
                          minHeight: _groupTileMinHeight,
                          onTap: () => _openGroup(group),
                        ),
                      ],
                    ],
                  )
                else if (results.isEmpty)
                  Center(
                    child: Padding(
                      padding: EdgeInsets.only(top: 48),
                      child: Text(tr('没有匹配的设置项')),
                    ),
                  )
                else
                  GroupCard(
                    spacing: 0,
                    children: [
                      for (final (index, result) in results.indexed) ...[
                        if (index > 0) const PanelDivider(),
                        SettingsTile(
                          icon: result.group.icon,
                          title: result.target == null
                              ? result.group.label
                              : tr(result.target!.label),
                          subtitle: result.target == null
                              ? _summary(result.group)
                              : result.group.label,
                          minHeight: _groupTileMinHeight,
                          onTap: () => _openSearchResult(result),
                        ),
                      ],
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _isleIndex(BuildContext context) {
    final theme = Theme.of(context);
    final inset = IsleTheme.contentInset(context);
    return Scaffold(
      backgroundColor: _settingsBackground(context),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) {
            final searching = _query.trim().isNotEmpty;
            final rows = searching
                ? _searchResults(_query)
                : [
                    for (final group in SettingsGroup.values)
                      if (group.visibleFor(television: false))
                        _SettingsSearchResult(id: group.name, group: group),
                  ];
            return ListView(
              children: [
                Center(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 720),
                    padding: EdgeInsets.fromLTRB(inset, 2, inset, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: () => Navigator.maybePop(context),
                            icon: const Icon(Icons.chevron_left_rounded),
                            label: Text(
                              widget.fromSidebar ? tr('返回') : tr('我的'),
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Semantics(
                            header: true,
                            child: Text(
                              tr('设置'),
                              style: theme.textTheme.headlineLarge,
                            ),
                          ),
                        ),
                        _searchField(television: false),
                        IsleGroupHeading(tr('显示与操作'), top: 14),
                        GroupCard(
                          children: [
                            if (rows.isEmpty)
                              Padding(
                                padding: const EdgeInsets.all(24),
                                child: Center(child: Text(tr('没有匹配的设置项'))),
                              ),
                            for (final (i, row) in rows.indexed) ...[
                              if (i > 0) const PanelDivider(indent: 55),
                              IsleTile(
                                icon: row.group.icon,
                                color: const Color(0xFF1678F6),
                                title: row.target == null
                                    ? row.group.label
                                    : tr(row.target!.label),
                                value: row.target != null
                                    ? row.group.label
                                    : row.group == SettingsGroup.appearance
                                    ? interfaceSkinLabel(
                                        widget.store.interfaceSkin,
                                      )
                                    : null,
                                onTap: () => searching
                                    ? _openSearchResult(row)
                                    : _openGroup(row.group),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _openGroup(SettingsGroup group, {String? target}) => openPage<void>(
    context,
    (context) => Scaffold(
      backgroundColor: _settingsBackground(context),
      appBar: AppBar(title: Text(group.label)),
      body: OperationBackdrop(
        child: Builder(
          builder: (context) {
            if (target case final id?) {
              target = null;
              _revealTarget(id);
            }
            final body = _sectionBody(_section(group));
            if (!OperationSkin.isIsle(Theme.of(context))) return body;
            return SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: body,
                ),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _split(BuildContext context) {
    final television = AppScope.of(context).television;
    final isle = OperationSkin.isIsle(Theme.of(context));
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    return PopScope(
      canPop: _subpage == null && !(television && _detailFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else {
          revealFocus(_groupFocus[_group.index]);
        }
      },
      child: Scaffold(
        backgroundColor: _settingsBackground(context),
        body: OperationBackdrop(
          child: SafeArea(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: isle && !television
                      ? (MediaQuery.sizeOf(context).width * .22).clamp(
                          220.0,
                          270.0,
                        )
                      : 280,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => _onGroupsKey(event),
                    child: FocusScope(
                      node: _groupsScope,
                      child: OperationSkin.isFrosted(Theme.of(context))
                          ? FrostedSurface(
                              grouped: true,
                              borderRadius: windows
                                  ? BorderRadius.zero
                                  : const BorderRadius.horizontal(
                                      right: Radius.circular(22),
                                    ),
                              child: _groupList(television),
                            )
                          : _groupList(television),
                    ),
                  ),
                ),
                if (isle)
                  VerticalDivider(
                    width: 1,
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onFocusChange: (focused) =>
                        setState(() => _detailFocused = focused),
                    onKeyEvent: (_, event) => _onDetailKey(event),
                    child: FocusScope(
                      node: _detailScope,
                      child: isle
                          ? Align(
                              alignment: Alignment.topCenter,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: television ? 1190 : 720,
                                ),
                                child: _detail(television),
                              ),
                            )
                          : _detail(television),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupList(bool television) {
    final left = television ? televisionInset : 16.0;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(left, television ? 27 : 20, 12, 0),
          child: SizedBox(
            height: 48,
            child: Row(
              spacing: 4,
              children: [
                if (!television)
                  BarButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: tr('返回'),
                    onPressed: () => Navigator.pop(context),
                  ),
                Padding(
                  padding: EdgeInsets.only(left: television ? 8 : 0),
                  child: Text(
                    tr('设置'),
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontSize: isle ? 28 : 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        _searchField(television: television),
        if (isle && !television && MediaQuery.sizeOf(context).height >= 440)
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: IsleGroupHeading(tr('显示与操作'), top: 8),
          ),
        Expanded(
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView(
              padding: television
                  ? const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27)
                  : const EdgeInsets.fromLTRB(16, 4, 12, 24),
              children: _groupItems(television),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _groupItems(bool television) {
    final query = _query;
    final isle = OperationSkin.isIsle(Theme.of(context));
    final gap = isle ? 1.0 : 8.0;
    final rowHeight = isle
        ? (television ? 62.0 : 53.0)
        : _sidebarGroupTileHeight;
    if (query.isNotEmpty) {
      final results = _searchResults(query);
      if (results.isEmpty) {
        return [
          Padding(
            padding: EdgeInsets.only(top: 16),
            child: Center(child: Text(tr('没有匹配的设置项'))),
          ),
        ];
      }
      return [
        for (final result in results)
          Padding(
            padding: EdgeInsets.only(top: gap),
            child: SettingsGroupItem(
              key: ValueKey('settings-search-${result.id}'),
              icon: result.group.icon,
              label: result.target == null
                  ? result.group.label
                  : tr(result.target!.label),
              height: rowHeight,
              selected: result.group == _group,
              focusNode: _searchFocusNode(result.id),
              autofocus: television && result == results.first,
              onTap: () => _openSearchResult(result),
              onFocus: television
                  ? () {
                      _select(result.group);
                      _revealTarget(result.target?.id);
                    }
                  : null,
            ),
          ),
      ];
    }
    return [
      for (final group in SettingsGroup.values)
        if (group.visibleFor(television: television))
          Padding(
            padding: EdgeInsets.only(top: gap),
            child: SettingsGroupItem(
              key: ValueKey('settings-${group.name}'),
              icon: group.icon,
              label: group.label,
              height: rowHeight,
              selected: group == _group,
              focusNode: _groupFocus[group.index],
              autofocus: television && group == _group,
              onTap: () => _select(group),
              onFocus: television ? () => _select(group) : null,
            ),
          ),
    ];
  }

  Widget _detail(bool television) {
    final subpage = _subpage;
    final top = television ? 27.0 : 20.0;
    final right = television ? televisionInset : 24.0;
    final content = _sectionBody(
      _section(_group),
      panePadding: EdgeInsets.fromLTRB(24, 8, right, television ? 27 : 32),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: subpage != null,
          child: ExcludeFocus(
            excluding: subpage != null,
            child: _PaneSwitcher(
              duration: television ? Duration.zero : Motion.medium,
              offset: const Offset(0, 0.02),
              child: Column(
                key: ValueKey(_group),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _DetailHeader(title: _group.label, top: top, right: right),
                  Expanded(child: content),
                ],
              ),
            ),
          ),
        ),
        if (subpage != null)
          Column(
            key: ValueKey(subpage.title),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DetailHeader(
                title: subpage.title,
                top: top,
                right: right,
                onBack: television ? null : _closeSubpage,
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: 8, right: right - 16),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 776),
                      child: subpage.body(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _PaneSwitcher extends StatelessWidget {
  const _PaneSwitcher({
    required this.duration,
    required this.offset,
    required this.child,
  });

  final Duration duration;
  final Offset offset;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, duration),
    reverseDuration: Motion.of(context, Motion.short),
    switchInCurve: Motion.enter,
    switchOutCurve: Motion.exit,
    layoutBuilder: (current, previous) => Stack(
      fit: StackFit.expand,
      children: [
        for (final child in previous) _inert(child, true),
        if (current != null) _inert(current, false),
      ],
    ),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: offset, end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: child,
  );

  // 新旧内容保持同一层级和同一 key，切换时不会重建内部状态
  static Widget _inert(Widget child, bool inert) => ExcludeFocus(
    key: child.key,
    excluding: inert,
    child: IgnorePointer(
      ignoring: inert,
      child: ExcludeSemantics(excluding: inert, child: child),
    ),
  );
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.top,
    required this.right,
    this.onBack,
  });
  final String title;
  final double top;
  final double right;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(onBack == null ? 24 : 16, top, right, 0),
    child: SizedBox(
      height: 48,
      child: Row(
        spacing: 4,
        children: [
          if (onBack != null)
            BarButton(
              icon: Icons.arrow_back_rounded,
              tooltip: tr('返回'),
              onPressed: onBack,
            ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: OperationSkin.isIsle(Theme.of(context)) ? 32 : 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
