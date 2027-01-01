import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../theme/operation_skin.dart';
import 'playback_sheets.dart';

class EqualizerSheet extends StatelessWidget {
  const EqualizerSheet({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final isle = OperationSkin.isIsle(Theme.of(context));
      final gains = session.equalizerGains;
      final preset = session.equalizerPreset;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            children: [
              Expanded(child: Text(tr('均衡器'), style: sheetTitle)),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              ),
            ],
          ),
          SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              children: [
                for (final candidate in EqualizerPreset.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(tr(candidate.label)),
                      selected: candidate == preset,
                      showCheckmark: false,
                      selectedColor: isle ? colors.primaryContainer : null,
                      side: BorderSide(
                        color: candidate == preset
                            ? Colors.transparent
                            : colors.outlineVariant,
                      ),
                      onSelected: (_) =>
                          _change(() => session.setEqualizerPreset(candidate)),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < equalizerBands.length; index++)
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(
                            child: RotatedBox(
                              quarterTurns: 3,
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  activeTrackColor: isle
                                      ? colors.primary
                                      : null,
                                  inactiveTrackColor: isle
                                      ? colors.surfaceContainerHighest
                                      : null,
                                  thumbColor: isle ? colors.primaryFixed : null,
                                ),
                                child: Slider(
                                  value: gains[index],
                                  min: equalizerGainMin,
                                  max: equalizerGainMax,
                                  onChanged: (value) =>
                                      session.setEqualizerGain(index, value),
                                ),
                              ),
                            ),
                          ),
                          Text(
                            '${gains[index] >= 0 ? '+' : ''}${gains[index].toStringAsFixed(0)}',
                            style: TextStyle(
                              fontSize: 10,
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            equalizerBandLabel(index),
                            style: TextStyle(
                              fontSize: 10,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}
