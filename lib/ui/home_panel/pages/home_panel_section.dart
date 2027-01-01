part of 'home_panel_page.dart';

enum _Action { edit, hide, up, down, delete }

class _Section extends StatefulWidget {
  const _Section({
    super.key,
    required this.card,
    required this.controller,
    required this.availableHeight,
    required this.enabled,
    required this.number,
    required this.last,
    required this.onAll,
    required this.onOpen,
    required this.onAction,
  });

  final HomePanelCard card;
  final HomePanelPreviews controller;
  final double availableHeight;
  final bool enabled;
  final int number;
  final bool last;
  final VoidCallback onAll;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<_Action> onAction;

  @override
  State<_Section> createState() => _SectionState();
}

class _SectionState extends State<_Section> {
  HomePanelCard? _shown;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(_Section oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        !oldWidget.card.sameTarget(widget.card) ||
        oldWidget.card.direction != widget.card.direction) {
      _hide(oldWidget.controller);
    }
    _schedule();
  }

  void _schedule() {
    if (_scheduled || !widget.controller.foreground) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scheduled = false;
      if (!widget.controller.feed.canRead(widget.card)) return;
      _shown = widget.card;
      unawaited(widget.controller.show(widget.card));
    });
  }

  void _hide(HomePanelPreviews controller) {
    if (_shown case final card?) controller.hide(card);
    _shown = null;
  }

  @override
  void dispose() {
    _hide(widget.controller);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final controller = widget.controller;
    final result = controller.resultFor(card);
    final source = controller.sourceFor(card);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (_, box) {
            final frame = HomePanelFrame.paddingFor(card.style, box.maxWidth);
            return HomePanelFrame(
              style: card.style,
              child: LayoutBuilder(
                builder: (context, inner) {
                  void edit() => widget.onAction(_Action.edit);
                  final header = _heading(
                    context,
                    inner.maxWidth,
                    card,
                    source,
                    result,
                    number: widget.number,
                    menu: HomeCardMenu(
                      enabled: widget.enabled,
                      onEdit: edit,
                      onHide: () => widget.onAction(_Action.hide),
                      onUp: widget.number == 1
                          ? null
                          : () => widget.onAction(_Action.up),
                      onDown: widget.last
                          ? null
                          : () => widget.onAction(_Action.down),
                      onDelete: () => widget.onAction(_Action.delete),
                    ),
                    onAll: widget.enabled ? widget.onAll : null,
                    onEdit: widget.enabled ? edit : null,
                  );
                  final maxHeight = homePanelContentBudget(
                    direction: card.direction,
                    availableHeight: widget.availableHeight,
                    framePadding: frame.vertical,
                    headerHeight: header.height,
                    minimum: math.max(
                      homePanelMinimumGroupHeight(context),
                      HomePanelGroup.minimumHeight(context),
                    ),
                  );
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: homePanelHeaderGap,
                    children: [
                      header.child,
                      if (source != null)
                        _body(context, inner.maxWidth, maxHeight, result, edit),
                    ],
                  );
                },
              ),
            );
          },
        ),
        if (OperationSkin.isPictorial(theme) && !widget.last)
          Divider(
            height: 29,
            color: MediaQuery.highContrastOf(context)
                ? theme.colorScheme.outline
                : theme.colorScheme.outlineVariant,
          )
        else
          const SizedBox(height: 24),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    double width,
    double maxHeight,
    HomePanelResult? result,
    VoidCallback edit,
  ) {
    final card = widget.card;
    final controller = widget.controller;
    ({int capacity, double height}) measure(double width, double height) =>
        homePanelGroupGeometry(
          context,
          layout: card.layout,
          style: card.style,
          width: width,
          maxHeight: height,
        ).metrics;

    if (result == null) {
      final paging = HomePanelPaging(
        direction: card.direction,
        itemCount:
            controller.reservedCount(card) ?? card.direction.previewLimit,
        width: width,
        maxHeight: maxHeight,
        measure: measure,
        titleLineHeight: homePanelMinimumGroupHeight(context) - 16,
      );
      return SizedBox(
        height: math.max(44, paging.height),
        child: controller.foreground ? _loading() : null,
      );
    }
    if (result.status != HomePanelStatus.ready) {
      return _notice(
        result.status,
        onRetry: () => controller.retry(card),
        onEdit: edit,
      );
    }
    return HomePanelPager(
      key: ValueKey(controller.access.pageKey(card)),
      direction: card.direction,
      itemCount: result.items.length,
      maxHeight: maxHeight,
      measure: measure,
      buildGroup: (_, start, end) => HomePanelGroup(
        layout: card.layout,
        style: card.style,
        items: result.items.sublist(start, end),
        onOpen: widget.onOpen,
      ),
    );
  }
}

({String title, String subtitle}) _labels(
  HomePanelCard card,
  SourceSite? source,
  HomePanelResult? result,
) {
  if (source == null) return (title: tr('来源不可用'), subtitle: '');
  final path = result?.path.map((node) => node.label).toList() ?? <String>[];
  if (!card.wholeSource &&
      path.isEmpty &&
      result?.status != HomePanelStatus.invalidCategory &&
      card.categoryLabel.isNotEmpty) {
    path.addAll(card.categoryLabel.split(' / '));
  }
  return homePanelCaption(
    title: card.title,
    source: source.name,
    wholeSource: card.wholeSource,
    path: path,
  );
}

({Widget child, double height}) _heading(
  BuildContext context,
  double width,
  HomePanelCard card,
  SourceSite? source,
  HomePanelResult? result, {
  required int number,
  required Widget menu,
  VoidCallback? onAll,
  VoidCallback? onEdit,
}) {
  final labels = _labels(card, source, result);
  final theme = Theme.of(context);
  final pictorial = OperationSkin.isPictorial(theme);
  final title = pictorial
      ? pictorialHomeTitle(context, labels.title, number)
      : TextSpan(
          text: labels.title,
          style: theme.textTheme.titleMedium!.copyWith(
            fontWeight: FontWeight.w700,
          ),
        );
  TextStyle styleFor(TextStyle style) =>
      pictorial ? homePanelTextStyle(context, style) : style;
  final subtitle = styleFor(theme.textTheme.bodySmall!).copyWith(
    fontSize: pictorial ? 13 : null,
    color: theme.colorScheme.onSurfaceVariant,
  );
  final onPressed = source == null ? onEdit : onAll;
  final action = styleFor(theme.textTheme.labelLarge!).copyWith(
    color: pictorial && onPressed == null
        ? theme.disabledColor
        : theme.colorScheme.primary,
  );
  final scale = MediaQuery.textScalerOf(context);
  final label = source == null ? tr('重新选择') : tr('全部');
  final size = measureHomeText(context, TextSpan(text: label, style: action));
  final iconOnly = size.width + 88 > width;
  final actionWidth = iconOnly ? 44.0 : size.width.ceilToDouble() + 40;
  final actionHeight = iconOnly ? 44.0 : math.max(44.0, size.height + 8);
  final titleWidth = width - actionWidth - 52;
  final stack =
      titleWidth <
      (pictorial ? scale.scale(title.style!.fontSize!) * 7 : scale.scale(108));
  final lines = pictorial && stack ? 2 : 1;
  final titleHeight = measureHomeText(
    context,
    title,
    lines: lines,
    maxWidth: stack ? width : titleWidth,
  ).height.ceilToDouble();
  final subtitleHeight = labels.subtitle.isEmpty
      ? 0.0
      : measureHomeText(
              context,
              TextSpan(text: labels.subtitle, style: subtitle),
              maxWidth: stack ? width : titleWidth,
            ).height.ceilToDouble() +
            3;
  final textHeight = titleHeight + subtitleHeight;
  final actionsHeight = width < actionWidth + 44
      ? actionHeight + 44
      : actionHeight;
  final height = stack
      ? textHeight + actionsHeight
      : math.max(textHeight, actionsHeight);
  final text = Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 3,
    children: [
      Semantics(
        header: true,
        child: Text.rich(
          title,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (labels.subtitle.isNotEmpty)
        Text(
          labels.subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: subtitle,
        ),
    ],
  );
  final actions = Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      SizedBox(
        width: actionWidth,
        height: actionHeight,
        child: Tooltip(
          message: label,
          child: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(44),
              visualDensity: VisualDensity.standard,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onPressed,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!iconOnly) Flexible(child: Text(label, style: action)),
                Icon(
                  source == null
                      ? Icons.edit_outlined
                      : Icons.chevron_right_rounded,
                  size: 20,
                  color: action.color,
                ),
              ],
            ),
          ),
        ),
      ),
      SizedBox.square(dimension: 44, child: menu),
    ],
  );
  return (
    height: height,
    child: stack
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [text, actions],
          )
        : Row(
            spacing: 8,
            crossAxisAlignment: pictorial
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Expanded(child: text),
              actions,
            ],
          ),
  );
}

Widget _loading() => Center(
  child: SizedBox.square(
    dimension: 24,
    child: CircularProgressIndicator(
      strokeWidth: 2.5,
      semanticsLabel: tr('正在加载'),
    ),
  ),
);

Widget _notice(
  HomePanelStatus status, {
  required VoidCallback onRetry,
  required VoidCallback onEdit,
}) {
  final retry = status == HomePanelStatus.failed;
  return Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    children: [
      Text(switch (status) {
        HomePanelStatus.failed => tr('读取失败，请重试'),
        HomePanelStatus.invalidCategory => tr('分类路径已变更，请重新选择。'),
        HomePanelStatus.unavailable => tr('来源不可用'),
        _ => tr('暂无作品'),
      }),
      TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size.square(44),
          visualDensity: VisualDensity.standard,
        ),
        onPressed: retry ? onRetry : onEdit,
        child: Text(retry ? tr('重试') : tr('重新选择')),
      ),
    ],
  );
}
