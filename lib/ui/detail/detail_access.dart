import 'package:flutter/material.dart';

import '../../local_store.dart';

class DetailAccess extends StatelessWidget {
  const DetailAccess({
    super.key,
    required this.store,
    required this.allowed,
    required this.builder,
  });

  final LocalStore store;
  final bool Function() allowed;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      if (allowed()) return builder(context);
      final route = ModalRoute.of(context);
      if (route != null && route.isCurrent) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted && route.isCurrent && !allowed()) {
            route.navigator?.removeRoute(route);
          }
        });
      }
      return const SizedBox.shrink();
    },
  );
}
