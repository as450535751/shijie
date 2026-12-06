import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';

class PlayerHomeButton extends StatelessWidget {
  const PlayerHomeButton({
    super.key,
    required this.saveProgress,
    this.size = 48,
  });
  final Future<void> Function() saveProgress;
  final double size;

  static bool available(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.android &&
      AppScope.formFactorOf(context) == FormFactor.phone;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: () async {
      final route = ModalRoute.of(context);
      final navigator = Navigator.of(context, rootNavigator: true);
      await saveProgress();
      if (navigator.mounted && route?.isCurrent == true) {
        navigator.popUntil((route) => route.isFirst);
      }
    },
    icon: const Icon(Icons.home_rounded),
    color: Colors.white,
    tooltip: tr('返回主页'),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );
}
