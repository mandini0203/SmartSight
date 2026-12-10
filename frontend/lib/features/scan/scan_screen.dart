import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import '../../core/l10n/l10n.dart';
import '../../core/actions/command_dispatcher.dart';
import '../../core/api/models.dart';
import '../../core/app_dependencies.dart';
import '../../core/camera/frame_source.dart';
import '../../core/feedback/haptics.dart';
import '../../core/guidance/guidance_controller.dart';
import '../../core/voice/voice_command.dart';
import '../../shared/analysis_screen_mixin.dart';
import '../../shared/widgets/app_scaffold.dart';
import '../../shared/widgets/camera_panel.dart';
import '../../shared/widgets/guidance_controls.dart';
import '../../shared/widgets/icon_action.dart';
import '../../shared/widgets/result_widgets.dart';

enum ScanTask {
  findSeat('find_seat', 'Find a place to sit', 'Find seat', 'Finds a free seat near you, like a chair or bench.'),
  describe('describe_surroundings', 'Describe surroundings', 'Describe',
      'Hear what is around you and where things are.'),
  findObject('find_object', 'Find an object', 'Find object', 'Choose an object below, then point the camera around.');

  const ScanTask(this.apiName, this.label, this.shortLabel, this.description);
  final String apiName;
  final String label;

  /// Fits on the floating pill over the camera; screen readers use [label].
  final String shortLabel;
  final String description;

  static ScanTask fromName(String? name) =>
      ScanTask.values.firstWhere((t) => t.apiName == name, orElse: () => ScanTask.describe);
}

/// Common everyday objects listed first in the object picker.
const _commonTargets = [
  'cell phone', 'backpack', 'handbag', 'bottle', 'cup', 'laptop', 'book', 'remote', 'chair', 'person',
  'dining table', 'couch', 'bed', 'toilet', 'sink', 'tv', 'umbrella', 'suitcase', 'keyboard', 'mouse',
];

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key, this.initialTask = ScanTask.describe, this.initialTarget, this.autostart = false});

  final ScanTask initialTask;
  final String? initialTarget;
  final bool autostart;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> with AnalysisScreenMixin {
  late ScanTask _task = widget.initialTask;
  late String _target = widget.initialTarget ?? 'cell phone';
  ScanResult? _result;
  DateTime? _resultAt;
  final _overlay = ValueNotifier<FrameOverlay?>(null);

  @override
  String get analysisOwner => 'scan';
  @override
  bool get autostart => widget.autostart;
  @override
  bool get live => true;

  @override
  void dispose() {
    _overlay.dispose();
    // Other camera screens always start without zoom.
    final frames = deps.frames;
    scheduleMicrotask(() => frames.setZoom(1));
    super.dispose();
  }

  @override
  Future<GuidanceOutcome> analyseFrame(CapturedFrame frame) async {
    final r = await deps.scan(
      frame.jpeg,
      task: _task.apiName,
      targetLabel: _task == ScanTask.findObject ? _target : null,
      frameId: frame.id,
      fovDegrees: zoomedFieldOfView(deps.settings.value.cameraFovDegrees, frame.zoom),
    );
    if (mounted) {
      final running = deps.guidance.liveRunning;
      final relevant = r.context.relevantObjectIds.toSet();
      _overlay.value = FrameOverlay(
        frame,
        [
          for (final d in r.detection.detections)
            OverlayBox(d.bboxNormalised, d.label, highlight: relevant.contains(d.id)),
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
    final g = r.context.guidance;
    final verbose = deps.settings.value.verboseGuidance && g.details.isNotEmpty;
    final found = r.context.relevantObjectIds.isNotEmpty && _task != ScanTask.describe;
    return GuidanceOutcome(
      verbose ? '${g.message} ${g.details.take(3).join('. ')}.' : g.message,
      cue: found ? HapticCue.found : HapticCue.success,
      key: '${_task.name}:${_shortName(r) ?? 'nothing'}',
      shortMessage: _shortName(r),
    );
  }

  /// The main object's name, for live detection.
  String? _shortName(ScanResult r) {
    final ids = r.context.relevantObjectIds;
    if (ids.isEmpty) return null;
    // A seat's name alone could be taken to mean that it is free.
    final seat = r.context.seats.where((s) => s.detectionId == ids.first).firstOrNull;
    if (_task == ScanTask.findSeat && seat != null) return '${seat.label}, ${seat.status.label}';
    return r.detection.detections.where((d) => d.id == ids.first).firstOrNull?.label;
  }

  void _setTask(ScanTask t) {
    setState(() => _task = t);
    _overlay.value = null;
    deps.guidance.stop(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final classes = deps.backend.supportedClasses;
    final targets = {..._commonTargets.where((c) => classes == null || classes.contains(c)), ...?classes}.toList();

    return AppScaffold(
      title: 'Smart Scan',
      children: [
        CameraPanel(
          maxHeightFraction: 0.6,
          floating: _TaskPills(selected: _task, onSelected: _setTask),
          overlay: _overlay,
        ),
        const _ZoomControl(),
        if (_task == ScanTask.findObject)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: targets.contains(_target) ? _target : targets.first,
              decoration: InputDecoration(labelText: context.tr('Object to find')),
              items: [for (final c in targets) DropdownMenuItem(value: c, child: Text(c, style: const TextStyle(fontSize: 18)))],
              onChanged: (v) => setState(() => _target = v ?? _target),
            ),
          ),
        const GuidanceControls(),
        Text(_task.description,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SectionHeading('Result'),
        GuidanceCard(
          message: r?.context.guidance.message,
          resultAt: _resultAt,
          confidence: r?.context.guidance.confidence,
          error: lastError,
        ),
        // After a failed analysis, older details are hidden so they are not taken as current.
        if (r != null && lastError == null) ..._details(r),
      ],
    );
  }

  List<Widget> _details(ScanResult r) {
    final ctx = r.context;
    return [
      if (ctx.seats.isNotEmpty) ...[
        const SectionHeading('Seats'),
        for (final s in ctx.seats)
          EvidenceTile(
            title: '${s.label}: ${s.status.label}',
            subtitle: '${s.position.description} · confidence ${(s.confidence * 100).round()}%',
            evidence: s.evidence,
          ),
      ],
      if (ctx.relationships.isNotEmpty) ...[
        const SectionHeading('Possible relationships'),
        for (final rel in ctx.relationships.take(8))
          EvidenceTile(
            title: rel.sentence,
            subtitle: 'Inferred, not certain · ${(rel.confidence * 100).round()}%',
            evidence: rel.evidence,
          ),
      ],
      SectionHeading('Detected objects (${r.detection.detections.length})'),
      if (r.detection.detections.isEmpty)
        const Text('No objects above the confidence threshold.', style: TextStyle(fontSize: 18)),
      for (final d in r.detection.detections) DetectionTile(d),
    ];
  }
}

/// Field of view left after zooming. Distances and directions are estimated
/// from it, so they stay right at any zoom.
double zoomedFieldOfView(double degrees, double zoom) =>
    2 * math.atan(math.tan(degrees * math.pi / 360) / zoom) * 180 / math.pi;

/// Zoom buttons and slider; also "zoom in", "zoom out" and "zoom 2" by voice.
class _ZoomControl extends StatelessWidget {
  const _ZoomControl();

  @override
  Widget build(BuildContext context) {
    final deps = AppScope.of(context);
    return ListenableBuilder(
      listenable: deps.frames,
      builder: (context, _) {
        final f = deps.frames;
        if (!f.canZoom) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            IconAction(
              key: const Key('zoom-out'),
              icon: Icons.zoom_out_rounded,
              label: 'Zoom out',
              size: 48,
              onPressed: f.zoom <= f.minZoom + 0.01
                  ? null
                  : () => deps.dispatcher.execute(const ZoomCommand(ZoomAction.zoomOut)),
            ),
            Expanded(
              child: Slider(
                key: const Key('zoom-slider'),
                value: f.zoom.clamp(f.minZoom, f.maxZoom),
                min: f.minZoom,
                max: f.maxZoom,
                semanticFormatterCallback: (v) => context.tr('Zoom ${CommandDispatcher.zoomText(v)} times.'),
                onChanged: f.setZoom,
              ),
            ),
            ExcludeSemantics(
              child: SizedBox(
                width: 44,
                child: Text('${CommandDispatcher.zoomText(f.zoom)}×',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
            ),
            const SizedBox(width: 4),
            IconAction(
              key: const Key('zoom-in'),
              icon: Icons.zoom_in_rounded,
              label: 'Zoom in',
              size: 48,
              onPressed: f.zoom >= f.maxZoom - 0.01
                  ? null
                  : () => deps.dispatcher.execute(const ZoomCommand(ZoomAction.zoomIn)),
            ),
          ]),
        );
      },
    );
  }
}

/// The three scan tasks as a text-only mode switcher along the bottom of
/// the camera view, like the modes in a phone camera app. The chosen one is
/// a filled pill, so it stands out by shape as well as colour.
class _TaskPills extends StatelessWidget {
  const _TaskPills({required this.selected, required this.onSelected});

  final ScanTask selected;
  final ValueChanged<ScanTask> onSelected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (final t in ScanTask.values) ...[
          if (t != ScanTask.values.first) const SizedBox(width: 4),
          Expanded(child: _TaskPill(task: t, selected: t == selected, onTap: () => onSelected(t))),
        ],
      ],
    );
  }
}

class _TaskPill extends StatelessWidget {
  const _TaskPill({required this.task, required this.selected, required this.onTap});

  final ScanTask task;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = selected ? scheme.onPrimary : Colors.white;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: context.tr(task.label),
      hint: context.tr(task.description),
      excludeSemantics: true,
      child: Material(
        key: Key('task-${task.name}'),
        color: selected ? scheme.primary : Colors.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    context.tr(task.shortLabel).toUpperCase(),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 14,
                      letterSpacing: 0.8,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: fg,
                      shadows: selected ? null : const [Shadow(blurRadius: 4, color: Colors.black)],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
