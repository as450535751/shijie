import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models.dart';
import '../theme/operation_skin.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import 'playback_sheets.dart' show playerTheme;

class AudioArtwork extends StatelessWidget {
  const AudioArtwork({super.key, required this.drama});
  final Drama drama;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    return ColoredBox(
      color: pictorial
          ? playerTheme(context).colorScheme.surface
          : isle
          ? theme.colorScheme.surface
          : Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!pictorial)
            CoverBackdrop(
              drama: drama,
              opacity: isle ? .38 : .6,
              overlay: LinearGradient(
                colors: isle
                    ? [
                        theme.colorScheme.surface.withValues(alpha: .46),
                        theme.colorScheme.surface.withValues(alpha: .82),
                      ]
                    : const [Color(0x66000000), Color(0x66000000)],
              ),
            ),
          LayoutBuilder(
            builder: (context, box) {
              final height = math.min(
                box.maxHeight * .5,
                box.maxWidth * .6 * 4 / 3,
              );
              return Center(
                child: SizedBox(
                  width: height * 3 / 4,
                  height: height,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: isle || pictorial
                          ? const []
                          : const [
                              BoxShadow(
                                color: Color(0x66000000),
                                blurRadius: 24,
                              ),
                            ],
                    ),
                    child: DramaCover(drama: drama, radius: 16, details: false),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
