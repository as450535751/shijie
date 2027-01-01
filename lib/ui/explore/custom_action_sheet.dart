import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/form_text_field.dart';
import '../widgets/qr_code_view.dart';

class PictorialSourceList extends StatefulWidget {
  const PictorialSourceList({
    super.key,
    required this.header,
    required this.padding,
    required this.sliver,
  });

  final List<Widget> header;
  final EdgeInsets padding;
  final Widget sliver;

  @override
  State<PictorialSourceList> createState() => _PictorialSourceListState();
}

class _PictorialSourceListState extends State<PictorialSourceList> {
  final _header = GlobalKey();

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context);
        final pin = constraints.maxHeight > 210 + scale.scale(14) * 8;
        final header = Column(
          key: _header,
          mainAxisSize: MainAxisSize.min,
          children: widget.header,
        );
        return CustomScrollView(
          shrinkWrap: true,
          slivers: [
            if (pin)
              PinnedHeaderSliver(
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(PictorialTheme.groupRadius),
                  ),
                  child: header,
                ),
              )
            else
              SliverToBoxAdapter(child: header),
            SliverPadding(padding: widget.padding, sliver: widget.sliver),
          ],
        );
      },
    ),
  );
}

/// 站源「定制功能」面板。
///
/// 契约与 Legado 登录界面 v2 同构，方便把已有书源搬过来：
///
///   customActionUi(state)                    -> {"rows":[ {...}, ... ]}
///   customAction(action, state, form)        -> {"state":{...}} | {"error":{...}} | {"close":true}
///
/// 行类型：text / password / url / multiline / select / toggle / button / label。
/// 宿主只负责把它们摆出来、收集表单、把动作名回传给模块。
class CustomActionSheet extends StatefulWidget {
  const CustomActionSheet({
    super.key,
    required this.source,
    required this.title,
    this.account = false,
    this.finishOnLogin = false,
  });

  final String source;
  final String title;
  final bool account;
  final bool finishOnLogin;

  static Future<bool?> show(
    BuildContext context, {
    required String source,
    required String title,
    bool account = false,
    bool finishOnLogin = false,
  }) => showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => CustomActionSheet(
      source: source,
      title: title,
      account: account,
      finishOnLogin: finishOnLogin,
    ),
  );

  @override
  State<CustomActionSheet> createState() => _CustomActionSheetState();
}

class _CustomActionSheetState extends State<CustomActionSheet> {
  var _loading = true;
  bool _initialized = false;
  String _error = '';
  String _notice = '';
  List<Map<String, dynamic>> _rows = const [];
  Map<String, dynamic> _state = const {};
  final _values = <String, String>{};
  final _controllers = <String, TextEditingController>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    _load();
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load({bool checkLogin = false}) async {
    setState(() => _loading = true);
    try {
      final repo = AppScope.of(context).repository;
      final res = widget.account
          ? await repo.sourceAccount(widget.source, 'status')
          : await repo.customActionUi(widget.source, state: _state);
      if (!mounted) return;
      if (checkLogin && widget.finishOnLogin && res['loggedIn'] == true) {
        Navigator.of(context).pop(true);
        return;
      }
      _apply(res['ui'] ?? (widget.account ? _basicAccountRows(res) : null));
      setState(() {
        _loading = false;
        _error = '';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Map<String, Object> _basicAccountRows(Map<String, dynamic> status) {
    final fields = <Map<String, Object>>[];
    final keys = <String>{};
    if (status['fields'] case final List declared) {
      for (final item in declared.whereType<Map>()) {
        final key = (item['key'] ?? item['name'])?.toString().trim() ?? '';
        if (key.isEmpty || !keys.add(key)) continue;
        final label = item['label']?.toString().trim() ?? '';
        final type = item['type']?.toString().trim().toLowerCase();
        fields.add({
          'type': switch (type) {
            'password' => 'password',
            'url' => 'url',
            'multiline' => 'multiline',
            _ => 'text',
          },
          'key': key,
          'name': label.isEmpty ? key : label,
          'required': item['required'] != false,
          if (item['hint'] case final String hint) 'hint': hint,
          if (item['maxLength'] case final int maxLength when maxLength > 0)
            'maxLength': maxLength,
        });
      }
    }
    return {
      'rows': [
        if (status['loggedIn'] == true) ...[
          {
            'type': 'label',
            'name': tr('已登录 {0}', [status['name'] ?? status['account'] ?? '']),
          },
          {'type': 'button', 'name': tr('退出登录'), 'action': 'logout'},
        ] else ...[
          if (status['hint'] case final String hint when hint.isNotEmpty)
            {'type': 'label', 'name': hint},
          if (fields.isEmpty) ...[
            {'type': 'text', 'key': 'account', 'name': tr('账号')},
            {'type': 'password', 'key': 'password', 'name': tr('密码')},
          ] else
            ...fields,
          {'type': 'button', 'name': tr('登录'), 'action': 'login'},
        ],
      ],
    };
  }

  void _apply(Object? raw) {
    final map = raw is String
        ? (jsonDecode(raw) as Map?)
        : (raw is Map ? raw : null);
    if (map == null) return;
    final rows = [
      for (final row in map['rows'] as List? ?? const [])
        Map<String, dynamic>.from(row as Map),
    ];
    _values.clear();
    for (final row in rows) {
      final key = row['key'] as String?;
      if (key == null || key.isEmpty) continue;
      final value = (row['value'] ?? row['default'] ?? '').toString();
      _values[key] = value;
      final controller = _controllers.putIfAbsent(
        key,
        () => TextEditingController(text: value),
      );
      if (controller.text != value) controller.text = value;
    }
    _rows = rows;
  }

  Future<void> _run(String action) async {
    if (widget.account && action == 'login') {
      final missing = _rows
          .where(
            (row) =>
                row['required'] == true &&
                (row['key'] is String) &&
                (_values[row['key']] ?? '').trim().isEmpty,
          )
          .firstOrNull;
      if (missing != null) {
        setState(() => _notice = tr('请填写{0}', [missing['name']]));
        return;
      }
    }
    setState(() {
      _loading = true;
      _notice = '';
    });
    try {
      final repo = AppScope.of(context).repository;
      final res = widget.account
          ? await repo.sourceAccount(widget.source, action, payload: _values)
          : await repo.customActionRun(
              widget.source,
              action,
              state: _state,
              form: _values,
            );
      if (!mounted) return;
      final raw = widget.account ? res : res['result'];
      final map = raw is String
          ? (jsonDecode(raw) as Map?)
          : (raw is Map ? raw : null);
      if (map == null) {
        setState(() => _loading = false);
        return;
      }
      if (map['error'] case final error?) {
        final message = error is Map
            ? '${error['message'] ?? error}'
            : '$error';
        setState(() {
          _loading = false;
          _notice = message;
        });
        return;
      }
      final close = map['close'] == true;
      var loggedIn = map['loggedIn'] == true;
      if (widget.finishOnLogin &&
          action != 'logout' &&
          map['loggedIn'] == null &&
          (close || map['ui'] != null)) {
        try {
          final status = await repo.sourceAccount(widget.source, 'status');
          loggedIn = status['loggedIn'] == true;
        } catch (_) {}
      }
      if (!mounted) return;
      if (widget.finishOnLogin && action != 'logout' && loggedIn) {
        Navigator.of(context).pop(true);
        return;
      }
      if (close) {
        Navigator.of(context).pop();
        return;
      }
      if (map['state'] case final state?) {
        _state = Map<String, dynamic>.from(state as Map);
      }
      if (map['ui'] case final ui?) {
        _apply(ui);
        setState(() => _loading = false);
        return;
      }
      // 有 state 变动就重渲染一次
      await _load(checkLogin: action != 'logout');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _notice = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final radius = BorderRadius.vertical(
      top: Radius.circular(pictorial ? PictorialTheme.groupRadius : 24),
    );
    final header = [
      const SizedBox(height: 10),
      Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: colors.outlineVariant,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                maxLines: adaptive ? 2 : null,
                overflow: adaptive ? TextOverflow.ellipsis : null,
                style: pictorial
                    ? theme.appBarTheme.titleTextStyle
                    : theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                tooltip: tr('重新加载'),
              ),
            IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
      if (_notice.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Semantics(
            liveRegion: adaptive,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: adaptive ? 96 : double.infinity,
              ),
              child: SingleChildScrollView(
                child: Text(
                  _notice,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
    const errorPadding = EdgeInsets.fromLTRB(20, 12, 20, 32);
    const formPadding = EdgeInsets.fromLTRB(16, 4, 16, 28);
    final error = _error.isEmpty
        ? null
        : Text(
            tr('加载失败：{0}', [_error]),
            style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
          );
    final rows = [
      if (error == null)
        for (final row in _rows) _row(context, row),
    ];
    final panel = pictorial
        ? PictorialSourceList(
            header: header,
            padding: error != null ? errorPadding : formPadding,
            sliver: error != null
                ? SliverToBoxAdapter(child: error)
                : SliverList.list(children: rows),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ...header,
              Flexible(
                child: error != null
                    ? Padding(
                        padding: errorPadding,
                        child: SingleChildScrollView(child: error),
                      )
                    : ListView(
                        shrinkWrap: true,
                        padding: formPadding,
                        children: rows,
                      ),
              ),
            ],
          );
    final sheet = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      child: OperationSkin.isFrosted(theme)
          ? FrostedSurface(borderRadius: radius, child: panel)
          : DecoratedBox(
              decoration: BoxDecoration(
                color: adaptive ? colors.surfaceContainer : colors.surface,
                borderRadius: radius,
              ),
              child: OperationSkin.isIsle(theme)
                  ? SafeArea(top: false, child: panel)
                  : panel,
            ),
    );
    return pictorial
        ? Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: sheet,
          )
        : sheet;
  }

  Widget _row(BuildContext context, Map<String, dynamic> row) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final type = row['type'] as String? ?? 'text';
    final name = row['name'] as String? ?? '';
    final key = row['key'] as String? ?? '';
    final hint = row['hint'] as String? ?? '';
    switch (type) {
      case 'qr':
        final value = row['value'];
        return value is String && value.isNotEmpty
            ? Center(child: QrCodeView(data: value, size: 176))
            : const SizedBox.shrink();
      case 'label':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(name),
        );
      case 'button':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: FilledButton.tonal(
            style: isle ? IsleTheme.tonalButton(theme.colorScheme) : null,
            onPressed: _loading
                ? null
                : () => _run(row['action'] as String? ?? ''),
            child: Text(name),
          ),
        );
      case 'toggle':
        return SwitchTile(
          title: name,
          subtitle: hint.isEmpty ? null : hint,
          value: _values[key] == 'true',
          onChanged: _loading
              ? null
              : (value) {
                  setState(() => _values[key] = value ? 'true' : 'false');
                  final action = row['action'] as String?;
                  if (action != null && action.isNotEmpty) _run(action);
                },
        );
      case 'select':
        final options = [
          for (final item in row['options'] as List? ?? const []) '$item',
        ];
        final current = _values[key] ?? '';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: DropdownButtonFormField<String>(
            isExpanded: adaptive,
            initialValue: options.contains(current) ? current : null,
            decoration: InputDecoration(
              labelText: name,
              hintText: hint.isEmpty ? null : hint,
              border: pictorial ? null : const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final option in options)
                DropdownMenuItem(
                  value: option,
                  child: Text(
                    option,
                    maxLines: adaptive ? 1 : null,
                    overflow: adaptive ? TextOverflow.ellipsis : null,
                  ),
                ),
            ],
            onChanged: _loading
                ? null
                : (value) => setState(() => _values[key] = value ?? ''),
          ),
        );
      case 'password':
      case 'text':
      case 'url':
      case 'multiline':
      default:
        final controller = _controllers[key];
        if (controller == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: FormTextField(
            controller: controller,
            obscure: type == 'password',
            url: type == 'url',
            multiline: type == 'multiline',
            maxLength: switch (row['maxLength']) {
              final int length when length > 0 => length,
              _ => null,
            },
            decoration: InputDecoration(
              labelText: name,
              hintText: hint.isEmpty ? null : hint,
              border: pictorial ? null : const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (value) => _values[key] = value,
          ),
        );
    }
  }
}
