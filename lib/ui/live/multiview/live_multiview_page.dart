import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app_language.dart';
import '../../../local_store.dart';
import '../live_library.dart';
import 'live_multiview.dart';

class LiveMultiviewPage extends StatefulWidget {
  const LiveMultiviewPage({
    super.key,
    required this.store,
    required this.channels,
    required this.loadMedia,
    this.initialChannel,
    this.capabilities,
    this.playerFactory = defaultLiveMultiviewPlayerFactory,
    this.conflictReason,
    this.onChannelStarted,
    this.allowsChannel,
  });

  final LocalStore store;
  final List<LiveChannel> channels;
  final LiveMultiviewMediaLoader loadMedia;
  final LiveChannel? initialChannel;
  final LiveMultiviewCapabilities? capabilities;
  final LiveMultiviewPlayerFactory playerFactory;
  final LiveMultiviewConflictReason? conflictReason;
  final ValueChanged<LiveChannel>? onChannelStarted;
  final bool Function(LiveChannel channel)? allowsChannel;

  @override
  State<LiveMultiviewPage> createState() => _LiveMultiviewPageState();
}

Future<void> openLiveMultiview(
  BuildContext context, {
  required LocalStore store,
  required List<LiveChannel> channels,
  required LiveMultiviewMediaLoader loadMedia,
  LiveChannel? initialChannel,
  LiveMultiviewCapabilities? capabilities,
  LiveMultiviewPlayerFactory playerFactory = defaultLiveMultiviewPlayerFactory,
  LiveMultiviewConflictReason? conflictReason,
  ValueChanged<LiveChannel>? onChannelStarted,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => LiveMultiviewPage(
        store: store,
        channels: channels,
        loadMedia: loadMedia,
        initialChannel: initialChannel,
        capabilities: capabilities,
        playerFactory: playerFactory,
        conflictReason: conflictReason,
        onChannelStarted: onChannelStarted,
      ),
    ),
  );
}

class _LiveMultiviewPageState extends State<LiveMultiviewPage>
    with WidgetsBindingObserver {
  late final LiveMultiviewController _controller;
  final _focus = FocusNode();
  final _channels = <LiveChannel>[];
  int _focusedSlot = 0;
  int? _expandedSlot;
  double _width = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channels.addAll(_allowedChannels(widget.channels));
    final capabilities = widget.capabilities ?? _defaultCapabilities();
    _controller = LiveMultiviewController(
      access: LiveMultiviewAccess(
        profileEpoch: () => widget.store.profileEpoch,
        locked: () => widget.store.locked,
        allowsSource: widget.store.allowsSource,
        allowsChannel: widget.allowsChannel,
      ),
      loadMedia: widget.loadMedia,
      playerFactory: widget.playerFactory,
      capabilities: capabilities,
      conflictReason: widget.conflictReason,
    );
    widget.store.addListener(_storeChanged);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) {
      unawaited(_controller.setForeground(false));
    }
    final initial = widget.initialChannel;
    if (initial != null &&
        _channels.any((channel) => channel.key == initial.key)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_startChannel(0, initial));
      });
    }
  }

  LiveMultiviewCapabilities _defaultCapabilities() => LiveMultiviewCapabilities(
    maxStreams: Platform.isAndroid || Platform.isIOS ? 2 : 4,
  );

  List<LiveChannel> _allowedChannels(Iterable<LiveChannel> values) {
    final seen = <String>{};
    return [
      for (final channel in values)
        if ((channel.source == importedLiveSource ||
                widget.store.allowsSource(channel.source)) &&
            (widget.allowsChannel?.call(channel) ?? true) &&
            seen.add(channel.key))
          channel,
    ];
  }

  void _storeChanged() {
    _channels
      ..clear()
      ..addAll(_allowedChannels(widget.channels));
    unawaited(_controller.synchronizeAccess());
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(_controller.setForeground(state == AppLifecycleState.resumed));
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && _expandedSlot != null) {
      setState(() => _expandedSlot = null);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp) {
      _moveFocus(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown) {
      _moveFocus(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      unawaited(_chooseChannel(_focusedSlot));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_controller.setAudioSlot(_focusedSlot));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      unawaited(_controller.retrySlot(_focusedSlot));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _moveFocus(int delta) {
    final count = _controller.mode.slotCount;
    setState(() {
      _focusedSlot = (_focusedSlot + delta) % count;
      if (_focusedSlot < 0) _focusedSlot += count;
    });
  }

  Future<void> _chooseChannel(int index) async {
    if (index >= _controller.mode.slotCount) return;
    final used = {
      for (final slot in _controller.slots)
        if (slot.index != index && slot.channel != null) slot.channel!.key,
    };
    final channel = await showLiveMultiviewChannelPicker(
      context,
      channels: _channels.where((channel) => !used.contains(channel.key)),
      current: _controller.slots[index].channel,
    );
    if (!mounted || channel == null) return;
    final started = await _startChannel(index, channel);
    if (!started && mounted && _controller.message.isNotEmpty) {
      _showMessage(_controller.message);
    }
  }

  Future<bool> _startChannel(int index, LiveChannel channel) async {
    final started = await _controller.replaceSlot(index, channel);
    if (mounted && started) widget.onChannelStarted?.call(channel);
    return started;
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _changeMode(LiveMultiviewMode mode) async {
    final changed = await _controller.changeMode(mode, width: _width);
    if (!changed && mounted && _controller.message.isNotEmpty) {
      _showMessage(_controller.message);
    }
    if (mounted) setState(() {});
    if (_expandedSlot != null && _expandedSlot! >= mode.slotCount) {
      setState(() => _expandedSlot = null);
    }
  }

  Widget _modeButton(LiveMultiviewMode mode, String label, IconData icon) {
    final enabled = _controller.supports(mode, width: _width);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: OutlinedButton.icon(
          onPressed: enabled ? () => unawaited(_changeMode(mode)) : null,
          icon: Icon(icon, size: 18),
          label: Text(label),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 10),
            backgroundColor: _controller.mode == mode
                ? Theme.of(context).colorScheme.primaryContainer
                : null,
          ),
        ),
      ),
    );
  }

  Widget _emptySlot(int index, {required bool expanded}) => InkWell(
    onTap: () {
      setState(() => _focusedSlot = index);
      unawaited(_chooseChannel(index));
    },
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .08),
        border: Border.all(
          color: _focusedSlot == index
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).dividerColor,
          width: _focusedSlot == index ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_to_queue_rounded, size: expanded ? 38 : 28),
            const SizedBox(height: 8),
            Text(tr('选择频道')),
          ],
        ),
      ),
    ),
  );

  Widget _slot(int index, {bool expanded = false}) {
    final slot = _controller.slots[index];
    final player = _controller.playerAt(index);
    final channel = slot.channel;
    if (channel == null) return _emptySlot(index, expanded: expanded);
    return InkWell(
      onTap: () => setState(() => _focusedSlot = index),
      onDoubleTap: () =>
          setState(() => _expandedSlot = _expandedSlot == index ? null : index),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black,
          border: Border.all(
            color: _focusedSlot == index
                ? Theme.of(context).colorScheme.primary
                : Colors.transparent,
            width: 2,
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (player != null &&
                  slot.status == LiveMultiviewSlotStatus.playing)
                player.buildView()
              else
                const ColoredBox(color: Colors.black),
              if (slot.status == LiveMultiviewSlotStatus.loading)
                const Center(child: CircularProgressIndicator()),
              if (slot.status == LiveMultiviewSlotStatus.error)
                _errorOverlay(index, slot.error),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _slotHeader(index, channel, slot),
              ),
              if (slot.audioOnly &&
                  slot.status == LiveMultiviewSlotStatus.playing)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .65),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        tr('纯音频'),
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _slotHeader(
    int index,
    LiveChannel channel,
    LiveMultiviewSlotState slot,
  ) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        colors: [Color(0xD9000000), Colors.transparent],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 4, 18),
      child: Row(
        children: [
          Expanded(
            child: Text(
              channel.room.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: slot.muted ? tr('设为主音') : tr('当前主音'),
            onPressed: slot.muted
                ? () => unawaited(_controller.setAudioSlot(index))
                : null,
            icon: Icon(
              slot.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Colors.white,
              size: 18,
            ),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            tooltip: tr('替换频道'),
            onPressed: () => unawaited(_chooseChannel(index)),
            icon: const Icon(
              Icons.swap_horiz_rounded,
              color: Colors.white,
              size: 18,
            ),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            tooltip: tr('移除频道'),
            onPressed: () => unawaited(_controller.clearSlot(index)),
            icon: const Icon(
              Icons.close_rounded,
              color: Colors.white,
              size: 18,
            ),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    ),
  );

  Widget _errorOverlay(int index, String error) => Center(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.signal_wifi_off_rounded, color: Colors.white70),
          const SizedBox(height: 6),
          Text(
            error,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: () => unawaited(_controller.retrySlot(index)),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: Text(tr('重试')),
          ),
        ],
      ),
    ),
  );

  Widget _grid() {
    final expanded = _expandedSlot;
    if (expanded case final index?) {
      return Column(
        children: [
          Expanded(child: _slot(index, expanded: true)),
          const SizedBox(height: 8),
          SizedBox(
            height: 86,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _controller.mode.slotCount,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, item) =>
                  SizedBox(width: 150, child: _slot(item)),
            ),
          ),
        ],
      );
    }
    final count = _controller.mode.slotCount;
    final columns = count <= 1 ? 1 : 2;
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: columns == 1 ? 16 / 9 : 1.55,
      ),
      itemCount: count,
      itemBuilder: (_, index) => _slot(index),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) {
      return LayoutBuilder(
        builder: (context, constraints) {
          _width = constraints.maxWidth;
          if (_controller.mode == LiveMultiviewMode.quad &&
              !_controller.supports(LiveMultiviewMode.quad, width: _width)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) unawaited(_changeMode(LiveMultiviewMode.dual));
            });
          }
          return PopScope(
            canPop: _expandedSlot == null,
            onPopInvokedWithResult: (popped, _) {
              if (!popped && _expandedSlot != null) {
                setState(() => _expandedSlot = null);
              }
            },
            child: Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _handleKey,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr('多画面直播')),
                  actions: [
                    if (_controller.message.isNotEmpty)
                      Tooltip(
                        message: _controller.message,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Icon(Icons.info_outline_rounded),
                        ),
                      ),
                  ],
                ),
                body: SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 2),
                        child: Row(
                          children: [
                            _modeButton(
                              LiveMultiviewMode.single,
                              tr('单画面'),
                              Icons.crop_square_rounded,
                            ),
                            _modeButton(
                              LiveMultiviewMode.dual,
                              tr('双画面'),
                              Icons.view_column_rounded,
                            ),
                            _modeButton(
                              LiveMultiviewMode.quad,
                              tr('四画面'),
                              Icons.grid_view_rounded,
                            ),
                          ],
                        ),
                      ),
                      Expanded(child: _grid()),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

Future<LiveChannel?> showLiveMultiviewChannelPicker(
  BuildContext context, {
  required Iterable<LiveChannel> channels,
  LiveChannel? current,
}) async {
  final values = channels.toList(growable: false);
  if (values.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('没有可用的直播频道'))));
    return null;
  }
  return showDialog<LiveChannel>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('选择频道')),
      contentPadding: const EdgeInsets.symmetric(vertical: 8),
      content: SizedBox(
        width: 420,
        height: (values.length * 58.0).clamp(120.0, 440.0),
        child: ListView.builder(
          itemCount: values.length,
          itemBuilder: (context, index) {
            final channel = values[index];
            return ListTile(
              autofocus: current?.key == channel.key,
              leading: Icon(
                current?.key == channel.key
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
              ),
              title: Text(channel.room.name),
              subtitle: Text(channel.sourceName),
              onTap: () => Navigator.pop(context, channel),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ],
    ),
  );
}
