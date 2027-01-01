part of 'live_settings.dart';

const _toolStyle = TextStyle(
  fontSize: 12,
  height: 1.25,
  letterSpacing: 0,
  fontWeight: FontWeight.w500,
);

class _Home extends StatelessWidget {
  const _Home({
    required this.layout,
    required this.settings,
    required this.restore,
    required this.onOpen,
    required this.onTool,
  });

  final _Layout layout;
  final LiveSettings settings;
  final _Page restore;
  final ValueChanged<_Page> onOpen;
  final ValueChanged<LiveTool> onTool;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final tools = settings.tools;
      final sizes = [
        for (final tool in tools) layout.measure(tr(tool.label), _toolStyle),
      ];
      final widths = [
        for (final size in sizes)
          math.max(layout.tapWidth.toInt(), size.width.ceil() + 2),
      ];
      final rows = _toolRows(widths);
      final height = math.max(
        64.0,
        sizes.fold(0.0, (h, size) => math.max(h, size.height)) + 43,
      );
      final pinned =
          rows.length == 1 &&
          widths.every((width) => width <= layout.width) &&
          bounds.maxHeight - height >= 100;
      final shortcuts = _shortcuts(rows, widths);
      final scroll = SingleChildScrollView(
        key: const PageStorageKey(_Page.home),
        primary: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _fit(context),
            if (settings.videoZoom case final zoom?)
              VideoZoomSlider(zoom: zoom),
            ..._options(context),
            if (!pinned && tools.isNotEmpty) shortcuts,
          ],
        ),
      );
      if (!pinned) return scroll;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(child: scroll),
          shortcuts,
        ],
      );
    },
  );

  Widget _fit(BuildContext context) {
    final colors = layout.colors;
    final fill = Theme.of(context).filledButtonTheme.style;
    final background = layout.neutral
        ? colors.primaryContainer
        : fill?.backgroundColor?.resolve({}) ?? colors.primary;
    final foreground = layout.neutral
        ? colors.onPrimaryContainer
        : fill?.foregroundColor?.resolve({}) ?? colors.onPrimary;
    final choices = {
      BoxFit.contain: tr('适应'),
      BoxFit.cover: tr('裁切'),
      BoxFit.fill: tr('拉伸'),
    };
    final name = tr('画面比例');
    final title = Text(
      name,
      style: _bodyStyle.copyWith(color: colors.onSurface),
    );
    final minWidth = choices.values.fold(
      layout.tapWidth,
      (w, text) => math.max(w, layout.measure(text, _choiceStyle).width + 12),
    );
    final segmentsWidth = minWidth * choices.length;
    final stacked =
        layout.measure(name, _bodyStyle).width + 14 + segmentsWidth >
        layout.width;
    final vertical = segmentsWidth > layout.width;
    Widget segment(BoxFit fit, String label) {
      final selected = settings.fit == fit;
      return Stack(
        children: [
          Positioned.fill(
            left: 3,
            right: 3,
            top: 6,
            bottom: 6,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              decoration: BoxDecoration(
                color: selected ? background : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          _Action(
            label: tr('画面比例 · {0}', [label]),
            selected: selected,
            autofocus: selected && restore == _Page.home,
            height: layout.tapHeight,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            onTap: () => settings.onFit(fit),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: _choiceStyle.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? foreground : colors.onSurface,
              ),
            ),
          ),
        ],
      );
    }

    final buttons = [
      for (final entry in choices.entries) segment(entry.key, entry.value),
    ];
    final group = Stack(
      children: [
        Positioned.fill(
          top: 3,
          bottom: 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: layout.controlColor,
              borderRadius: BorderRadius.circular(11),
            ),
          ),
        ),
        if (vertical)
          Column(mainAxisSize: MainAxisSize.min, children: buttons)
        else
          Row(
            children: [for (final button in buttons) Expanded(child: button)],
          ),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(vertical: (52 - layout.tapHeight) / 2),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [title, const SizedBox(height: 4), group],
            )
          : Row(
              spacing: 14,
              children: [
                title,
                Expanded(child: group),
              ],
            ),
    );
  }

  List<Widget> _options(BuildContext context) {
    final mode = settings.selectedEnhancement;
    final minutes = settings.sleepMinutes;
    final sleep = minutes == 0 ? tr('未设置') : tr('{0} 分钟', [minutes]);
    final entries = [
      if (settings.onEnhancement != null)
        _Option(
          title: tr('画质增强'),
          value: _shortMode(mode),
          description: '${tr('直播画质增强')} · ${mode.label}',
          active: mode != VideoEnhancement.off,
          autofocus: restore == _Page.enhancement,
          onTap: () => onOpen(_Page.enhancement),
        ),
      _Option(
        title: tr('定时关闭'),
        value: sleep,
        description: '${tr('定时关闭')} · $sleep',
        active: minutes > 0,
        autofocus: restore == _Page.timer,
        onTap: () => onOpen(_Page.timer),
      ),
      _Option(
        title: tr('后台音频'),
        active: settings.backgroundAudio,
        onTap: () => settings.onBackgroundAudio(!settings.backgroundAudio),
      ),
      if (settings.onSuperChat case final change?)
        _Option(
          title: tr('超级留言'),
          active: settings.superChat,
          onTap: () => change(!settings.superChat),
        ),
    ];
    bool fits(List<_Option> group, {bool inline = false}) {
      final width = (layout.width - group.length + 1) / group.length;
      for (final (i, item) in group.indexed) {
        if (width < layout.tapWidth ||
            item.minWidth(layout, inline) +
                    _padding(i, group.length).horizontal >
                width) {
          return false;
        }
      }
      return true;
    }

    if (entries.length <= 3 && fits(entries)) {
      return [_optionRow(context, entries, height: 64)];
    }
    final first = entries.take(2).toList();
    final rest = entries.skip(2).toList();
    if (rest.isNotEmpty && fits(first)) {
      final inline = fits(rest, inline: true);
      if (inline || fits(rest)) {
        return [
          _optionRow(context, first, height: 56),
          _optionRow(context, rest, height: inline ? 48 : 56, inline: inline),
        ];
      }
    }
    return [
      for (final item in entries)
        _optionRow(
          context,
          [item],
          height: 50,
          inline: fits([item], inline: true),
        ),
    ];
  }

  EdgeInsetsDirectional _padding(int index, int count) =>
      EdgeInsetsDirectional.fromSTEB(
        index == 0 ? 0 : 8,
        4,
        index == count - 1 ? 0 : 8,
        4,
      );

  Widget _optionRow(
    BuildContext context,
    List<_Option> entries, {
    required double height,
    bool inline = false,
  }) => _divided(
    IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, item) in entries.indexed) ...[
            if (index > 0)
              VerticalDivider(
                width: 1,
                thickness: 1,
                indent: 12,
                endIndent: 12,
                color: layout.colors.outlineVariant,
              ),
            Expanded(
              child: item.build(
                context,
                layout,
                height,
                _padding(index, entries.length),
                inline,
              ),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _divided(Widget child) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: layout.colors.outlineVariant)),
    ),
    child: child,
  );

  List<List<int>> _toolRows(List<int> widths) {
    final count = widths.length;
    for (var n = 1; n <= count; n++) {
      final rows = <List<int>>[];
      var start = 0;
      for (var i = 0; i < n; i++) {
        final length = count ~/ n + (i < count % n ? 1 : 0);
        final row = List.generate(length, (j) => start + j);
        if (length > 1 &&
            row.fold(0, (sum, j) => sum + widths[j]) > layout.width) {
          break;
        }
        rows.add(row);
        start += length;
      }
      if (rows.length == n) return rows;
    }
    return [];
  }

  Widget _shortcuts(List<List<int>> rows, List<int> widths) {
    Widget row(List<int> indices) {
      final equal = indices.every(
        (i) => widths[i] * indices.length <= layout.width,
      );
      return Row(
        children: [
          for (final i in indices)
            Expanded(
              key: ValueKey(settings.tools[i]),
              flex: equal ? 1 : widths[i],
              child: _tool(settings.tools[i]),
            ),
        ],
      );
    }

    return _divided(
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: rows.map(row).toList(),
        ),
      ),
    );
  }

  Widget _tool(LiveTool tool) {
    const red = Color(0xFFFF7674);
    final foreground = tool == LiveTool.stop ? red : layout.colors.onSurface;
    final options = tool == LiveTool.record || tool == LiveTool.stop
        ? settings.onRecordingOptions
        : null;
    return _Action(
      label: tr(tool.tooltip),
      onTap: () => onTool(tool),
      onLongPress: options,
      hint: options == null ? null : tr('长按打开定时录制和录制中心'),
      height: 56,
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tool == LiveTool.record || tool == LiveTool.stop)
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(width: 1.6, color: red),
              ),
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: red,
                  borderRadius: BorderRadius.circular(
                    tool == LiveTool.stop ? 2 : 5,
                  ),
                ),
              ),
            )
          else
            Icon(tool.icon, size: 22, color: foreground),
          const SizedBox(height: 5),
          Text(
            tr(tool.label),
            textAlign: TextAlign.center,
            style: _toolStyle.copyWith(color: foreground),
          ),
        ],
      ),
    );
  }
}

class _Option {
  const _Option({
    required this.title,
    required this.active,
    required this.onTap,
    this.value,
    this.description,
    this.autofocus = false,
  });

  final String title;
  final String? value;
  final String? description;
  final bool active;
  final bool autofocus;
  final VoidCallback onTap;

  double minWidth(_Layout layout, bool inline) {
    final caption = layout
        .measure(title, inline ? _bodyStyle : _captionStyle)
        .width;
    final content = value == null
        ? 48.0
        : layout.measure(value!, _bodyStyle).width + 16;
    return inline ? caption + 6 + content : math.max(caption, content);
  }

  Widget build(
    BuildContext context,
    _Layout layout,
    double height,
    EdgeInsetsGeometry padding,
    bool inline,
  ) {
    final colors = layout.colors;
    final caption = Text(
      title,
      style: inline
          ? _bodyStyle.copyWith(color: colors.onSurface)
          : _captionStyle.copyWith(color: colors.onSurfaceVariant),
    );
    final content = value == null
        ? _switch(context, colors)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  value!,
                  style: _bodyStyle.copyWith(
                    color: active ? colors.primary : colors.onSurface,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
            ],
          );
    return _Action(
      key: ValueKey(title),
      label: description ?? title,
      onTap: onTap,
      autofocus: autofocus,
      toggled: value == null ? active : null,
      height: height,
      padding: padding,
      child: inline
          ? Row(
              spacing: 6,
              children: [
                Expanded(child: caption),
                content,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: 3,
              children: [
                caption,
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: content,
                ),
              ],
            ),
    );
  }

  Widget _switch(BuildContext context, ColorScheme colors) {
    final theme = Theme.of(context).switchTheme;
    final states = <WidgetState>{if (active) WidgetState.selected};
    return AnimatedContainer(
      width: 48,
      height: 28,
      padding: const EdgeInsets.all(2),
      alignment: active
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      duration: Motion.of(context, Motion.short),
      decoration: BoxDecoration(
        color:
            theme.trackColor?.resolve(states) ??
            (active ? colors.primary : colors.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color:
              theme.thumbColor?.resolve(states) ??
              (active ? colors.onPrimary : colors.onSurface),
        ),
        child: const SizedBox.square(dimension: 24),
      ),
    );
  }
}
