import 'dart:typed_data';

import 'package:flutter/services.dart';

/// The detector's 80 COCO classes, in model order.
const List<String> kCocoClasses = [
  'person', 'bicycle', 'car', 'motorcycle', 'airplane', 'bus', 'train', 'truck', 'boat', 'traffic light',
  'fire hydrant', 'stop sign', 'parking meter', 'bench', 'bird', 'cat', 'dog', 'horse', 'sheep', 'cow',
  'elephant', 'bear', 'zebra', 'giraffe', 'backpack', 'umbrella', 'handbag', 'tie', 'suitcase', 'frisbee',
  'skis', 'snowboard', 'sports ball', 'kite', 'baseball bat', 'baseball glove', 'skateboard', 'surfboard',
  'tennis racket', 'bottle', 'wine glass', 'cup', 'fork', 'knife', 'spoon', 'bowl', 'banana', 'apple',
  'sandwich', 'orange', 'broccoli', 'carrot', 'hot dog', 'pizza', 'donut', 'cake', 'chair', 'couch',
  'potted plant', 'bed', 'dining table', 'toilet', 'tv', 'laptop', 'mouse', 'remote', 'keyboard',
  'cell phone', 'microwave', 'oven', 'toaster', 'sink', 'refrigerator', 'book', 'clock', 'vase', 'scissors',
  'teddy bear', 'hair drier', 'toothbrush',
];

/// TFLite copies of the server's models, shipped inside the app.
enum OnDeviceModel {
  objects('assets/models/yolov8n_float16.tflite', kCocoClasses, 0.35, 0.15),
  seats('assets/models/seat_occupancy_float16.tflite', ['occupied', 'unoccupied', 'with_object'], 0.40, 0.20);

  const OnDeviceModel(this.asset, this.classes, this.confidence, this.runConfidence);

  final String asset;
  final List<String> classes;

  /// The same thresholds as the server.
  final double confidence;

  /// The model runs down to this; weaker boxes are used only to confirm the
  /// other model's seats (as on the server).
  final double runConfidence;
}

class OnDeviceBox {
  const OnDeviceBox(this.label, this.confidence, this.x1, this.y1, this.x2, this.y2);

  final String label;
  final double confidence;
  final double x1, y1, x2, y2;

  double get width => x2 - x1;
  double get height => y2 - y1;
  double get area => (x2 - x1).clamp(0, double.infinity) * (y2 - y1).clamp(0, double.infinity);
}

class OnDeviceOutput {
  const OnDeviceOutput(this.width, this.height, this.boxes, this.milliseconds);

  final int width, height;
  final List<OnDeviceBox> boxes;
  final double milliseconds;
}

/// Runs the bundled models. Android only; tests use a fake.
abstract class OnDeviceModels {
  /// Loads every model once. Throws if a model cannot be used.
  Future<void> load();

  Future<OnDeviceOutput> detect(OnDeviceModel model, Uint8List jpeg);
}

class PlatformOnDeviceModels implements OnDeviceModels {
  static const _channel = MethodChannel('smartsight/on_device');
  Future<void>? _loading;

  @override
  Future<void> load() => _loading ??= _load().catchError((Object e) {
        _loading = null;
        throw e;
      });

  Future<void> _load() async {
    for (final m in OnDeviceModel.values) {
      final r = await _channel.invokeMapMethod<String, Object?>('load', {'name': m.name, 'asset': m.asset});
      final classes = r?['classes'] as int?;
      if (classes != m.classes.length) {
        throw StateError('${m.asset} has $classes classes, expected ${m.classes.length}.');
      }
    }
  }

  @override
  Future<OnDeviceOutput> detect(OnDeviceModel model, Uint8List jpeg) async {
    await load();
    final r = (await _channel.invokeMapMethod<String, Object?>('detect', {
      'name': model.name,
      'jpeg': jpeg,
      'confidence': model.runConfidence,
      'iou': 0.45,
      'maxResults': 50,
    }))!;
    return OnDeviceOutput(
      r['width']! as int,
      r['height']! as int,
      [
        for (final row in (r['detections']! as List).cast<List<Object?>>())
          OnDeviceBox(
            model.classes[(row[0]! as num).toInt()],
            (row[1]! as num).toDouble(),
            (row[2]! as num).toDouble(),
            (row[3]! as num).toDouble(),
            (row[4]! as num).toDouble(),
            (row[5]! as num).toDouble(),
          ),
      ],
      (r['ms']! as num).toDouble(),
    );
  }
}
