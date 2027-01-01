import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../settings/settings_rows.dart';
import 'focus_ring.dart';

class TelevisionGroupPage extends StatefulWidget {
  const TelevisionGroupPage({
    super.key,
    required this.title,
    required this.labels,
    required this.index,
    required this.onSelected,
    required this.editing,
    required this.searching,
    required this.onBack,
    required this.header,
    required this.child,
  }) : assert(index >= 0 && index < labels.length);

  final String title;
  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelected;
  final bool editing;
  final bool searching;
  final bool Function() onBack;
  final Widget header;
  final Widget child;

  @override
  State<TelevisionGroupPage> createState() => _TelevisionGroupPageState();
}

class _TelevisionGroupPageState extends State<TelevisionGroupPage> {
  late final _groups = [for (final _ in widget.labels) FocusNode()];
  final _detail = GlobalKey<_TelevisionContentState>();
  bool _inDetail = false;

  @override
  void dispose() {
    for (final node in _groups) {
      node.dispose();
    }
    super.dispose();
  }

  void _back() {
    if (!widget.onBack()) revealFocus(_groups[widget.index]);
  }

  void _select(int index) {
    if (index != widget.index) widget.onSelected(index);
  }

  Widget _groupList() => FocusScope(
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowRight) {
        return KeyEventResult.ignored;
      }
      _detail.currentState?.enter();
      return KeyEventResult.handled;
    },
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(televisionInset + 8, 27, 12, 0),
          child: SizedBox(
            height: 48,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.title,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.fromLTRB(televisionInset, 8, 16, 27),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 4,
              children: [
                for (final (index, label) in widget.labels.indexed)
                  SettingsGroupItem(
                    label: label,
                    selected: index == widget.index,
                    focusNode: _groups[index],
                    autofocus:
                        index == widget.index &&
                        ModalRoute.isCurrentOf(context) == true,
                    onFocus: () => _select(index),
                    onTap: () {
                      if (index == widget.index) {
                        _detail.currentState?.enter();
                      } else {
                        revealFocus(_groups[index]);
                        _select(index);
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_inDetail && !widget.editing && !widget.searching,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (MediaQuery.sizeOf(context).width * .25).clamp(208, 280),
              child: _groupList(),
            ),
            Expanded(
              child: TelevisionContent(
                key: _detail,
                editing: widget.editing,
                onFocusChange: (value) {
                  if (value != _inDetail) setState(() => _inDetail = value);
                },
                onExitLeft: _back,
                fallback: _groups[widget.index],
                header: widget.header,
                child: KeyedSubtree(
                  key: ValueKey(widget.index),
                  child: widget.child,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class TelevisionContent extends StatefulWidget {
  const TelevisionContent({
    super.key,
    required this.header,
    required this.child,
    required this.editing,
    this.fallback,
    this.onFocusChange,
    this.onExitLeft,
  });

  final Widget header;
  final Widget child;
  final bool editing;
  final FocusNode? fallback;
  final ValueChanged<bool>? onFocusChange;
  final VoidCallback? onExitLeft;

  @override
  State<TelevisionContent> createState() => _TelevisionContentState();
}

class _TelevisionContentState extends State<TelevisionContent> {
  final _scope = FocusScopeNode(debugLabel: 'tv-content');
  final _body = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void initState() {
    super.initState();
    _scope.addListener(_repairFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == true) _repairFocus();
  }

  @override
  void didUpdateWidget(TelevisionContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editing != widget.editing && _scope.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scope.hasFocus && !_body.hasFocus) enter();
      });
    }
  }

  @override
  void dispose() {
    _scope.dispose();
    _body.dispose();
    super.dispose();
  }

  void _repairFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scope.hasPrimaryFocus ||
          widget.fallback == null && !_scope.hasFocus) {
        enter();
      }
    });
  }

  void enter() {
    if (ModalRoute.isCurrentOf(context) != true) return;
    final previous = _scope.focusedChild;
    final body = _body.traversalDescendants;
    if (previous != null && body.contains(previous)) {
      revealFocus(previous);
      return;
    }
    final target =
        ReadingOrderTraversalPolicy.sort(body).firstOrNull ??
        ReadingOrderTraversalPolicy.sort(
          _scope.traversalDescendants,
        ).firstOrNull ??
        widget.fallback;
    if (target != null) revealFocus(target);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (widget.onExitLeft == null ||
        event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || !focus.focusInDirection(TraversalDirection.left)) {
      widget.onExitLeft!();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => FocusScope(
    node: _scope,
    onFocusChange: widget.onFocusChange,
    onKeyEvent: _onKey,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 27), child: widget.header),
        Expanded(
          child: Focus(focusNode: _body, child: widget.child),
        ),
      ],
    ),
  );
}
