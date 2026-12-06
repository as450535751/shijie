import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/operation_skin.dart';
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
  String _current = '';
  String _error = '';
  var _loading = false;
  var _manualBusy = false;

  AppRepository get _repository => AppScope.of(context).repository;

  String _normalize(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return trimmed;
    return trimmed.contains('://') ? trimmed : 'https://$trimmed';
  }

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _publish.dispose();
    _manual.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final result = await _repository.moduleSite(widget.site.id, 'siteStatus');
      if (!mounted) return;
      setState(() {
        _current = (result['site'] as String?) ?? '';
        final publish = (result['publishPage'] as String?) ?? '';
        if (publish.trim().isNotEmpty && _publish.text.isEmpty) {
          _publish.text = publish;
        }
        _error = '';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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
      setState(() => _current = (result['site'] as String?) ?? origin);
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
      await _repository.moduleSite(widget.site.id, 'siteReset');
      if (!mounted) return;
      setState(() => _current = '');
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
                          fontSize: 17,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('关闭'),
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  _current.isEmpty
                      ? tr('当前未启用自定域名，按模块清单访问')
                      : '${tr('当前域名')}：$_current',
                  style: text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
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
                    onPressed: _loading ? null : _publishDiscovery,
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
                    onPressed: _manualBusy || _loading ? null : _manualSubmit,
                    icon: const Icon(Icons.verified_outlined),
                    label: Text(tr('测速并启用')),
                  ),
                ),
                if (_current.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _loading ? null : _reset,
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
              color: colors.surface,
              borderRadius: radius,
            ),
            child: panel,
          );
  }

  Widget _candidateRow(_Candidate candidate) {
    final probing = _probing.contains(candidate.origin);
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
            onPressed: probing || _loading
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
            onPressed: _loading ? null : () => _activate(candidate.origin),
            icon: Icon(
              Icons.check_circle_outline_rounded,
              color: _current == candidate.origin
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
