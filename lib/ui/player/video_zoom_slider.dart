import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../video_zoom.dart';
import '../widgets/focus_ring.dart' show KeyboardControls;

class VideoZoomSlider extends StatelessWidget {
  const VideoZoomSlider({super.key, required this.zoom});

  final VideoZoom zoom;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = tr('画面缩放');
    return ValueListenableBuilder<int>(
      valueListenable: zoom,
      builder: (context, percent, _) => KeyboardControls(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
                Text(
                  '$percent%',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                IconButton(
                  tooltip: tr('恢复到 100%'),
                  onPressed: percent == VideoZoom.normal ? null : zoom.reset,
                  icon: const Icon(Icons.restart_alt_rounded, size: 20),
                ),
              ],
            ),
            SliderTheme(
              data: theme.sliderTheme.copyWith(
                tickMarkShape: SliderTickMarkShape.noTickMark,
                trackHeight: 4,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 22),
              ),
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(navigationMode: NavigationMode.directional),
                child: Semantics(
                  label: title,
                  child: Slider(
                    min: VideoZoom.minimum.toDouble(),
                    max: VideoZoom.maximum.toDouble(),
                    divisions: VideoZoom.maximum - VideoZoom.minimum,
                    value: percent.toDouble(),
                    semanticFormatterCallback: (value) => '${value.round()}%',
                    onChanged: (value) => zoom.value = value.round(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
