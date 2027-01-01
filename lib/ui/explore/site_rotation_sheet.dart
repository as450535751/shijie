import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

class _Candidate {
  const _Candidate(this.origin);
  final String origin;
}

class SiteRotationSheet extends StatefulWidget {
  const SiteRotationSheet({super.key, required this.site});
  final SourceSite site;

  static Future<void> show(BuildContext context, SourceSite site) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => SiteRotationSheet(site: site),
      );

  @override
  State<SiteRotationSheet> createState() => _SiteRotationSheetState();
}

class _SiteRotationSheetState extends State<SiteRotationSheet> {
  final _publish = TextEditingController();
  final _manual = TextEditingController();
  final _candidates = <_Candidate>[];
  final _probing = <String>{};
  AppRepository? _openedWith;
  Object? _admin;
  ModuleSiteRecovery? _recovery;
  String _current = '';
  String _error = '';
  String _recoveryError = '';
  var _loading = false;
  var _manualBusy = false;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _currentAdmin =>
      _admin != null &&
      identical(_openedWith, _repository) &&
      _admin == _repository.siteRecoveryAdminKey;

  bool get _busy => _loading || _manualBusy;

  String _normalize(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return trimmed;
    return trimmed.contains('://') ? trimmed : 'https://$trimmed';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_openedWith != null) return;
    _openedWith = _repository;
    _admin = _repository.siteRecoveryAdminKey;
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _publish.dispose();
    _manual.dispose();
    super.dispose();
  }

  void _applyStatus(ModuleSiteStatus status) {
    _recovery = status.autoSiteRecovery;
    _current = status.site.isNotEmpty
        ? status.site
        : _recovery?.activeSite ?? '';
    if (status.publishPage.trim().isNotEmpty && _publish.text.isEmpty) {
      _publish.text = status.publishPage;
    }
    _error = '';
    _recoveryError = '';
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final result = await _repository.moduleSite(widget.site.id, 'siteStatus');
      if (!mounted) return;
      setState(() => _applyStatus(ModuleSiteStatus.fromJson(result)));
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setRecovery(ModuleSiteRecovery shown, bool enabled) async {
    if (_busy ||
        _probing.isNotEmpty ||
        !identical(_recovery, shown) ||
        enabled == shown.enabled ||
        (enabled && shown.pinned)) {
      return;
    }
    if (!_currentAdmin) {
      setState(() => _recoveryError = tr('用户已切换，请重新操作'));
      return;
    }
    setState(() {
      _loading = true;
      _recoveryError = '';
    });
    try {
      final result = await _repository.setModuleSiteRecovery(
        widget.site.id,
        enabled: enabled,
        policyId: shown.policyId,
      );
      if (!mounted) return;
      final status = ModuleSiteStatus.fromJson(result);
      final saved = status.autoSiteRecovery;
      if (!_currentAdmin ||
          saved?.confirms(shown, requested: enabled) != true) {
        throw AppFailure(tr('无法确认自动换址设置，请重新打开换源面板'));
      }
      setState(() => _applyStatus(status));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _recoveryError = _currentAdmin
            ? tr('无法确认自动换址设置，请重新打开换源面板')
            : tr('用户已切换，请重新操作');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _manualResult(
    Map<String, dynamic> result,
    String fallback,
  ) async {
    final supported = _recovery != null;
    setState(() {
      _current = result['site'] as String? ?? fallback;
      _recovery = null;
      _recoveryError = '';
    });
    if (supported) await _refresh();
  }

  Future<void> _publishDiscovery() async {
    final publish = _publish.text.trim();
    if (publish.isEmpty) {
      setState(() => _error = tr('先填发布页地址'));
      return;
    }
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final result = await _repository.moduleSite(
        widget.site.id,
        'sitePublication',
        url: _normalize(publish),
      );
      if (!mounted) return;
      final sites = (result['sites'] as List? ?? const [])
          .whereType<String>()
          .map(_Candidate.new)
          .toList();
      setState(() {
        _candidates
          ..clear()
          ..addAll(sites);
      });
      if (sites.isEmpty) {
        setState(() => _error = tr('没从发布页抓到可用域名'));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<Map<String, dynamic>> _probe(String origin) async {
    _probing.add(origin);
    if (mounted) setState(() {});
    try {
      final result = await _repository.moduleSite(
        widget.site.id,
        'siteProbe',
        url: origin,
      );
      return result;
    } catch (error) {
      return {'site': origin, 'ok': false, 'error': '$error'};
    } finally {
      _probing.remove(origin);
      if (mounted) setState(() {});
    }
  }

  Future<void> _activate(String origin) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final result = await _repository.moduleSite(
        widget.site.id,
        'siteActivate',
        url: origin,
      );
      if (!mounted) return;
      await _manualResult(result, origin);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _manualSubmit() async {
    final manual = _manual.text.trim();
    if (manual.isEmpty) {
      setState(() => _error = tr('先填域名'));
      return;
    }
    setState(() {
      _manualBusy = true;
      _error = '';
    });
    try {
      final probe = await _probe(_normalize(manual));
      if (!mounted) return;
      if (probe['ok'] != true) {
        setState(() => _error = probe['error']?.toString() ?? tr('域名未通过校验'));
        return;
      }
      await _activate(_normalize(manual));
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _manualBusy = false);
    }
  }

  Future<void> _reset() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final result = await _repository.moduleSite(widget.site.id, 'siteReset');
      if (!mounted) return;
      await _manualResult(result, '');
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String get _siteLabel {
    final recovery = _recovery;
    if (recovery != null) {
      if (recovery.pinned) return tr('手动固定：{0}', [_current]);
      if (_current.isEmpty) return tr('当前使用模块默认站点');
      if (recovery.activeSite == _current) return tr('自动选择：{0}', [_current]);
    }
    return _current.isEmpty
        ? tr('当前未启用自定域名，按模块清单访问')
        : '${tr('当前域名')}：$_current';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final text = theme.textTheme;
    final panel = Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 640),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${widget.site.name} · ${tr('换源')}',
                        style: text.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: isle ? 21 : 17,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  _siteLabel,
                  style: text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (_recovery case final recovery?) ...[
                  const SizedBox(height: 10),
                  Text(recovery.disclosure, style: text.bodySmall),
                  FocusRing(
                    radius: 12,
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: recovery.enabled,
                      title: Text(tr('允许自动换址')),
                      onChanged:
                          _busy ||
                              _probing.isNotEmpty ||
                              !_currentAdmin ||
                              (recovery.pinned && !recovery.enabled)
                          ? null
                          : (value) => _setRecovery(recovery, value),
                    ),
                  ),
                  if (recovery.pinned)
                    Text(
                      tr('域名已手动固定。请先在「换源」中恢复默认域名，再开启自动换址。'),
                      style: text.bodySmall,
                    )
                  else if (recovery.enabled)
                    Text(tr('手动确认域名会暂停自动换址。'), style: text.bodySmall),
                  if (_recoveryError.isNotEmpty)
                    Text(
                      _recoveryError,
                      style: text.bodySmall?.copyWith(color: colors.error),
                    ),
                ],
                const SizedBox(height: 14),
                FormTextField(
                  controller: _publish,
                  url: true,
                  decoration: InputDecoration(
                    hintText: tr('发布页地址'),
                    labelText: tr('发布页地址'),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    style: isle ? IsleTheme.tonalButton(colors) : null,
                    onPressed: _busy ? null : _publishDiscovery,
                    icon: const Icon(Icons.travel_explore_rounded),
                    label: Text(tr('获取发布页域名')),
                  ),
                ),
                if (_candidates.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    tr('选择并确认域名'),
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final candidate in _candidates) _candidateRow(candidate),
                ],
                const SizedBox(height: 14),
                FormTextField(
                  controller: _manual,
                  url: true,
                  decoration: InputDecoration(
                    hintText: tr('例如 example.com'),
                    labelText: tr('手动填写域名'),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    style: isle ? IsleTheme.tonalButton(colors) : null,
                    onPressed: _busy ? null : _manualSubmit,
                    icon: const Icon(Icons.verified_outlined),
                    label: Text(tr('测速并启用')),
                  ),
                ),
                if (_current.isNotEmpty ||
                    _recovery?.pinned == true ||
                    _recovery?.enabled == true) ...[
                  const SizedBox(height: 8),
                  if (_recovery != null)
                    Text(
                      tr('恢复默认会清除手动固定和自动选择的地址，并关闭自动换址。'),
                      style: text.bodySmall,
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _reset,
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: Text(tr('恢复默认域名')),
                    ),
                  ),
                ],
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error,
                    style: text.bodySmall?.copyWith(color: colors.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    const radius = BorderRadius.vertical(top: Radius.circular(22));
    return OperationSkin.isFrosted(theme)
        ? FrostedSurface(borderRadius: radius, child: panel)
        : DecoratedBox(
            decoration: BoxDecoration(
              color: isle ? colors.surfaceContainer : colors.surface,
              borderRadius: radius,
            ),
            child: panel,
          );
  }

  Widget _candidateRow(_Candidate candidate) {
    final probing = _probing.contains(candidate.origin);
    final selected = _current == candidate.origin;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              candidate.origin,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          IconButton(
            tooltip: tr('测速'),
            onPressed: probing || _busy
                ? null
                : () async {
                    final probe = await _probe(candidate.origin);
                    if (!mounted) return;
                    final ok = probe['ok'] == true;
                    final latency = probe['latencyMs'];
                    setState(() {
                      if (ok) {
                        _error = '';
                      } else {
                        _error = probe['error']?.toString() ?? tr('域名未通过校验');
                      }
                    });
                    if (ok) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            '${candidate.origin} · ${latency ?? 0} ms',
                          ),
                        ),
                      );
                    }
                  },
            icon: probing
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.speed_rounded),
          ),
          IconButton(
            tooltip: tr('启用'),
            onPressed: _busy ? null : () => _activate(candidate.origin),
            icon: Icon(
              isle && selected
                  ? Icons.check_circle_rounded
                  : Icons.check_circle_outline_rounded,
              color: selected ? Theme.of(context).colorScheme.primary : null,
            ),
          ),
        ],
      ),
    );
  }
}
