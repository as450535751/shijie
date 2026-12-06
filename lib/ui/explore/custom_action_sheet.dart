import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/operation_skin.dart';
import '../widgets/form_text_field.dart';
import '../widgets/qr_code_view.dart';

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
            'name': '已登录 ${status['name'] ?? status['account'] ?? ''}',
          },
          {'type': 'button', 'name': '退出登录', 'action': 'logout'},
        ] else ...[
          if (status['hint'] case final String hint when hint.isNotEmpty)
            {'type': 'label', 'name': hint},
          if (fields.isEmpty) ...[
            {'type': 'text', 'key': 'account', 'name': '账号'},
            {'type': 'password', 'key': 'password', 'name': '密码'},
          ] else
            ...fields,
          {'type': 'button', 'name': '登录', 'action': 'login'},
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
        setState(() => _notice = '请填写${missing['name']}');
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
    const radius = BorderRadius.vertical(top: Radius.circular(24));
    final panel = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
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
                  style: theme.textTheme.titleLarge?.copyWith(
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
                  tooltip: '重新加载',
                ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        if (_notice.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              _notice,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
            ),
          ),
        Flexible(
          child: _error.isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                  child: Text(
                    '加载失败：$_error',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.error,
                    ),
                  ),
                )
              : ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                  children: [for (final row in _rows) _row(context, row)],
                ),
        ),
      ],
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      child: OperationSkin.isFrosted(theme)
          ? FrostedSurface(borderRadius: radius, child: panel)
          : DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: radius,
              ),
              child: panel,
            ),
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> row) {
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
            onPressed: _loading
                ? null
                : () => _run(row['action'] as String? ?? ''),
            child: Text(name),
          ),
        );
      case 'toggle':
        return SwitchListTile(
          title: Text(name),
          subtitle: hint.isEmpty ? null : Text(hint),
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
            initialValue: options.contains(current) ? current : null,
            decoration: InputDecoration(
              labelText: name,
              hintText: hint.isEmpty ? null : hint,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final option in options)
                DropdownMenuItem(value: option, child: Text(option)),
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
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (value) => _values[key] = value,
          ),
        );
    }
  }
}
