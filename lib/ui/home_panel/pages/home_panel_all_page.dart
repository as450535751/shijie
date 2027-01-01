part of 'home_panel_page.dart';

class _AllPage extends StatelessWidget {
  const _AllPage({
    required this.controller,
    required this.card,
    required this.onOpen,
    required this.onEdit,
  });

  final HomePanelAllController controller;
  final HomePanelCard card;
  final ValueChanged<Drama> onOpen;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final background = OperationSkin.isIsle(theme)
        ? theme.colorScheme.surfaceContainerLowest
        : null;
    final result = controller.resultFor(card);
    final source = controller.sourceFor(card);
    final count = controller.reservedCount(card) ?? 0;
    final available = source != null && controller.feed.canRead(card);
    if (available && result == null && !controller.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) unawaited(controller.start());
      });
    }
    final labels = _labels(card, source, result);
    final inset = LibraryLayout.inset(context);
    return LibraryLayout(
      context: context,
      child: Scaffold(
        backgroundColor: background,
        appBar: AppBar(
          backgroundColor: background,
          toolbarHeight: LibraryLayout.toolbarHeight(context),
          title: Text(tr('全部'), maxLines: 1, overflow: TextOverflow.ellipsis),
          shape: pictorial
              ? Border(
                  bottom: BorderSide(color: theme.colorScheme.outlineVariant),
                )
              : null,
          actions: [
            IconButton(
              tooltip: tr('刷新'),
              onPressed: available && !controller.loading
                  ? controller.refresh
                  : null,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: OperationBackdrop(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                final width = math.max(0.0, box.maxWidth - 2 * inset);
                final wide =
                    card.layout == HomePanelLayout.wide ||
                    card.layout == HomePanelLayout.feature;
                return RefreshIndicator(
                  onRefresh: controller.refresh,
                  child: CustomScrollView(
                    key: PageStorageKey(controller.access.pageKey(card)),
                    primary: true,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      if (source != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(inset, 8, inset, 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 4,
                              children: [
                                Semantics(
                                  header: true,
                                  child: pictorial
                                      ? Text.rich(
                                          pictorialHomeTitle(
                                            context,
                                            labels.title,
                                            visibleHomeNumber(
                                              controller.access.read(),
                                              card,
                                            ),
                                          ),
                                        )
                                      : Text(
                                          labels.title,
                                          style: theme.textTheme.titleLarge,
                                        ),
                                ),
                                if (labels.subtitle.isNotEmpty)
                                  Text(
                                    labels.subtitle,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (width > 0 && count > 0)
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: inset),
                          sliver: result == null
                              ? SliverGrid.builder(
                                  gridDelegate: dramaGridDelegate(
                                    context,
                                    width,
                                    columns: 0,
                                    showSubtitle: true,
                                    wideCovers: wide,
                                  ),
                                  itemCount: count,
                                  itemBuilder: (_, _) =>
                                      const SizedBox.shrink(),
                                )
                              : DramaSliverGrid(
                                  width: width,
                                  items: result.items,
                                  onOpen: onOpen,
                                  wideCovers: wide,
                                  captionOf: exploreCaption,
                                  exploreBlur: true,
                                ),
                        ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 20, inset, 32),
                          child: Center(child: _footer(source, result)),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer(SourceSite? source, HomePanelResult? result) {
    if (!controller.foreground) return const SizedBox(height: 44);
    if (source == null) {
      return _notice(
        HomePanelStatus.unavailable,
        onRetry: controller.refresh,
        onEdit: onEdit,
      );
    }
    if (result == null || controller.loading) {
      return SizedBox(height: 44, child: _loading());
    }
    if (result.status != HomePanelStatus.ready) {
      return _notice(
        result.status,
        onRetry: controller.loadMore,
        onEdit: onEdit,
      );
    }
    if (!result.hasMore) return Text(tr('已全部加载'));
    return OutlinedButton(
      onPressed: controller.loadMore,
      child: Text(tr('加载更多')),
    );
  }
}
