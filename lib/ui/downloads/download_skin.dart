import 'package:flutter/material.dart';

import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/library_layout.dart';

bool isIsleDownloadSkin(BuildContext context) =>
    OperationSkin.isIsle(Theme.of(context));

bool isPictorialDownloadSkin(BuildContext context) =>
    OperationSkin.isPictorial(Theme.of(context));

double downloadPageInset(BuildContext context, {required bool phone}) =>
    switch (OperationSkin.skinOf(Theme.of(context))) {
      InterfaceSkin.pictorial => LibraryLayout.inset(context),
      InterfaceSkin.isle => IsleTheme.pageInset,
      _ => phone ? 16 : 24,
    };

EdgeInsets downloadHeaderPadding(BuildContext context) =>
    isIsleDownloadSkin(context)
    ? EdgeInsets.symmetric(horizontal: IsleTheme.pageInset, vertical: 8)
    : const EdgeInsets.fromLTRB(12, 8, 24, 8);

BorderRadius downloadGroupRadius(BuildContext context) =>
    BorderRadius.circular(switch (OperationSkin.skinOf(Theme.of(context))) {
      InterfaceSkin.pictorial => PictorialTheme.groupRadius,
      InterfaceSkin.isle => IsleTheme.groupRadius,
      _ => 16,
    });

BorderRadius downloadTileRadius(BuildContext context) =>
    BorderRadius.circular(switch (OperationSkin.skinOf(Theme.of(context))) {
      InterfaceSkin.pictorial => PictorialTheme.controlRadius,
      InterfaceSkin.isle => IsleTheme.groupRadius,
      _ => 12,
    });

double downloadThumbnailRadius(BuildContext context) =>
    switch (OperationSkin.skinOf(Theme.of(context))) {
      InterfaceSkin.pictorial => PictorialTheme.posterRadius,
      InterfaceSkin.isle => IsleTheme.thumbnailRadius,
      _ => 8,
    };

TextStyle downloadPageTitle(BuildContext context) {
  final theme = Theme.of(context);
  if (OperationSkin.isPictorial(theme)) {
    return theme.textTheme.headlineMedium ??
        PictorialTheme.heading(LibraryToolbar.titleStyle);
  }
  if (OperationSkin.isIsle(theme)) {
    return theme.textTheme.headlineMedium ??
        const TextStyle(fontSize: 28, fontWeight: FontWeight.w700);
  }
  return const TextStyle(fontSize: 28, fontWeight: FontWeight.w800);
}
