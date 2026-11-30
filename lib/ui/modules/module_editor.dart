import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../app_scope.dart';

class ModuleEditorPage extends StatefulWidget {
  const ModuleEditorPage({super.key, required this.moduleId});

  final String moduleId;

  @override
  State<ModuleEditorPage> createState() => _ModuleEditorPageState();
}

class _ModuleEditorPageState extends State<ModuleEditorPage> {
  AppRepository get _repository => AppScope.of(context).repository;

  final _codeController = TextEditingController();
  final _manifestController = TextEditingController();
  var _codeInitial = '';
  var _manifestInitial = '';
  var _title = '';
  var _loading = true;
  var _busy = false;
  var _error = '';

  @override
  void initState() {
    super.initState();
    _title = widget.moduleId;
    _load();
  }

  @override
  void dispose() {
    _codeController.dispose();
    _manifestController.dispose();
    super.dispose();
  }

  bool get _dirty =>
      _codeController.text != _codeInitial ||
      _manifestController.text != _manifestInitial;

  String _moduleName(String manifest) {
    try {
      final decoded = jsonDecode(manifest);
      if (decoded is Map<String, dynamic>) {
        final name = decoded['name'];
        if (name is String && name.trim().isNotEmpty) return name.trim();
      }
    } catch (_) {}
    return widget.moduleId;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final files = await _repository.moduleRead(widget.moduleId);
      if (!mounted) return;
      _codeInitial = files['code'] ?? '';
      _manifestInitial = files['manifest'] ?? '';
      _codeController.text = _codeInitial;
      _manifestController.text = _manifestInitial;
      _title = _moduleName(_manifestInitial);
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final colors = Theme.of(context).colorScheme;
    try {
      await _repository.moduleWrite(
        widget.moduleId,
        code: _codeController.text,
        manifest: _manifestController.text,
      );
      if (!mounted) return;
      _codeInitial = _codeController.text;
      _manifestInitial = _manifestController.text;
      _title = _moduleName(_manifestInitial);
      setState(() => _busy = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已保存并重载模块')));
    } catch (error) {
      if (!mounted) return;
      final message = '$error';
      setState(() {
        _busy = false;
        _error = message;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message, style: TextStyle(color: colors.onError)),
          backgroundColor: colors.error,
        ),
      );
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃未保存的修改？'),
        content: const Text('修改尚未保存，确定要离开吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('放弃修改'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.of(context).pop();
  }

  Widget _editorField(TextEditingController controller) => Padding(
    padding: const EdgeInsets.all(12),
    child: TextField(
      controller: controller,
      maxLines: null,
      expands: true,
      keyboardType: TextInputType.multiline,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      decoration: const InputDecoration(
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.all(12),
      ),
      onChanged: (_) => setState(() {}),
    ),
  );

  Widget _errorBanner() {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            _error,
            style: TextStyle(color: colors.onErrorContainer),
          ),
        ),
      ),
    );
  }

  Widget _errorPage() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重试'),
          ),
        ],
      ),
    ),
  );

  Widget _body() {
    final colors = Theme.of(context).colorScheme;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error.isNotEmpty && _codeInitial.isEmpty && _manifestInitial.isEmpty) {
      return _errorPage();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Material(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '常见改动：替换 baseUrl / siteSeeds 里的域名、在 categories 数组里加分类；改完保存即热重载。',
                style: TextStyle(
                  color: colors.onSecondaryContainer,
                  fontSize: 13,
                ),
              ),
            ),
          ),
        ),
        if (_error.isNotEmpty) _errorBanner(),
        Expanded(
          child: DefaultTabController(
            length: 2,
            child: Column(
              children: [
                const TabBar(
                  tabs: [
                    Tab(text: 'main.js'),
                    Tab(text: 'manifest.json'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _editorField(_codeController),
                      _editorField(_manifestController),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_dirty,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _confirmDiscard();
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              onPressed: _loading || _busy ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('保存'),
            ),
          ),
        ],
      ),
      body: _body(),
    ),
  );
}
