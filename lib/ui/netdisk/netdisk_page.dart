import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../shell/app_shell.dart';
import '../widgets/group_card.dart';

bool isNetdiskAuthError(String error, {String source = ''}) {
  final lower = error.toLowerCase();
  final mentionsAuth =
      error.contains('未登录') ||
      error.contains('登录态') ||
      error.contains('重新登录') ||
      error.contains('登录已失效') ||
      error.contains('已过期') ||
      lower.contains('cookie');
  if (!mentionsAuth) return false;
  return source == 'quark' ||
      source == 'uc' ||
      error.contains('网盘') ||
      error.contains('夸克') ||
      lower.contains('quark') ||
      lower.contains('uc');
}

/// 网盘频道：扫码登录夸克 → 粘贴分享链接 → 选集播放。
///
/// 说明：分享列表免登录即可解析；播放需要登录态（cookie 只存本机）。
class NetdiskPage extends StatefulWidget {
  const NetdiskPage({super.key, this.store});
  final LocalStore? store;

  @override
  State<NetdiskPage> createState() => _NetdiskPageState();
}

class _NetdiskPageState extends State<NetdiskPage> {
  final _link = TextEditingController();
  final _tvboxUrl = TextEditingController();
  bool _loading = false;
  bool _quarkLoggedIn = false;
  bool _ucLoggedIn = false;
  String _quarkStatus = '';
  String _ucStatus = '';
  String _tvboxSummary = '未订阅饭太硬 / TVBox 接口';
  List<Map<String, dynamic>> _tvboxSubs = const [];
  final _tvboxName = TextEditingController();
  List<Map<String, dynamic>> _episodes = const [];
  String _shareUrl = '';

  @override
  void initState() {
    super.initState();
    // 首帧之后再拉状态：initState 里直接发请求，回调 setState 时
    // widget 可能还没挂到树上。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshStatus();
    });
  }

  @override
  void dispose() {
    _link.dispose();
    _tvboxUrl.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    try {
      final repo = AppScope.of(context).repository;
      final data = await repo.netdiskStatus();
      final ready = data['ready'] as Map? ?? const {};
      final tvbox = await repo.tvboxStatus();
      if (!mounted) return;
      final supported = tvbox['supportedCount'] as int? ?? 0;
      final skipped = tvbox['skippedCount'] as int? ?? 0;
      final subs = [
        for (final row in tvbox['subscriptions'] as List? ?? const [])
          Map<String, dynamic>.from(row as Map),
      ];
      setState(() {
        _quarkLoggedIn = ready['quark'] == true;
        _ucLoggedIn = ready['uc'] == true;
        _quarkStatus = _quarkLoggedIn ? '夸克已登录' : '夸克未登录';
        _ucStatus = _ucLoggedIn ? 'UC 网盘已登录' : 'UC 网盘未登录';
        _tvboxSubs = subs;
        _tvboxSummary = subs.isEmpty
            ? '未订阅饭太硬 / TVBox 接口'
            : '共 ${subs.length} 条订阅，$supported 个站源'
                  '${skipped > 0 ? '，跳过 $skipped 个不支持的' : ''}';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _quarkStatus = '$error');
    }
  }

  Future<void> _login() async {
    setState(() => _loading = true);
    try {
      final repo = AppScope.of(context).repository;
      final state = await repo.netdiskLogin();
      final id = state['id'] as String? ?? '';
      final png = state['qrBase64'] as String? ?? '';
      if (id.isEmpty || png.isEmpty) {
        throw StateError('无法获取登录二维码');
      }
      if (!mounted) return;
      setState(() => _loading = false);
      final ok = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _QrDialog(session: id, png: png, repo: repo),
      );
      if (ok == true) {
        await _refreshStatus();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _logout(String provider) async {
    await AppScope.of(context).repository.netdiskLogout(provider);
    await _refreshStatus();
  }

  /// UC 网盘没有扫码登录，用网页端 Cookie 直接登录。
  Future<void> _loginCookie(String provider, String title) async {
    final controller = TextEditingController();
    final cookie = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('$title Cookie 登录'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SizedBox(
            width: double.maxFinite,
            child: TextField(
              controller: controller,
              minLines: 3,
              maxLines: 6,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '粘贴网页端完整 Cookie（需包含 __puus）',
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('登录'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (cookie == null || cookie.trim().isEmpty || !mounted) return;
    setState(() => _loading = true);
    try {
      await AppScope.of(
        context,
      ).repository.netdiskSetCookie(provider, cookie.trim());
      if (!mounted) return;
      setState(() => _loading = false);
      await _refreshStatus();
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _cleanupTemp() async {
    setState(() => _loading = true);
    try {
      final res = await AppScope.of(context).repository.netdiskCleanup();
      final deleted = res['deleted'] as int? ?? 0;
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已清理 $deleted 个临时转存文件')));
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _subscribeTVBox() async {
    final url = _tvboxUrl.text.trim();
    if (url.isEmpty) {
      setState(() => _tvboxSummary = '请先填写订阅地址（http/https 开头）');
      return;
    }
    setState(() {
      _loading = true;
      _tvboxSummary = '正在同步订阅…';
    });
    try {
      await AppScope.of(
        context,
      ).repository.tvboxSubscribe(url, name: _tvboxName.text.trim());
      _tvboxUrl.clear();
      _tvboxName.clear();
      await _refreshStatus();
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _tvboxSummary = '订阅失败：$error';
      });
    }
  }

  Future<void> _removeTVBox(String url) async {
    setState(() => _loading = true);
    try {
      await AppScope.of(context).repository.tvboxClear(url);
      await _refreshStatus();
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _clearTVBox() async {
    setState(() => _loading = true);
    try {
      await AppScope.of(context).repository.tvboxClear();
      _tvboxUrl.clear();
      _tvboxName.clear();
      await _refreshStatus();
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _parse() async {
    final url = _link.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _loading = true;
      _episodes = const [];
      _shareUrl = url;
    });
    try {
      final data = await AppScope.of(context).repository.netdiskShare(url);
      final rows = (data['episodes'] as List? ?? const [])
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();
      if (!mounted) return;
      setState(() {
        _episodes = rows;
        _loading = false;
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            rows.isEmpty ? '这个分享里没有可播放的视频' : '共 ${rows.length} 集',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _openDetail() async {
    final store = widget.store;
    final url = _link.text.trim();
    if (store == null || url.isEmpty) return;
    setState(() => _loading = true);
    try {
      final drama = await AppScope.of(context).repository.netdiskOpenShare(url);
      if (!mounted) return;
      setState(() => _loading = false);
      openPage<void>(context, (_) => DetailPage(store: store, drama: drama));
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _play(int index) async {
    final store = widget.store;
    if (store == null || _shareUrl.isEmpty) return;
    setState(() => _loading = true);
    try {
      final scope = AppScope.of(context);
      final repo = scope.repository;
      final drama = await repo.netdiskOpenShare(_shareUrl);
      final detail = await repo.detail(drama);
      if (!mounted) return;
      setState(() => _loading = false);
      final safeIndex = index.clamp(
        0,
        detail.episodes.isEmpty ? 0 : detail.episodes.length - 1,
      );
      await openPage<void>(
        context,
        (_) => PlaybackPage(
          store: store,
          handle: PlaybackHandle(
            repository: repo,
            store: store,
            detail: detail,
            index: safeIndex,
            preopen: store.playbackPreferences.preopens(
              television: scope.television,
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('网盘与订阅')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: LinearProgressIndicator(minHeight: 3),
            ),
          const SectionHeader(title: '网盘账号'),
          GroupCard(
            children: [
              _NetdiskTile(
                title: '夸克网盘',
                loggedIn: _quarkLoggedIn,
                status: _quarkStatus,
                loading: _loading,
                onLogin: _login,
                onLogout: () => _logout('quark'),
              ),
              const Divider(height: 1, indent: 68),
              _NetdiskTile(
                title: 'UC 网盘',
                loggedIn: _ucLoggedIn,
                status: _ucStatus,
                loading: _loading,
                cookieLogin: true,
                onLogin: () => _loginCookie('uc', 'UC 网盘'),
                onLogout: () => _logout('uc'),
              ),
              if (_quarkLoggedIn || _ucLoggedIn)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _loading ? null : _cleanupTemp,
                      icon: const Icon(
                        Icons.cleaning_services_outlined,
                        size: 16,
                      ),
                      label: const Text('清理临时目录 (guoapp_tmp)'),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          const SectionHeader(title: '饭太硬 / TVBox 接口订阅'),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _tvboxSummary,
                      style: text.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    if (_tvboxSubs.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      for (final sub in _tvboxSubs)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: Icon(
                            Icons.playlist_play_rounded,
                            color: colors.onSurfaceVariant,
                          ),
                          title: Text(sub['name'] as String? ?? '订阅'),
                          subtitle: Text(
                            '${sub['supportedCount'] ?? 0} 个站源'
                            '${(sub['skippedCount'] as int? ?? 0) > 0 ? ' · 跳过 ${sub['skippedCount']} 个' : ''}',
                          ),
                          trailing: IconButton(
                            tooltip: '删除这条订阅',
                            onPressed: _loading
                                ? null
                                : () => _removeTVBox(
                                    sub['url'] as String? ?? '',
                                  ),
                            icon: const Icon(Icons.close_rounded, size: 20),
                          ),
                        ),
                      const Divider(height: 20),
                    ],
                    const SizedBox(height: 8),
                    TextField(
                      controller: _tvboxName,
                      decoration: const InputDecoration(
                        labelText: '线路名称（选填，会成为站源分组名）',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _tvboxUrl,
                            decoration: const InputDecoration(
                              hintText: '订阅 JSON 地址 (http/https)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: _loading ? null : _subscribeTVBox,
                          child: const Text('添加'),
                        ),
                      ],
                    ),
                    if (_tvboxSubs.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _loading ? null : _clearTVBox,
                          child: const Text('清除全部订阅'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const SectionHeader(title: '网盘分享链接直解'),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _link,
                      decoration: const InputDecoration(
                        labelText: '粘贴夸克 / UC 网盘分享链接',
                        hintText:
                            'https://pan.quark.cn/s/xxxx 或 https://drive.uc.cn/s/xxxx',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      maxLines: 1,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        if (widget.store != null)
                          FilledButton.icon(
                            onPressed: _loading ? null : _openDetail,
                            icon: const Icon(Icons.play_circle_outline_rounded),
                            label: const Text('打开剧集详情页播放'),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: _loading ? null : _parse,
                          icon: const Icon(Icons.search_rounded),
                          label: Text(_loading ? '处理中…' : '解析文件列表'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_episodes.isNotEmpty) const Divider(height: 1),
              for (var i = 0; i < _episodes.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 52),
                ListTile(
                  dense: true,
                  leading: Text('${i + 1}'),
                  title: Text(
                    '${_episodes[i]['name'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(_sizeText(_episodes[i]['size'])),
                  trailing: const Icon(Icons.play_arrow_rounded),
                  onTap: () => _play(i),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static String _sizeText(Object? raw) {
    final size = (raw as num?)?.toDouble() ?? 0;
    if (size <= 0) return '';
    if (size > 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(size / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

/// 显示二维码并轮询登录结果。
class _QrDialog extends StatefulWidget {
  const _QrDialog({
    required this.session,
    required this.png,
    required this.repo,
  });
  final String session;
  final String png;
  final AppRepository repo;

  @override
  State<_QrDialog> createState() => _QrDialogState();
}

class _QrDialogState extends State<_QrDialog> {
  Timer? _timer;
  String _hint = '用夸克 App 扫码并确认登录';

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    try {
      final state = await widget.repo.netdiskLoginPoll(widget.session);
      final status = state['status'] as String? ?? '';
      if (!mounted) return;
      if (status == 'done') {
        _timer?.cancel();
        Navigator.of(context).pop(true);
        return;
      }
      if (status == 'expired' || status == 'error') {
        _timer?.cancel();
        setState(() => _hint = state['message'] as String? ?? '登录失败，请重试');
        return;
      }
      if (status == 'scanned') {
        setState(() => _hint = '已扫码，正在保存登录态…');
      }
    } catch (_) {
      // 轮询失败不打断，下一轮继续。
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = base64Decode(widget.png);
    return AlertDialog(
      title: const Text('扫码登录夸克网盘'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 240,
            height: 240,
            child: Image.memory(Uint8List.fromList(bytes), fit: BoxFit.contain),
          ),
          const SizedBox(height: 12),
          Text(_hint, textAlign: TextAlign.center),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            _timer?.cancel();
            Navigator.of(context).pop(false);
          },
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 网盘账号条目：显示登录态，提供登录/退出入口。
class _NetdiskTile extends StatelessWidget {
  const _NetdiskTile({
    required this.title,
    required this.loggedIn,
    required this.status,
    required this.loading,
    required this.onLogin,
    required this.onLogout,
    this.cookieLogin = false,
  });

  final String title;
  final bool loggedIn;
  final String status;
  final bool loading;
  final VoidCallback onLogin;
  final VoidCallback onLogout;

  /// true 表示该网盘用 Cookie 登录而不是扫码。
  final bool cookieLogin;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          loggedIn ? Icons.cloud_done_rounded : Icons.cloud_outlined,
          size: 20,
          color: loggedIn ? colors.primary : colors.onSurfaceVariant,
        ),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(status.isEmpty ? '正在检查登录态…' : status),
      trailing: loggedIn
          ? TextButton(onPressed: onLogout, child: const Text('退出登录'))
          : FilledButton(
              onPressed: loading ? null : onLogin,
              child: Text(cookieLogin ? 'Cookie 登录' : '扫码登录'),
            ),
    );
  }
}
