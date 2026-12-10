import 'package:flutter/material.dart' hide Text;

import '../../core/l10n/l10n.dart';
import '../../core/api/models.dart';
import '../../core/camera/frame_source.dart';
import '../../core/feedback/haptics.dart';
import '../../core/guidance/guidance_controller.dart';
import '../../shared/analysis_screen_mixin.dart';
import '../../shared/widgets/app_scaffold.dart';
import '../../shared/widgets/camera_panel.dart';
import '../../shared/widgets/guidance_controls.dart';
import '../../shared/widgets/result_widgets.dart';

class DoorsSignsScreen extends StatefulWidget {
  const DoorsSignsScreen({super.key, this.autostart = false});
  final bool autostart;

  @override
  State<DoorsSignsScreen> createState() => _DoorsSignsScreenState();
}

class _DoorsSignsScreenState extends State<DoorsSignsScreen> with AnalysisScreenMixin {
  ScanResult? _result;
  DateTime? _resultAt;
  final _overlay = ValueNotifier<FrameOverlay?>(null);

  @override
  String get analysisOwner => 'doors-signs';
  @override
  bool get autostart => widget.autostart;
  @override
  bool get live => true;

  @override
  void dispose() {
    _overlay.dispose();
    super.dispose();
  }

  @override
  Future<GuidanceOutcome> analyseFrame(CapturedFrame frame) async {
    final r = await deps.api.scan(frame.jpeg,
        task: 'find_exit', frameId: frame.id, fovDegrees: deps.settings.value.cameraFovDegrees);
    final signs = r.signs;
    final candidates = signs?.candidates ?? const <SignCandidate>[];
    if (mounted) {
      final running = deps.guidance.liveRunning;
      _overlay.value = FrameOverlay(
        frame,
        [
          if (signs != null)
            for (final (i, c) in candidates.indexed)
              OverlayBox(
                BoundingBox(c.bboxPx.x1 / signs.frame.width, c.bboxPx.y1 / signs.frame.height,
                    c.bboxPx.x2 / signs.frame.width, c.bboxPx.y2 / signs.frame.height),
                c.kindLabel,
                highlight: i == 0,
              ),
        ],
        maxAge: running ? FrameOverlay.liveAge : FrameOverlay.photoAge,
      );
      // The written result follows once a second; boxes follow every frame.
      final last = _resultAt;
      if (!running || last == null || frame.capturedAt.difference(last) >= const Duration(seconds: 1)) {
        setState(() {
          _result = r;
          _resultAt = frame.capturedAt;
        });
      }
    }
    final name = candidates.isEmpty ? null : 'Possible ${candidates.first.kindLabel.toLowerCase()}';
    return GuidanceOutcome(
      r.context.guidance.message,
      cue: name != null ? HapticCue.found : HapticCue.success,
      key: name ?? 'nothing',
      shortMessage: name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final signs = _result?.signs;
    final candidates = signs?.candidates ?? const <SignCandidate>[];
    return AppScaffold(
      title: 'Doors and Signs',
      children: [
        CameraPanel(
          overlay: _overlay,
        ),
        const GuidanceControls(captureLabel: 'Read signs now'),
        const SectionHeading('Result'),
        GuidanceCard(
          message: _result?.context.guidance.message,
          resultAt: _resultAt,
          confidence: _result?.context.guidance.confidence,
          error: lastError,
        ),
        if (_result != null && lastError == null) ...[
          SectionHeading('Candidates (${candidates.length})'),
          if (candidates.isEmpty)
            const Text('No exits, doors, toilet signs or writing found.', style: TextStyle(fontSize: 18)),
          for (final c in candidates)
            EvidenceTile(
              title: '${c.kindLabel} · ${(c.confidence * 100).round()}%',
              subtitle: [
                if (c.text != null) 'Reads: "${c.text}"',
                c.position.description,
                if (c.distance != null) c.distance!.label,
              ].join('\n'),
              evidence: c.evidence,
            ),
          const ProvenanceNote(['Candidates can be missed or wrong. Confirm before relying on them.']),
        ],
      ],
    );
  }
}
