import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'library_layout.dart';

class PageHeader extends StatefulWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.discovery = false,
  });

  static const phoneHeight = 56.0;
  final String title;
  final List<Widget> actions;
  final bool discovery;

  @override
  State<PageHeader> createState() => _PageHeaderState();
}

class _PageHeaderState extends State<PageHeader> {
  ScrollNotificationObserverState? _observer;
  bool _scrolled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = AppScope.formFactorOf(context) == FormFactor.phone
        ? ScrollNotificationObserver.maybeOf(context)
        : null;
    if (observer == _observer) return;
    _observer?.removeListener(_onScroll);
    _observer = observer?..addListener(_onScroll);
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll(ScrollNotification notification) {
    if (notification is! ScrollUpdateNotification ||
        notification.metrics.axis != Axis.vertical) {
      return;
    }
    final scrolled = notification.metrics.extentBefore > 0;
    if (_scrolled != scrolled) setState(() => _scrolled = scrolled);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final library = LibraryLayout.active(context);
    final discovery = widget.discovery;
    final inset = library
        ? LibraryLayout.inset(context)
        : pictorial
        ? PictorialTheme.pageInset
        : isle
        ? IsleTheme.pageInset
        : 20.0;
    final text = theme.textTheme;
    final title = Text(
      widget.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: isle || pictorial || library
          ? null
          : text.headlineMedium?.copyWith(
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        inset,
        library && !phone ? 8 : 0,
        library ? inset - 8 : 8,
        library && !phone ? 8 : 0,
      ),
      child: SizedBox(
        height: library
            ? LibraryLayout.toolbarHeight(context)
            : phone
            ? PageHeader.phoneHeight
            : 64,
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: isle || pictorial || library
                    ? MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.4,
                        child: AnimatedDefaultTextStyle(
                          duration: Motion.of(context, Motion.short),
                          curve: Motion.standard,
                          style: pictorial
                              ? text.headlineMedium!.copyWith(
                                  height: 1.15,
                                  fontSize: phone && _scrolled
                                      ? 21
                                      : MediaQuery.sizeOf(context).width < 360
                                      ? 22
                                      : 28,
                                )
                              : (phone && _scrolled
                                        ? text.titleLarge!
                                        : text.headlineLarge!)
                                    .copyWith(
                                      height: 1.15,
                                      fontWeight: library
                                          ? phone && _scrolled
                                                ? FontWeight.w700
                                                : FontWeight.w800
                                          : null,
                                      fontSize: !library
                                          ? null
                                          : phone && _scrolled
                                          ? 21
                                          : MediaQuery.sizeOf(context).width <
                                                360
                                          ? 22
                                          : discovery || !phone
                                          ? 28
                                          : 32,
                                    ),
                          child: title,
                        ),
                      )
                    : title,
              ),
            ),
            ...widget.actions,
          ],
        ),
      ),
    );
  }
}
