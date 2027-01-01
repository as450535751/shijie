import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import 'module_debug.dart';
import 'source_controls.dart';

class ModuleEditorPage extends StatefulWidget {
  const ModuleEditorPage({super.key, required this.moduleId});

  final String moduleId;

  @override
  State<ModuleEditorPage> createState() => _ModuleEditorPageState();
}

class _SourceTextController extends TextEditingController {
  TextRange _match = TextRange.empty;

  set match(TextRange value) {
    if (_match == value) return;
    _match = value;
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (!_match.isValid ||
        _match.end > text.length ||
        (_match.start != selection.start || _match.end != selection.end) ||
        (withComposing && value.isComposingRangeValid)) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    return TextSpan(
      style: style,
      children: [
        TextSpan(text: _match.textBefore(text)),
        TextSpan(
          text: _match.textInside(text),
          style: TextStyle(
            backgroundColor: isle
                ? colors.primaryContainer
                : colors.tertiaryContainer,
            color: isle
                ? colors.onPrimaryContainer
                : colors.onTertiaryContainer,
          ),
        ),
        TextSpan(text: _match.textAfter(text)),
      ],
    );
  }
}

class _ModuleEditorPageState extends State<ModuleEditorPage>
    with SingleTickerProviderStateMixin {
  AppRepository get _repository => AppScope.of(context).repository;
  bool get _isle => OperationSkin.isIsle(Theme.of(context));

  final _codeController = _SourceTextController();
  final _manifestController = _SourceTextController();
  final _findController = TextEditingController();
  final _replaceController = TextEditingController();
  final _findFocus = FocusNode();
  final _editorKeys = List.generate(2, (_) => GlobalKey());
  final _undo = List.generate(2, (_) => UndoHistoryController());
  late final _tabs = TabController(length: 2, vsync: this);
  bool _finding = false;
  bool _replacing = false;
  bool _confirming = false;
  bool _loaded = false;
  bool _hasPrevious = false;
  int _file = 0;
  int _match = -1;
  List<RegExpMatch> _matches = const [];

  _SourceTextController get _active =>
      _file == 0 ? _codeController : _manifestController;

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
    _tabs.addListener(_switchFile);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _findFocus.dispose();
    _findController.dispose();
    _replaceController.dispose();
    for (final history in _undo) {
      history.dispose();
    }
    _codeController.dispose();
    _manifestController.dispose();
    super.dispose();
  }

  bool get _dirty =>
      _codeController.text != _codeInitial ||
      _manifestController.text != _manifestInitial;

  void _switchFile() {
    if (_tabs.index == _file) return;
    setState(() {
      _file = _tabs.index;
      _updateMatches();
    });
    if (_finding && _matches.isNotEmpty) _showMatch(0);
  }

  void _openFind() {
    if (!_loaded) return;
    setState(() {
      _finding = true;
      _updateMatches();
    });
    if (_matches.isNotEmpty) _showMatch(_match < 0 ? 0 : _match);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _finding) _findFocus.requestFocus();
    });
  }

  void _closeFind() {
    _codeController.match = TextRange.empty;
    _manifestController.match = TextRange.empty;
    setState(() {
      _finding = false;
      _replacing = false;
      _matches = const [];
      _match = -1;
    });
    _editableIn(
      _editorKeys[_file].currentContext as Element?,
    )?.widget.focusNode.requestFocus();
  }

  void _updateMatches() {
    final query = _findController.text;
    _matches = !_finding || query.isEmpty
        ? const []
        : RegExp(
            RegExp.escape(query),
            caseSensitive: false,
          ).allMatches(_active.text).toList();
    final selection = _active.selection;
    _match = _matches.indexWhere(
      (match) => match.start == selection.start && match.end == selection.end,
    );
  }

  void _findChanged(String _) {
    setState(_updateMatches);
    if (_matches.isEmpty) {
      _active.match = TextRange.empty;
      return;
    }
    final offset = _active.selection.extentOffset;
    final next = _matches.indexWhere((match) => match.start >= offset);
    _showMatch(next < 0 ? 0 : next);
  }

  void _moveMatch(int direction) {
    if (!_finding) {
      _openFind();
      return;
    }
    if (_matches.isEmpty) return;
    final next = _match < 0 && direction < 0
        ? _matches.length - 1
        : (_match + direction) % _matches.length;
    _showMatch(next);
  }

  EditableTextState? _editableIn(Element? element) {
    if (element is StatefulElement && element.state is EditableTextState) {
      return element.state as EditableTextState;
    }
    EditableTextState? editable;
    element?.visitChildren((child) => editable ??= _editableIn(child));
    return editable;
  }

  void _showMatch(int index) {
    final selected = _matches[index];
    final controller = _active;
    final file = _file;
    final selection = TextSelection(
      baseOffset: selected.start,
      extentOffset: selected.end,
    );
    controller.selection = selection;
    controller.match = TextRange(start: selected.start, end: selected.end);
    setState(() => _match = index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || file != _file || controller.selection != selection) {
        return;
      }
      _editableIn(
        _editorKeys[file].currentContext as Element?,
      )?.bringIntoView(selection.extent);
    });
  }

  void _replace({required bool all}) {
    if (_busy || _matches.isEmpty) return;
    final controller = _active;
    final text = controller.text;
    final replacement = _replaceController.text;
    final selected = _matches[_match < 0 ? 0 : _match];
    final buffer = StringBuffer();
    var end = 0;
    for (final match in all ? _matches : [selected]) {
      buffer
        ..write(text.substring(end, match.start))
        ..write(replacement);
      end = match.end;
    }
    buffer.write(text.substring(end));
    final offset = all ? 0 : selected.start + replacement.length;
    controller.value = TextEditingValue(
      text: buffer.toString(),
      selection: TextSelection.collapsed(offset: offset),
    );
    _findChanged(_findController.text);
  }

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
      _hasPrevious = files['hasPrevious'] == 'true';
      _codeInitial = files['code'] ?? '';
      _manifestInitial = files['manifest'] ?? '';
      _codeController.text = _codeInitial;
      _manifestController.text = _manifestInitial;
      _title = _moduleName(_manifestInitial);
      setState(() {
        _loaded = true;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _save() async {
    if (!_loaded || !_dirty || _busy) return;
    final code = _codeController.text;
    final manifest = _manifestController.text;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _repository.moduleWrite(
        widget.moduleId,
        code: code,
        manifest: manifest,
      );
      if (!mounted) return;
      _hasPrevious = true;
      _codeInitial = code;
      _manifestInitial = manifest;
      _title = _moduleName(_manifestInitial);
      setState(() => _busy = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('已保存并重载模块'))));
    } catch (error) {
      if (!mounted) return;
      final colors = Theme.of(context).colorScheme;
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

  Future<void> _restore() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => SourceDialog(
        scrollable: true,
        title: Text(tr('恢复上一版本？')),
        content: Text(_dirty ? tr('当前未保存的编辑会被替换。') : tr('恢复后立即重载站源。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            style: _dirty ? sourceRemovalStyle(context) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('恢复')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _repository.moduleRestore(widget.moduleId);
      if (mounted) await _load();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDiscard() async {
    if (_busy || _confirming) return;
    _confirming = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => SourceDialog(
        scrollable: true,
        title: Text(tr('放弃未保存的修改？')),
        content: Text(tr('修改尚未保存，确定要离开吗？')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(tr('继续编辑')),
          ),
          FilledButton(
            style: sourceRemovalStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(tr('放弃修改')),
          ),
        ],
      ),
    );
    _confirming = false;
    if (discard == true && mounted) Navigator.of(context).pop();
  }

  Widget _editorField(int index, TextEditingController controller) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ExcludeFocus(
      excluding: index != _file,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Material(
          color: colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              _isle ? IsleTheme.groupRadius : 12,
            ),
            side: BorderSide(color: colors.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: TextField(
            key: _editorKeys[index],
            controller: controller,
            undoController: _undo[index],
            readOnly: _busy,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            autocorrect: false,
            enableSuggestions: true,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            keyboardType: TextInputType.multiline,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.45,
            ),
            decoration: const InputDecoration(
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.all(12),
            ),
            onChanged: (_) => setState(_updateMatches),
          ),
        ),
      ),
    );
  }

  Widget _toolbar() => ValueListenableBuilder<UndoHistoryValue>(
    valueListenable: _undo[_file],
    builder: (context, history, _) => Row(
      children: [
        IconButton(
          tooltip: tr('撤销'),
          icon: const Icon(Icons.undo_rounded),
          onPressed: !_busy && history.canUndo ? _undo[_file].undo : null,
        ),
        IconButton(
          tooltip: tr('重做'),
          icon: const Icon(Icons.redo_rounded),
          onPressed: !_busy && history.canRedo ? _undo[_file].redo : null,
        ),
        const Spacer(),
        IconButton(
          tooltip: tr('查找'),
          icon: const Icon(Icons.search_rounded),
          onPressed: _openFind,
        ),
        IconButton(
          tooltip: tr('查找和替换'),
          icon: const Icon(Icons.find_replace_rounded),
          onPressed: () {
            _replacing = true;
            _openFind();
          },
        ),
      ],
    ),
  );

  Widget _searchBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Column(
      children: [
        SourceActionRow(
          stackBelow: 320,
          details: TextField(
            focusNode: _findFocus,
            controller: _findController,
            decoration: InputDecoration(labelText: tr('查找'), isDense: true),
            onChanged: _findChanged,
            onSubmitted: (_) => _moveMatch(1),
          ),
          actions: [
            if (_findController.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  _matches.isEmpty
                      ? tr('无匹配')
                      : '${_match + 1}/${_matches.length}',
                ),
              ),
            IconButton(
              tooltip: tr('上一个'),
              onPressed: _matches.isEmpty ? null : () => _moveMatch(-1),
              icon: const Icon(Icons.keyboard_arrow_up_rounded),
            ),
            IconButton(
              tooltip: tr('下一个'),
              onPressed: _matches.isEmpty ? null : () => _moveMatch(1),
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
            IconButton(
              tooltip: tr('关闭查找'),
              onPressed: _closeFind,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        if (_replacing)
          SourceActionRow(
            stackBelow: 320,
            details: TextField(
              controller: _replaceController,
              decoration: InputDecoration(labelText: tr('替换为'), isDense: true),
              onSubmitted: (_) => _replace(all: false),
            ),
            actions: [
              TextButton(
                onPressed: _busy || _matches.isEmpty
                    ? null
                    : () => _replace(all: false),
                child: Text(tr('替换')),
              ),
              TextButton(
                onPressed: _busy || _matches.isEmpty
                    ? null
                    : () => _replace(all: true),
                child: Text(tr('全部替换')),
              ),
            ],
          ),
      ],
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
          child: Text(_error, style: TextStyle(color: colors.onErrorContainer)),
        ),
      ),
    );
  }

  Widget _errorPage() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _error,
            textAlign: TextAlign.center,
            style: _isle
                ? TextStyle(color: Theme.of(context).colorScheme.error)
                : null,
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            style: _isle
                ? IsleTheme.tonalButton(Theme.of(context).colorScheme)
                : null,
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(tr('重试')),
          ),
        ],
      ),
    ),
  );

  Widget _fileTabs() => TabBar(
    controller: _tabs,
    tabs: [
      Tab(text: _codeController.text == _codeInitial ? 'main.js' : 'main.js •'),
      Tab(
        text: _manifestController.text == _manifestInitial
            ? 'manifest.json'
            : 'manifest.json •',
      ),
    ],
  );

  Widget _statusBar() => ValueListenableBuilder<TextEditingValue>(
    valueListenable: _active,
    builder: (context, value, _) {
      final offset = value.selection.extentOffset;
      String? position;
      if (offset >= 0 && offset <= value.text.length) {
        final before = value.text.substring(0, offset);
        final line = '\n'.allMatches(before).length + 1;
        final column = offset - before.lastIndexOf('\n');
        position = tr('第 {0} 行 · 第 {1} 列', [line, column]);
      }
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: DefaultTextStyle(
          style: theme.textTheme.labelSmall!.copyWith(
            fontSize: _isle ? 13 : null,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [
              if (position != null) Text(position),
              Text(
                _busy
                    ? tr('正在保存…')
                    : _dirty
                    ? tr('有未保存的修改')
                    : tr('已保存'),
                style: _isle && _dirty
                    ? TextStyle(color: theme.colorScheme.primary)
                    : null,
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (!_loaded) return _errorPage();
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 640;
        final tools = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    SizedBox(width: 290, child: _fileTabs()),
                    const Spacer(),
                    SizedBox(width: _isle ? 224 : 204, child: _toolbar()),
                  ],
                ),
              )
            else ...[
              _fileTabs(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: _toolbar(),
              ),
            ],
            const Divider(height: 1),
            if (_finding)
              Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: _searchBar(),
                ),
              ),
            if (_error.isNotEmpty) _errorBanner(),
          ],
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: _isle ? constraints.maxHeight * .6 : double.infinity,
              ),
              child: SingleChildScrollView(primary: false, child: tools),
            ),
            Expanded(
              child: IndexedStack(
                index: _file,
                sizing: StackFit.expand,
                children: [
                  _editorField(0, _codeController),
                  _editorField(1, _manifestController),
                ],
              ),
            ),
            if (constraints.maxHeight >= 250) _statusBar(),
          ],
        );
      },
    );
  }

  Future<void> _debug() async {
    if (_dirty) {
      final choice = await showDialog<bool>(
        context: context,
        builder: (context) => SourceDialog(
          scrollable: true,
          title: Text(tr('调试哪个版本？')),
          content: Text(tr('当前编辑还有未保存的修改。')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('取消')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('调试已保存版本')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('保存并调试')),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      if (choice) {
        await _save();
        if (!mounted || _dirty) return;
      }
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text('${tr('模块调试')} · $_title')),
          body: ModuleDebugPage(moduleId: widget.moduleId),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_dirty && !_busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _confirmDiscard();
    },
    child: Scaffold(
      backgroundColor: _isle
          ? Theme.of(context).colorScheme.surfaceContainerLowest
          : null,
      appBar: AppBar(
        title: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_loaded)
            IconButton(
              tooltip: tr('模块调试'),
              onPressed: _busy ? null : _debug,
              icon: const Icon(Icons.bug_report_outlined),
            ),
          if (_loaded && _hasPrevious)
            IconButton(
              tooltip: tr('恢复上一版本'),
              onPressed: _busy ? null : _restore,
              icon: const Icon(Icons.history),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              style: _isle
                  ? FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    )
                  : null,
              onPressed: !_loaded || !_dirty || _busy ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(tr('保存')),
            ),
          ),
        ],
      ),
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _openFind,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openFind,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
          const SingleActivator(LogicalKeyboardKey.f3): () => _moveMatch(1),
          const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
              _moveMatch(-1),
        },
        child: Focus(autofocus: true, child: _body()),
      ),
    ),
  );
}
