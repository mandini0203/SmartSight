import 'package:flutter/material.dart' hide Text;

import '../../core/l10n/l10n.dart';
import '../../core/app_dependencies.dart';
import '../../core/guidance/guidance_controller.dart';
import 'icon_action.dart';

/// Capture-and-analyse plus continuous guidance controls, all labelled and
/// also reachable by voice (capture / start / pause / resume / stop / repeat).
class GuidanceControls extends StatelessWidget {
  const GuidanceControls({super.key, this.captureLabel = 'Analyse now'});

  final String captureLabel;

  @override
  Widget build(BuildContext context) {
    final g = AppScope.of(context).guidance;
    return ListenableBuilder(
      listenable: g,
      builder: (context, _) {
        final state = g.state;
        final status = switch (state) {
          GuidanceState.running when g.liveRunning => 'Live detection: on',
          GuidanceState.running => g.busy ? 'Continuous guidance: analysing…' : 'Continuous guidance: on',
          GuidanceState.paused => 'Continuous guidance: paused',
          GuidanceState.idle => g.busy ? 'Analysing photo…' : 'Ready',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 2),
              child: Semantics(
                liveRegion: true,
                child: Row(children: [
                  if (g.busy && !g.liveRunning)
                    const Padding(
                      padding: EdgeInsets.only(right: 10),
                      child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
                    ),
                  Expanded(child: Text(status, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium)),
                ]),
              ),
            ),
            // Camera-style row: start / pause / resume, a large capture
            // button in the middle, stop. Icons only; screen readers read
            // each label and a long press shows it.
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                switch (state) {
                  GuidanceState.idle => IconAction(
                      key: const Key('start-button'),
                      icon: Icons.play_arrow_rounded,
                      label: 'Start',
                      onPressed: g.start,
                      semanticHint: 'Starts continuous guidance',
                    ),
                  GuidanceState.running => IconAction(
                      key: const Key('pause-button'),
                      icon: Icons.pause_rounded,
                      label: 'Pause',
                      onPressed: g.pause,
                    ),
                  GuidanceState.paused => IconAction(
                      key: const Key('resume-button'),
                      icon: Icons.play_arrow_rounded,
                      label: 'Resume',
                      onPressed: g.resume,
                    ),
                },
                IconAction(
                  key: const Key('capture-button'),
                  icon: Icons.camera_alt_rounded,
                  label: captureLabel,
                  primary: true,
                  size: 72,
                  onPressed: g.busy && state == GuidanceState.idle ? null : g.captureOnce,
                  semanticHint: 'Takes one photo and describes it',
                ),
                IconAction(
                  key: const Key('stop-button'),
                  icon: Icons.stop_rounded,
                  label: 'Stop',
                  onPressed: state == GuidanceState.idle ? null : g.stop,
                ),
              ]),
            ),
          ],
        );
      },
    );
  }
}
