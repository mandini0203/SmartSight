import 'dart:math' as math;
import 'dart:typed_data';

import '../api/models.dart';
import 'on_device_models.dart';

/// Smart Scan without the server: the bundled TFLite models plus a Dart copy
/// of the server's rules (backend/app/services/spatial.py, distance.py,
/// seats/occupancy.py and context/rule_based.py). It builds the same JSON as
/// POST /api/v1/scan, so screens and spoken sentences are unchanged.
class OfflineScanner {
  OfflineScanner(this.models, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final OnDeviceModels models;
  final DateTime Function() _clock;

  static const tasks = {'describe_surroundings', 'find_object', 'find_seat'};

  Future<ScanResult> scan(
    Uint8List jpeg, {
    required String task,
    String? targetLabel,
    String? frameId,
    double fovDegrees = 66,
  }) async {
    final start = _clock();
    final objects = await models.detect(OnDeviceModel.objects, jpeg);
    final seatsRun = task == 'find_seat' || task == 'describe_surroundings';
    final minConf = OnDeviceModel.objects.confidence;
    var boxes = [for (final b in objects.boxes) if (b.confidence >= minConf) b];
    List<_Verdict>? verdicts;
    if (seatsRun) {
      final seats = await models.detect(OnDeviceModel.seats, jpeg);
      final weak = [for (final b in objects.boxes) if (b.confidence < minConf) b];
      (boxes, verdicts) = mergeSeats(boxes, seats.boxes, weak: weak, seatConfidence: OnDeviceModel.seats.confidence);
    }
    final frame = {'width': objects.width, 'height': objects.height, 'frame_id': frameId};
    final dets = [
      for (final (i, b) in boxes.indexed) _detection(i, b, objects.width, objects.height, fovDegrees),
    ];
    final context = _Reasoner(objects.width, objects.height, fovDegrees).analyse(
      boxes, task: task, target: targetLabel, verdicts: verdicts, frame: frame,
    );
    final ms = _clock().difference(start).inMicroseconds / 1000;
    return ScanResult.fromJson({
      'detection': {
        'frame': frame,
        'timestamp': _clock().toUtc().toIso8601String(),
        'detections': dets,
        'model': {'name': 'YOLOv8n (on this phone)', 'model_file': OnDeviceModel.objects.asset.split('/').last},
        'processing': {'total_ms': ms},
      },
      'signs': null,
      'context': context,
    });
  }

  Map<String, Object?> _detection(int i, OnDeviceBox b, int w, int h, double fov) => {
        'id': i,
        'label': b.label,
        'confidence': b.confidence,
        'bbox': _box(b),
        'bbox_normalised': {'x1': b.x1 / w, 'y1': b.y1 / h, 'x2': b.x2 / w, 'y2': b.y2 / h},
        'position': relativePosition(b, w, h, fov),
        'distance': estimateDistance(b.label, b, w, h, fov),
      };
}

Map<String, double> _box(OnDeviceBox b) => {'x1': b.x1, 'y1': b.y1, 'x2': b.x2, 'y2': b.y2};

/// Python's round(): halves go to the even number.
int _pyRound(double x) {
  final f = x.floorToDouble();
  final diff = x - f;
  if (diff > 0.5) return f.toInt() + 1;
  if (diff < 0.5) return f.toInt();
  return f.toInt().isEven ? f.toInt() : f.toInt() + 1;
}

double _rad(double deg) => deg * math.pi / 180;

// ---------------------------------------------------------------- position
const _hText = {
  'left': 'on your left',
  'slightly_left': 'slightly to your left',
  'centre': 'straight ahead',
  'slightly_right': 'slightly to your right',
  'right': 'on your right',
};
const _vText = {'upper': 'high in view', 'middle': 'at middle height', 'lower': 'low in view'};

Map<String, Object> relativePosition(OnDeviceBox b, int w, int h, double fov) {
  final cxn = ((b.x1 + b.x2) / 2 / w).clamp(0.0, 1.0);
  final cyn = ((b.y1 + b.y2) / 2 / h).clamp(0.0, 1.0);
  final horizontal = cxn < 0.2
      ? 'left'
      : cxn < 0.4
          ? 'slightly_left'
          : cxn < 0.6
              ? 'centre'
              : cxn < 0.8
                  ? 'slightly_right'
                  : 'right';
  final vertical = cyn < 1 / 3 ? 'upper' : (cyn < 2 / 3 ? 'middle' : 'lower');
  final areaRatio = math.min(b.area / (w * h), 1.0);
  final size = areaRatio >= 0.25 ? 'large' : (areaRatio >= 0.04 ? 'medium' : 'small');
  final focal = (math.max(w, h) / 2) / math.tan(_rad(fov) / 2);
  final angle = math.atan2((cxn - 0.5) * w, focal) * 180 / math.pi;
  final hour = (12 + _pyRound(angle / 30)).clamp(9, 15);
  final label = "${hour <= 12 ? hour : hour - 12} o'clock";
  return {
    'horizontal': horizontal,
    'vertical': vertical,
    'clock_direction': hour,
    'clock_label': label,
    'apparent_size': size,
    'area_ratio': areaRatio,
    'description': '${_hText[horizontal]}, ${_vText[vertical]}, at $label',
  };
}

// ---------------------------------------------------------------- distance
class _Size {
  const _Size(this.metres, this.low, this.high, this.useHeight, this.reliability);
  final double metres, low, high, reliability;
  final bool useHeight;
}

const _sizes = {
  'person': _Size(1.70, 1.50, 1.90, true, 0.7),
  'chair': _Size(0.90, 0.75, 1.10, true, 0.55),
  'seat': _Size(0.90, 0.45, 1.10, true, 0.4),
  'couch': _Size(0.85, 0.70, 1.00, true, 0.45),
  'bench': _Size(0.85, 0.40, 1.00, true, 0.35),
  'dining table': _Size(0.75, 0.65, 0.80, true, 0.4),
  'bed': _Size(0.60, 0.40, 1.20, true, 0.3),
  'toilet': _Size(0.75, 0.65, 0.85, true, 0.5),
  'refrigerator': _Size(1.75, 1.40, 2.00, true, 0.5),
  'tv': _Size(0.65, 0.35, 1.00, true, 0.3),
  'bottle': _Size(0.25, 0.15, 0.33, true, 0.4),
  'cup': _Size(0.10, 0.07, 0.14, true, 0.35),
  'laptop': _Size(0.33, 0.28, 0.40, false, 0.35),
  'backpack': _Size(0.45, 0.35, 0.55, true, 0.35),
  'suitcase': _Size(0.65, 0.45, 0.80, true, 0.35),
  'potted plant': _Size(0.50, 0.20, 1.20, true, 0.2),
  'stop sign': _Size(0.75, 0.60, 0.90, false, 0.5),
  'car': _Size(1.50, 1.40, 1.90, true, 0.45),
  'bus': _Size(3.00, 2.80, 3.60, true, 0.45),
  'bicycle': _Size(1.00, 0.90, 1.15, true, 0.4),
  'dog': _Size(0.55, 0.25, 0.80, true, 0.2),
};

Map<String, Object>? estimateDistance(String label, OnDeviceBox b, int w, int h, double fov) {
  final prior = _sizes[label];
  if (prior == null) return null;
  const edge = 3.0;
  final cutV = b.y1 <= edge || b.y2 >= h - edge;
  final cutH = b.x1 <= edge || b.x2 >= w - edge;
  if ((prior.useHeight && cutV) || (!prior.useHeight && cutH)) return null;
  final px = prior.useHeight ? b.height : b.width;
  if (px < 8) return null;
  final focal = (math.max(w, h) / 2) / math.tan(_rad(fov) / 2);
  final d = prior.metres * focal / px;
  var confidence = prior.reliability;
  if (cutH || cutV) confidence *= 0.7;
  if (d > 10) confidence *= 0.6;
  // Rounded like the server, which speaks the rounded value.
  double r2(double v) => (v * 100).roundToDouble() / 100;
  return {
    'metres': r2(d),
    'low_metres': r2(prior.low * focal / px * 0.92),
    'high_metres': r2(prior.high * focal / px * 1.08),
    'confidence': confidence.clamp(0.0, 1.0),
    'method': 'known_size_pinhole',
  };
}

String spokenDistance(double m) {
  if (m < 1) return 'less than a metre away';
  if (m < 3) {
    final v = _pyRound(m * 2) / 2;
    if (v == 1) return 'about 1 metre away';
    return 'about ${v == v.roundToDouble() ? v.toInt() : v} metres away';
  }
  if (m < 10) return 'about ${_pyRound(m)} metres away';
  return 'more than 10 metres away';
}

// ------------------------------------------------------------------- seats
const _cocoSeats = {'chair', 'couch', 'bench'};

class _Verdict {
  const _Verdict(this.index, this.occupancy, this.confidence);
  final int index;
  final String occupancy;
  final double confidence;
}

double _inter(OnDeviceBox a, OnDeviceBox b) {
  final w = math.min(a.x2, b.x2) - math.max(a.x1, b.x1);
  final h = math.min(a.y2, b.y2) - math.max(a.y1, b.y1);
  return math.max(w, 0.0) * math.max(h, 0.0);
}

// Each detector's threshold applies to a box it finds alone; a weaker box
// counts when the other detector found the same seat.
const _seatSupport = 0.20;
const _detectorSupport = 0.15;
const _weakPairMinSum = 0.50;
const _weakPairMinIou = 0.50;
const _duplicateIou = 0.6;
const _duplicateInside = 0.95;
const _matchContained = 0.85;

double _iou(OnDeviceBox a, OnDeviceBox b) {
  final inter = _inter(a, b);
  return inter / math.max(a.area + b.area - inter, 1e-6);
}

double _matchScore(OnDeviceBox trained, OnDeviceBox seat) {
  final inter = _inter(trained, seat);
  if (inter <= 0) return 0;
  final iou = inter / (trained.area + seat.area - inter);
  final inside = inter / math.max(seat.area, 1e-6);
  if (iou >= 0.3 || (inside >= 0.7 && iou >= 0.15)) return iou;
  if (inter / math.max(trained.area, 1e-6) >= _matchContained) return 0.15;
  return 0;
}

(int?, double) _bestMatch(OnDeviceBox s, List<OnDeviceBox> candidates) {
  int? best;
  var bestScore = 0.0;
  for (final (i, d) in candidates.indexed) {
    if (!_cocoSeats.contains(d.label) && d.label != 'seat') continue;
    final score = _matchScore(s, d);
    if (score > bestScore) {
      best = i;
      bestScore = score;
    }
  }
  return (best, bestScore);
}

/// Most confident first; equal ones keep their order (as Python's sort).
List<OnDeviceBox> _byConfidence(List<OnDeviceBox> boxes) {
  final order = [for (var i = 0; i < boxes.length; i++) i]..sort((a, b) {
      final c = boxes[b].confidence.compareTo(boxes[a].confidence);
      return c != 0 ? c : a.compareTo(b);
    });
  return [for (final i in order) boxes[i]];
}

bool _isDuplicate(OnDeviceBox kept, OnDeviceBox d) =>
    _iou(kept, d) >= _duplicateIou || (d.area < kept.area && _inter(kept, d) >= _duplicateInside * d.area);

List<OnDeviceBox> _oneBoxPerSeat(List<OnDeviceBox> detections) {
  final kept = <OnDeviceBox>[];
  for (final d in _byConfidence(detections)) {
    if (_cocoSeats.contains(d.label) && kept.any((k) => _cocoSeats.contains(k.label) && _isDuplicate(k, d))) continue;
    kept.add(d);
  }
  return [for (final d in detections) if (kept.any((k) => identical(k, d))) d];
}

/// Links seat-model boxes to the detector's chairs, couches and benches; the
/// rest become plain "seat"s. Seat-model boxes below [seatConfidence] count
/// only where the detector saw a seat; [weak] chairs, couches and benches
/// count when the seat model confirms them. Every seat is one box.
(List<OnDeviceBox>, List<_Verdict>) mergeSeats(
  List<OnDeviceBox> detections,
  List<OnDeviceBox> seats, {
  List<OnDeviceBox> weak = const [],
  double seatConfidence = 0,
}) {
  final merged = _oneBoxPerSeat(detections);
  final weakSeats = [
    for (final d in weak)
      if (_cocoSeats.contains(d.label) && d.confidence >= _detectorSupport) d,
  ];
  final verdicts = <_Verdict>[];
  final ordered = _byConfidence(seats);
  for (final s in ordered.where((s) => s.confidence >= seatConfidence)) {
    var (best, _) = _bestMatch(s, merged);
    if (best == null) {
      merged.add(OnDeviceBox('seat', s.confidence, s.x1, s.y1, s.x2, s.y2));
      best = merged.length - 1;
    }
    verdicts.add(_Verdict(best, s.label, s.confidence));
  }
  for (final s in ordered.where((s) => _seatSupport <= s.confidence && s.confidence < seatConfidence)) {
    var (best, _) = _bestMatch(s, merged);
    if (best == null) {
      final (w, score) = _bestMatch(s, weakSeats);
      if (w == null || score < _weakPairMinIou || s.confidence + weakSeats[w].confidence < _weakPairMinSum) continue;
      merged.add(weakSeats.removeAt(w));
      best = merged.length - 1;
    }
    verdicts.add(_Verdict(best, s.label, s.confidence));
  }
  return (merged, verdicts);
}

// ----------------------------------------------------------------- context
const _seatLabels = {'chair', 'couch', 'bench', 'seat'};
const _multiSeat = {'couch', 'bench'};
const _surfaces = {'dining table', 'bed', 'couch', 'chair', 'bench', 'toilet', 'sink', 'refrigerator'};
const _portable = {
  'cell phone', 'cup', 'bottle', 'wine glass', 'book', 'laptop', 'remote', 'keyboard', 'mouse', 'backpack',
  'handbag', 'suitcase', 'umbrella', 'bowl', 'scissors', 'clock', 'vase', 'teddy bear', 'toothbrush', 'banana',
  'apple', 'orange', 'sandwich', 'pizza', 'donut', 'cake', 'fork', 'knife', 'spoon', 'tie', 'sports ball',
};
const _belongings = {'backpack', 'handbag', 'suitcase', 'laptop', 'book', 'umbrella', 'cell phone'};
const _statusOrder = {'POTENTIALLY_UNOCCUPIED': 0, 'UNCERTAIN': 1, 'HAS_OBJECT': 2, 'LIKELY_OCCUPIED': 3};
const _trainedStatus = {
  'occupied': 'LIKELY_OCCUPIED',
  'unoccupied': 'POTENTIALLY_UNOCCUPIED',
  'with_object': 'HAS_OBJECT',
};
const _occupancyClasses = ['occupied', 'unoccupied', 'with_object'];
// A chair the seat model judged: its verdict is weighed with what the detector
// sees on the chair (as on the server).
const _fusionModelWeight = 0.70;
const _fusionWeakModelWeight = 0.60;
const _fusionMinMargin = 0.04;
const _fusionFreeMin = 0.45;
const _fusionUnseenShare = 0.20;
const _maxDescribed = 5;
const _disclaimer = 'SmartSight gives assistive information from a single camera image. Results are '
    'estimates and can be wrong or incomplete. Keep using your cane, guide dog or other '
    'mobility aid, and confirm important information before relying on it.';

String _plural(String label, int n) {
  if (n == 1) return '${'aeiou'.contains(label[0]) ? 'an' : 'a'} $label';
  const irregular = {
    'person': 'people', 'couch': 'couches', 'bench': 'benches', 'knife': 'knives', 'sandwich': 'sandwiches',
    'bus': 'buses', 'wine glass': 'wine glasses', 'glass': 'glasses', 'mouse': 'mice',
  };
  return '$n ${irregular[label] ?? '${label}s'}';
}

String _join(List<String> parts) =>
    parts.length <= 1 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';

String _f2(double v) => v.toStringAsFixed(2);
String _pct(double v) => '${(v * 100).round()}%';

class _Obj {
  _Obj(this.id, this.box, this.position, this.distance);
  final int id;
  final OnDeviceBox box;
  final Map<String, Object> position;
  final Map<String, Object>? distance;
  String get label => box.label;
  double get confidence => box.confidence;
  double get areaRatio => position['area_ratio']! as double;
  int get clock => position['clock_direction']! as int;
}

class _Seat {
  _Seat(this.obj, this.status, this.confidence, this.evidence, this.source);
  final _Obj obj;
  final String status;
  final double confidence;
  final List<String> evidence;
  final String source;

  Map<String, Object> toJson() => {
        'detection_id': obj.id,
        'label': obj.label,
        'status': status,
        'confidence': (math.min(confidence, 0.95) * 100).roundToDouble() / 100,
        'evidence': evidence,
        'position': obj.position,
        'source': source,
      };
}

class _Reasoner {
  _Reasoner(this.width, this.height, this.fov);

  final int width, height;
  final double fov;

  Map<String, Object?> analyse(
    List<OnDeviceBox> boxes, {
    required String task,
    required String? target,
    required List<_Verdict>? verdicts,
    required Map<String, Object?> frame,
  }) {
    final objs = [
      for (final (i, b) in boxes.indexed)
        _Obj(i, b, relativePosition(b, width, height, fov), estimateDistance(b.label, b, width, height, fov)),
    ];
    final relationships = _onTopOf(objs);
    final seats = _seats(objs, verdicts);
    final (List<int> relevant, Map<String, Object> guidance) = switch (task) {
      'find_object' => _findObject(objs, relationships, target),
      'find_seat' => _findSeat(seats),
      _ => _describe(objs, seats),
    };
    var rels = relationships;
    if (task != 'describe_surroundings' && relevant.isNotEmpty) {
      rels = [for (final r in rels) if (relevant.contains(r.$1.id) || relevant.contains(r.$2.id)) r];
    }
    return {
      'task': task,
      'frame': frame,
      'relevant_object_ids': relevant,
      'relationships': [
        for (final (item, surface, conf, evidence) in rels)
          {
            'type': 'on_top_of',
            'subject_label': item.label,
            'object_label': surface.label,
            'confidence': conf,
            'evidence': evidence,
          },
      ],
      'seats': [for (final s in seats) s.toJson()],
      'guidance': guidance,
      'reasoner': {
        'name': 'rule_based_context (on this phone)',
        'is_trained_model': false,
        'description': 'The server\'s rules, run on the phone in offline mode.',
      },
      'disclaimer': _disclaimer,
    };
  }

  // -- relationships: only "on top of" is used in spoken guidance.
  List<(_Obj, _Obj, double, List<String>)> _onTopOf(List<_Obj> objs) {
    final out = <(_Obj, _Obj, double, List<String>)>[];
    for (final item in objs) {
      for (final surface in objs) {
        if (item.id == surface.id || !_portable.contains(item.label) || !_surfaces.contains(surface.label)) continue;
        final ib = item.box, sb = surface.box;
        if (ib.area >= sb.area) continue;
        final w = math.min(ib.x2, sb.x2) - math.max(ib.x1, sb.x1);
        final hOv = math.max(w, 0.0) / math.max(math.min(ib.width, sb.width), 1e-6);
        final bottomInUpper = sb.y1 - 0.1 * sb.height <= ib.y2 && ib.y2 <= sb.y1 + 0.6 * sb.height;
        if (hOv < 0.6 || !bottomInUpper) continue;
        final geometry = math.min(1.0, 0.5 + 0.5 * hOv);
        final conf = (geometry * math.min(item.confidence, surface.confidence) * 0.9 * 100).roundToDouble() / 100;
        out.add((item, surface, conf, [
          "${_pct(hOv)} of the ${item.label}'s width lies over the ${surface.label}",
          'the ${item.label}\'s bottom edge is within the upper part of the ${surface.label}\'s box',
          '2-D image overlap only; depth is not measured, so this is a candidate relationship',
        ]));
      }
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return out.take(40).toList();
  }

  // -- seats
  List<_Seat> _seats(List<_Obj> objs, List<_Verdict>? verdicts) {
    final people = objs.where((o) => o.label == 'person').toList();
    final belongings = objs.where((o) => _belongings.contains(o.label)).toList();
    final byObject = <int, List<_Verdict>>{};
    for (final v in verdicts ?? const <_Verdict>[]) {
      byObject.putIfAbsent(v.index, () => []).add(v);
    }
    final out = <_Seat>[];
    for (final seat in objs.where((o) => _seatLabels.contains(o.label))) {
      final seen = byObject[seat.id];
      if (seen != null && seen.isNotEmpty && _multiSeat.contains(seat.label)) {
        out.add(_trainedSeat(seat, seen, people));
        continue;
      }
      if (seen != null && seen.isNotEmpty) {
        out.add(_fusedSeat(seat, seen, people, belongings));
        continue;
      }
      final s = _ruleSeat(seat, people, belongings);
      if (verdicts != null) {
        s.evidence.insert(1, 'the seat-occupancy model did not find this seat, so geometric rules were used');
      }
      out.add(s);
    }
    out.sort((a, b) {
      final o = _statusOrder[a.status]!.compareTo(_statusOrder[b.status]!);
      return o != 0 ? o : b.confidence.compareTo(a.confidence);
    });
    return out;
  }

  _Seat _trainedSeat(_Obj seat, List<_Verdict> seen, List<_Obj> people) {
    seen = [...seen]..sort((a, b) => b.confidence.compareTo(a.confidence));
    var verdict = seen.first;
    if (_multiSeat.contains(seat.label)) {
      verdict = seen.where((o) => o.occupancy == 'unoccupied').firstOrNull ??
          seen.where((o) => o.occupancy == 'with_object').firstOrNull ??
          seen.first;
    }
    var status = _trainedStatus[verdict.occupancy]!;
    var conf = math.min(verdict.confidence, 0.95);
    final noun = _multiSeat.contains(seat.label) ? 'a place on the ${seat.label}' : 'the ${seat.label}';
    final evidence = [
      '${seat.label} detected with confidence ${_f2(seat.confidence)}',
      'trained seat-occupancy model: $noun is ${verdict.occupancy.replaceAll('_', ' ')} '
          '(confidence ${_f2(verdict.confidence)})',
      if (seen.length > 1)
        'the model\'s other verdicts here: ${[
          for (final o in seen)
            if (!identical(o, verdict)) '${o.occupancy.replaceAll('_', ' ')} (${_f2(o.confidence)})',
        ].join(', ')}',
    ];
    if (status == 'POTENTIALLY_UNOCCUPIED') {
      if (people.any((p) => _sitsOn(p, seat))) {
        status = 'UNCERTAIN';
        conf *= 0.5;
        evidence.add("but a person's box covers much of the ${seat.label}, so someone may be sitting there");
      } else if (verdict.confidence < 0.5) {
        status = 'UNCERTAIN';
        conf *= 0.8;
        evidence.add('the model is not confident that it is free');
      }
      evidence.add('a person or object hidden from the camera cannot be ruled out');
    } else if (status == 'HAS_OBJECT') {
      evidence.add('something is on it; it may be in use or reserved');
    }
    return _Seat(seat, status, conf, evidence, 'trained_model');
  }

  static Map<String, double> _modelScores(List<_Verdict> seen) {
    final scores = {for (final k in _occupancyClasses) k: 0.0};
    for (final o in seen) {
      scores[o.occupancy] = math.max(scores[o.occupancy]!, o.confidence);
    }
    final unseen = _fusionUnseenShare * (1.0 - scores.values.reduce(math.max));
    for (final k in _occupancyClasses) {
      if (scores[k] == 0.0) scores[k] = unseen;
    }
    var total = 0.0;
    for (final k in _occupancyClasses) {
      total += scores[k]!;
    }
    return {for (final k in _occupancyClasses) k: scores[k]! / total};
  }

  (Map<String, double>, String?) _sceneScores(_Obj seat, List<_Obj> people, List<_Obj> belongings) {
    final sb = seat.box;
    var bestCover = 0.0;
    _Obj? bestPerson;
    for (final p in people) {
      final cover = _inter(p.box, sb) / math.max(sb.area, 1e-6);
      if (cover > bestCover) {
        bestCover = cover;
        bestPerson = p;
      }
    }
    if (bestPerson != null && _sitsOn(bestPerson, seat)) {
      final s = math.min(0.95, 0.6 + 0.5 * bestCover) * math.sqrt(bestPerson.confidence);
      return (
        {'occupied': s, 'unoccupied': (1 - s) * 0.6, 'with_object': (1 - s) * 0.4},
        "a person's box covers ${_pct(bestCover)} of the ${seat.label}",
      );
    }
    if (bestPerson != null && bestCover >= 0.08) {
      return (
        {'occupied': 0.45, 'unoccupied': 0.40, 'with_object': 0.15},
        "a person's box overlaps ${_pct(bestCover)} of the ${seat.label}",
      );
    }
    final items = [
      for (final b in belongings)
        if (_inter(b.box, sb) >= 0.5 * b.box.area && b.box.area < sb.area) b,
    ];
    if (items.isNotEmpty) {
      return (
        {'occupied': 0.15, 'unoccupied': 0.15, 'with_object': 0.70},
        '${_join([for (final b in items) _plural(b.label, 1)])} appear on the ${seat.label}',
      );
    }
    return ({'occupied': 0.25, 'unoccupied': 0.55, 'with_object': 0.20}, null);
  }

  _Seat _fusedSeat(_Obj seat, List<_Verdict> seen, List<_Obj> people, List<_Obj> belongings) {
    final order = [for (var i = 0; i < seen.length; i++) i]..sort((a, b) {
        final c = seen[b].confidence.compareTo(seen[a].confidence);
        return c != 0 ? c : a.compareTo(b);
      });
    seen = [for (final i in order) seen[i]];
    final verdict = seen.first;
    final model = _modelScores(seen);
    final (scene, observed) = _sceneScores(seat, people, belongings);
    final weight = verdict.confidence >= 0.5 ? _fusionModelWeight : _fusionWeakModelWeight;
    final fused = {for (final k in _occupancyClasses) k: weight * model[k]! + (1 - weight) * scene[k]!};
    final ranked = [for (var i = 0; i < _occupancyClasses.length; i++) i]..sort((a, b) {
        final c = fused[_occupancyClasses[b]]!.compareTo(fused[_occupancyClasses[a]]!);
        return c != 0 ? c : a.compareTo(b);
      });
    final top = _occupancyClasses[ranked[0]], second = _occupancyClasses[ranked[1]];
    var status = _trainedStatus[top]!;
    var conf = fused[top]!;
    final evidence = [
      '${seat.label} detected with confidence ${_f2(seat.confidence)}',
      'trained seat-occupancy model: the ${seat.label} is ${verdict.occupancy.replaceAll('_', ' ')} '
          '(confidence ${_f2(verdict.confidence)})',
      if (seen.length > 1)
        "the model's other verdicts here: ${[
          for (final o in seen.skip(1)) '${o.occupancy.replaceAll('_', ' ')} (${_f2(o.confidence)})',
        ].join(', ')}",
      ?observed,
    ];
    final sitter = people.any((p) => _sitsOn(p, seat));
    if (fused[top]! - fused[second]! < _fusionMinMargin) {
      status = 'UNCERTAIN';
      conf *= 0.6;
      evidence.add('it may be ${top.replaceAll('_', ' ')} or ${second.replaceAll('_', ' ')}');
    } else if (status == 'POTENTIALLY_UNOCCUPIED' && (sitter || fused[top]! < _fusionFreeMin)) {
      status = 'UNCERTAIN';
      conf *= 0.6;
      evidence.add(sitter ? 'someone may be sitting there' : 'it is not clear that it is free');
    }
    if (status == 'POTENTIALLY_UNOCCUPIED') {
      evidence.add('a person or object hidden from the camera cannot be ruled out');
    } else if (status == 'HAS_OBJECT') {
      evidence.add('something is on it; it may be in use or reserved');
    }
    return _Seat(seat, status, conf, evidence, 'trained_model');
  }

  static bool _sitsOn(_Obj p, _Obj seat) {
    if (_multiSeat.contains(seat.label)) return false;
    final pb = p.box, sb = seat.box;
    final cover = _inter(pb, sb) / math.max(sb.area, 1e-6);
    final cx = (pb.x1 + pb.x2) / 2;
    return cover >= 0.30 && sb.x1 <= cx && cx <= sb.x2 && pb.y2 >= sb.y1 + 0.3 * sb.height;
  }

  _Seat _ruleSeat(_Obj seat, List<_Obj> people, List<_Obj> belongings) {
    final sb = seat.box;
    final evidence = ['${seat.label} detected with confidence ${_f2(seat.confidence)}'];
    var bestCover = 0.0;
    _Obj? bestPerson;
    for (final p in people) {
      final cover = _inter(p.box, sb) / math.max(sb.area, 1e-6);
      if (cover > bestCover) {
        bestCover = cover;
        bestPerson = p;
      }
    }
    var sitting = false;
    if (bestPerson != null) {
      final pb = bestPerson.box;
      final cx = (pb.x1 + pb.x2) / 2;
      sitting = sb.x1 <= cx && cx <= sb.x2 && pb.y2 >= sb.y1 + 0.3 * sb.height;
    }
    String status;
    double conf;
    if (bestPerson != null && bestCover >= 0.30 && sitting) {
      evidence.add("a person's box covers ${_pct(bestCover)} of the ${seat.label}");
      evidence.add('the person is centred over the seat and extends into its lower part');
      status = 'LIKELY_OCCUPIED';
      conf = math.min(0.9, 0.5 + 0.5 * bestCover) * math.sqrt(math.min(seat.confidence, bestPerson.confidence));
      if (_multiSeat.contains(seat.label) && bestCover < 0.5) {
        status = 'UNCERTAIN';
        evidence.add('a ${seat.label} can seat several people; part of it may still be free');
        conf *= 0.8;
      }
    } else if (bestPerson != null && bestCover >= 0.08) {
      status = 'UNCERTAIN';
      evidence.add("a person's box overlaps ${_pct(bestCover)} of the ${seat.label}; "
          'they may be sitting, standing next to it or behind it');
      conf = 0.5 * seat.confidence;
    } else {
      final onSeat = [
        for (final b in belongings)
          if (_inter(b.box, sb) >= 0.5 * b.box.area && b.box.area < sb.area) b,
      ];
      if (onSeat.isNotEmpty) {
        status = 'UNCERTAIN';
        evidence.add('${_join([for (final b in onSeat) _plural(b.label, 1)])} appear on the ${seat.label}; '
            'it may be in use or reserved');
        conf = 0.5 * seat.confidence;
      } else if (seat.confidence < 0.5) {
        status = 'UNCERTAIN';
        evidence.add('seat detection confidence is low');
        conf = 0.4 * seat.confidence;
      } else {
        status = 'POTENTIALLY_UNOCCUPIED';
        evidence.add('no person detected overlapping the ${seat.label}');
        conf = 0.75 * seat.confidence;
      }
    }
    evidence.add('a person or object hidden from the camera cannot be ruled out');
    return _Seat(seat, status, math.min(conf, 0.9), evidence, 'rules');
  }

  // -- guidance
  String _where(_Obj o) {
    var text = '${(o.position['description']! as String).split(',').first}, at ${o.position['clock_label']}';
    final d = o.distance;
    if (d != null) text += ', ${spokenDistance(d['metres']! as double)}';
    return text;
  }

  static Map<String, Object> _guidance(String message, double confidence, List<String> evidence,
          {List<String> details = const [], List<int> targets = const []}) =>
      {
        'message': message,
        'details': details,
        'confidence': (confidence.clamp(0.0, 1.0) * 100).roundToDouble() / 100,
        'evidence': evidence,
        'target_ids': targets,
      };

  (List<int>, Map<String, Object>) _describe(List<_Obj> objs, List<_Seat> seats) {
    if (objs.isEmpty) {
      return (
        <int>[],
        _guidance('I did not detect any recognisable objects. Try pointing the camera at a different area.', 0.3,
            ['no detections above the confidence threshold']),
      );
    }
    final counts = <String, int>{};
    for (final o in objs) {
      counts[o.label] = (counts[o.label] ?? 0) + 1;
    }
    final ordered = counts.entries.toList()
      ..sort((a, b) => a.value != b.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key));
    var summary = _join([for (final e in ordered.take(_maxDescribed)) _plural(e.key, e.value)]);
    if (ordered.length > _maxDescribed) summary += ', and ${ordered.length - _maxDescribed} other kinds of object';
    final prominent = [...objs]..sort((a, b) => (b.areaRatio * b.confidence).compareTo(a.areaRatio * a.confidence));
    final top = prominent.first;
    var message = 'I can see $summary. The most prominent is a ${top.label} ${_where(top)}.';
    final free = seats.where((s) => s.status == 'POTENTIALLY_UNOCCUPIED').firstOrNull;
    if (free != null) message += ' A ${free.obj.label} may be free.';
    return (
      [for (final o in prominent.take(_maxDescribed)) o.id],
      _guidance(
        message,
        objs.map((o) => o.confidence).reduce((a, b) => a + b) / objs.length,
        ['${objs.length} detections above threshold', 'prominence = box area x confidence'],
        details: [for (final o in prominent.take(_maxDescribed)) '${o.label}: ${_where(o)}'],
        targets: [top.id],
      ),
    );
  }

  (List<int>, Map<String, Object>) _findObject(
      List<_Obj> objs, List<(_Obj, _Obj, double, List<String>)> rels, String? target) {
    if (target == null || target.isEmpty) {
      return (<int>[], _guidance('Which object should I look for?', 0, ['no target object was given']));
    }
    if (!kCocoClasses.contains(target)) {
      return (
        <int>[],
        _guidance('The current detector cannot recognise a $target.', 0,
            ["'$target' is not one of the detector's supported classes"]),
      );
    }
    final matches = objs.where((o) => o.label == target).toList()
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    if (matches.isEmpty) {
      return (
        <int>[],
        _guidance("I can't see a $target in this view. Move the camera slowly and try again.", 0.4,
            ["no '$target' detection above the confidence threshold in this frame"]),
      );
    }
    final best = matches.first;
    final name = '${target[0].toUpperCase()}${target.substring(1)}';
    var message = '$name ${_where(best)}.';
    final evidence = ["'$target' detected with confidence ${_f2(best.confidence)}"];
    final on = rels.where((r) => r.$1.id == best.id).firstOrNull;
    if (on != null) {
      message = '$name ${_where(best)}, possibly on the ${on.$2.label}.';
      evidence.add('candidate relationship: on top of ${on.$2.label} (${_f2(on.$3)})');
    }
    if (matches.length > 1) message += ' I see ${matches.length} in total.';
    return (
      [for (final o in matches) o.id],
      _guidance(message, best.confidence, evidence,
          details: [for (final o in matches.take(_maxDescribed)) '${o.label} (${_pct(o.confidence)}): ${_where(o)}'],
          targets: [best.id]),
    );
  }

  (List<int>, Map<String, Object>) _findSeat(List<_Seat> seats) {
    if (seats.isEmpty) {
      return (
        <int>[],
        _guidance("I can't see a chair, sofa or bench in this view.", 0.4,
            ['no seat-class detections (chair, couch, bench, or the seat-occupancy model)']),
      );
    }
    final best = seats.first;
    final obj = best.obj;
    final message = switch (best.status) {
      'POTENTIALLY_UNOCCUPIED' => 'A ${obj.label} that may be free is ${_where(obj)}. Check by touch before sitting.',
      'UNCERTAIN' => "There is a ${obj.label} ${_where(obj)}, but I can't tell if it is free.",
      'HAS_OBJECT' => 'There is a ${obj.label} ${_where(obj)}, but something is on it.',
      _ => seats.length > 1
          ? 'The ${obj.label}s I can see appear to be occupied.'
          : 'The ${obj.label} ${_where(obj)} appears to be occupied.',
    };
    return (
      [for (final s in seats) s.obj.id],
      _guidance(message, best.confidence, best.evidence,
          details: [
            for (final s in seats)
              '${s.obj.label}: ${s.status} (${_f2((math.min(s.confidence, 0.95) * 100).roundToDouble() / 100)})',
          ],
          targets: [obj.id]),
    );
  }
}
