import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../home_panel_preferences.dart';
import '../../theme/pictorial_theme.dart';

int? visibleHomeNumber(HomePanelPreferences prefs, HomePanelCard card) {
  for (final (index, item) in prefs.visibleCards.indexed) {
    if (item.id == card.id) return index + 1;
  }
  return null;
}

({String title, String subtitle}) homePanelCaption({
  required String title,
  required String source,
  required bool wholeSource,
  required List<String> path,
}) {
  final heading = title.isNotEmpty ? title : path.lastOrNull ?? source;
  final parents = heading == path.lastOrNull
      ? path.take(path.length - 1)
      : path;
  final subtitle = [
    if (heading != source) source,
    if (wholeSource)
      tr('整个模块')
    else if (parents.isNotEmpty)
      parents.join(' / ')
    else if (heading == source)
      tr('指定分类'),
  ].join(' · ');
  return (title: heading, subtitle: subtitle);
}

TextStyle homePanelTextStyle(BuildContext context, TextStyle style) =>
    style.copyWith(
      fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
      height: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
      letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
      wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
    );

Size measureHomeText(
  BuildContext context,
  TextSpan span, {
  int lines = 1,
  double maxWidth = double.infinity,
}) {
  final painter = TextPainter(
    text: span,
    textDirection: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: lines,
    textScaler: MediaQuery.textScalerOf(context),
    ellipsis: maxWidth.isFinite ? '…' : null,
  )..layout(maxWidth: maxWidth);
  final size = painter.size;
  painter.dispose();
  return size;
}

TextSpan pictorialHomeTitle(BuildContext context, String title, int? number) {
  final theme = Theme.of(context);
  final base = homePanelTextStyle(
    context,
    theme.textTheme.titleLarge!.copyWith(
      fontSize: 21,
      color: theme.colorScheme.onSurface,
      height: 1.25,
    ),
  );
  return TextSpan(
    style: PictorialTheme.heading(base),
    children: [
      if (number != null)
        TextSpan(
          text: '${number.toString().padLeft(2, '0')}\u2002',
          style: PictorialTheme.number(
            base,
          ).copyWith(fontSize: 19, color: theme.colorScheme.primary),
        ),
      TextSpan(text: title),
    ],
  );
}
