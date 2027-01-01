import 'dart:async';

import 'package:flutter/material.dart';

import '../app_build.dart';
import '../app_language.dart';
import '../local_store.dart';
import 'app_scope.dart';
import 'widgets/focus_ring.dart';
import 'widgets/group_card.dart';

const termsVersion = 2;
List<(String, String)> get _sections => [
  (
    tr('软件与内容'),
    tr('{0} 是开源播放器。项目不提供片库、直播频道或订阅服务。第三方内容及商标归各自权利人所有，提及平台不代表合作或认可。', [
      appName,
    ]),
  ),
  (
    tr('授权范围'),
    tr('请遵守适用法律和服务条款，只访问获准使用的内容。播放许可未必允许下载、导出、投屏或分享。请勿绕过付费、访问控制或版权保护。'),
  ),
  (
    tr('站源与订阅'),
    tr('模块和部分订阅可以运行第三方代码并访问网络。请核实来源、访问范围和更新内容。不要向陌生站点提供密码、验证码或登录凭据。'),
  ),
  (
    tr('网络与隐私'),
    tr('联网播放、搜索、站源检查和同步会向相关服务发送请求。对方可能收到 IP 地址、查询内容或登录信息。请仅在可信网络中开启局域网传输和投屏。'),
  ),
  (
    tr('备份与同步'),
    tr('观看记录、搜索和设置等数据保存在设备上。配置 WebDAV 后，记录或备份可传到指定服务器。完整备份可能包含订阅地址和模块，请勿公开分享。'),
  ),
  (tr('诊断与反馈'), tr('反馈问题时请优先使用脱敏诊断包，发送前复查内容。请勿公开原始日志、私人链接、账号信息或含二维码的截图。')),
  (
    tr('许可与责任'),
    tr(
      '软件按 GPL-3.0 许可提供，该许可不授予第三方内容的使用权。在法律允许的范围内，软件按现状提供，不保证持续可用。本声明不排除依法不得免除的责任。',
    ),
  ),
];

List<String> get _clauses => [
  for (final (title, body) in _sections) '**$title**\n$body',
];

class DisclaimerView extends StatelessWidget {
  const DisclaimerView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GroupCard(
      children: [
        for (final (title, body) in _sections)
          TileFocus(
            builder: (node) => Focus(
              focusNode: node,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(title, style: theme.textTheme.titleMedium),
                    ),
                    Text(
                      body,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        height: 1.6,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class TermsPage extends StatefulWidget {
  const TermsPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<TermsPage> createState() => _TermsPageState();
}

class _TermsPageState extends State<TermsPage> {
  final _checked = List.filled(_clauses.length, false);
  late final Timer _timer;
  var _remaining = 15;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() => _remaining--);
      if (_remaining == 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  bool get _reading => _remaining > 0;

  bool get _allChecked => _checked.every((checked) => checked);

  void _toggle(int index) => setState(() => _checked[index] = !_checked[index]);

  Future<void> _accept() async {
    setState(() => _busy = true);
    try {
      await widget.store.setAcceptedTerms(termsVersion);
    } catch (failure) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('保存失败：{0}', [failure]))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final body = theme.textTheme.bodyMedium?.copyWith(height: 1.6);
    final emphasis = TextStyle(
      color: theme.colorScheme.error,
      fontWeight: FontWeight.w600,
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: television
                ? const EdgeInsets.symmetric(
                    horizontal: televisionInset,
                    vertical: 27,
                  )
                : const EdgeInsets.symmetric(horizontal: 16, vertical: 48),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      tr('{0} 使用条款', [appName]),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    tr('请逐条阅读并勾选，全部勾选后才能继续。'),
                    textAlign: TextAlign.center,
                    style: body?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  for (final (index, clause) in _clauses.indexed)
                    MergeSemantics(
                      child: FocusRing(
                        radius: 8,
                        scale: 1,
                        child: Material(
                          type: MaterialType.transparency,
                          borderRadius: BorderRadius.circular(8),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            autofocus: television && index == 0,
                            focusColor: television ? Colors.transparent : null,
                            onTap: _busy ? null : () => _toggle(index),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ExcludeFocus(
                                  child: Checkbox(
                                    value: _checked[index],
                                    onChanged: _busy
                                        ? null
                                        : (_) => _toggle(index),
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      0,
                                      12,
                                      8,
                                      12,
                                    ),
                                    child: Text.rich(
                                      TextSpan(
                                        text: '${index + 1}. ',
                                        children: [
                                          for (final (part, text)
                                              in clause.split('**').indexed)
                                            TextSpan(
                                              text: text,
                                              style: part.isOdd
                                                  ? emphasis
                                                  : null,
                                            ),
                                        ],
                                      ),
                                      style: body,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  FocusRing(
                    radius: 24,
                    child: FilledButton(
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(
                          Size.fromHeight(48),
                        ),
                      ),
                      onPressed: !_reading && _allChecked && !_busy
                          ? _accept
                          : null,
                      child: Text(
                        _reading
                            ? tr('同意并继续（{0} 秒）', [_remaining])
                            : tr('同意并继续'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
