import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'scene_signature.dart';

/// One captured still frame.
class CapturedFrame {
  CapturedFrame({required this.jpeg, required this.capturedAt, required this.id, this.signature, this.aspectRatio, this.zoom = 1});

  final Uint8List jpeg;
  final DateTime capturedAt;
  final String id;

  /// What the view looked like, for noticing that the camera has moved on.
  final SceneSignature? signature;

  /// Upright width / height, when it can differ from the preview's.
  final double? aspectRatio;

  /// Camera zoom when the frame was taken.
  final double zoom;
}

enum CameraState { uninitialised, initialising, ready, permissionDenied, unavailable }

/// Source of camera frames and the live preview.
abstract class FrameSource extends ChangeNotifier {
  CameraState get state;
  String? get errorMessage;
  Future<void> initialise();
  Future<CapturedFrame> capture();

  /// Camera zoom; [minZoom] equals [maxZoom] when the camera cannot zoom.
  double get zoom => 1;
  double get minZoom => 1;
  double get maxZoom => 1;
  bool get canZoom => state == CameraState.ready && maxZoom > minZoom;
  Future<void> setZoom(double value) async {}

  /// The newest live frame, for continuous detection. Sources without a live
  /// stream take a photo instead.
  Future<CapturedFrame> captureLive() => capture();
  Future<void> stopLive() async {}

  /// Whether the camera now shows something else than in [frame].
  bool viewChangedSince(CapturedFrame frame) => false;

  /// Live preview widget; only valid when [state] is [CameraState.ready].
  Widget buildPreview();

  /// Preview aspect ratio as width / height in portrait.
  double get previewAspectRatio;
  Future<void> release();

  int _leases = 0;

  /// Screens showing the camera take a lease; the camera is released when the
  /// last lease ends, so stacked camera screens do not fight over it.
  Future<void> acquire() async {
    _leases++;
    await initialise();
  }

  Future<void> releaseLease() async {
    if (_leases > 0) _leases--;
    if (_leases == 0) await release();
  }

  /// App went to background: free the camera but remember the leases.
  Future<void> suspend() => release();

  Future<void> resumeIfLeased() async {
    if (_leases > 0) await initialise();
  }
}

class DeviceFrameSource extends FrameSource {
  CameraController? _controller;
  CameraState _state = CameraState.uninitialised;
  String? _error;
  int _counter = 0;
  bool _capturing = false;

  static const _encoder = MethodChannel('smartsight/frames');

  /// Long side of live frames: the detector's own input size.
  static const _liveSide = 640;
  CameraImage? _latest;
  DateTime? _latestAt;
  SceneSignature? _latestSignature;
  Completer<void>? _nextFrame;
  bool _streaming = false;
  bool _streamBroken = false;

  /// More than this is too blurred to recognise anything.
  static const _usefulZoom = 6.0;
  double _zoom = 1, _minZoom = 1, _maxZoom = 1;

  @override
  double get zoom => _zoom;
  @override
  double get minZoom => _minZoom;
  @override
  double get maxZoom => _maxZoom;

  Future<void> _prepareZoom(CameraController c) async {
    try {
      _minZoom = await c.getMinZoomLevel();
      _maxZoom = math.min(await c.getMaxZoomLevel(), _usefulZoom);
    } catch (_) {
      _minZoom = _maxZoom = 1; // this camera cannot zoom
    }
    final wanted = _zoom;
    _zoom = 1;
    if (wanted != 1 && _maxZoom > _minZoom) {
      // Back from the background: keep the chosen zoom.
      try {
        final level = wanted.clamp(_minZoom, _maxZoom);
        await c.setZoomLevel(level);
        _zoom = level;
      } catch (_) {}
    }
  }

  @override
  Future<void> setZoom(double value) async {
    final c = _controller;
    if (c == null || !canZoom) {
      _zoom = 1;
      return;
    }
    final level = value.clamp(_minZoom, _maxZoom);
    if (level == _zoom) return;
    final before = _zoom;
    _zoom = level;
    notifyListeners();
    try {
      await c.setZoomLevel(level);
    } catch (_) {
      // Replaced by a newer zoom, or the camera was closed.
      if (_zoom == level) {
        _zoom = before;
        notifyListeners();
      }
    }
  }

  @override
  CameraState get state => _state;
  @override
  String? get errorMessage => _error;

  @override
  Future<void> initialise() async {
    if (_state == CameraState.ready || _state == CameraState.initialising) return;
    _state = CameraState.initialising;
    notifyListeners();
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        _fail(CameraState.unavailable, 'No camera found on this device.');
        return;
      }
      final back = cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cameras.first);
      final controller = CameraController(back, ResolutionPreset.high,
          enableAudio: false, imageFormatGroup: kIsWeb ? ImageFormatGroup.jpeg : ImageFormatGroup.yuv420);
      await controller.initialize();
      // Webcams without a torch reject any flash mode.
      if (!kIsWeb) await controller.setFlashMode(FlashMode.off);
      await _prepareZoom(controller);
      _controller = controller;
      _state = CameraState.ready;
      _error = null;
      notifyListeners();
    } on CameraException catch (e) {
      final denied = e.code.contains('AccessDenied') || e.code.contains('Permission');
      _fail(denied ? CameraState.permissionDenied : CameraState.unavailable,
          denied ? 'Camera permission was denied.' : 'The camera could not be started.');
    } catch (_) {
      _fail(CameraState.unavailable, 'The camera could not be started.');
    }
  }

  void _fail(CameraState s, String message) {
    _state = s;
    _error = message;
    notifyListeners();
  }

  @override
  Future<CapturedFrame> capture() async {
    final c = _controller;
    if (c == null || _state != CameraState.ready) {
      throw StateError('Camera is not ready');
    }
    if (_capturing) throw StateError('A capture is already in progress');
    _capturing = true;
    try {
      final zoom = _zoom;
      final file = await c.takePicture();
      final bytes = await file.readAsBytes();
      return CapturedFrame(jpeg: bytes, capturedAt: DateTime.now(), id: 'f${++_counter}', zoom: zoom);
    } finally {
      _capturing = false;
    }
  }

  void _onFrame(CameraImage image) {
    _latest = image;
    _latestAt = DateTime.now();
    final y = image.planes.first;
    _latestSignature = SceneSignature.fromLuma(y.bytes, image.width, image.height, y.bytesPerRow);
    final waiting = _nextFrame;
    _nextFrame = null;
    waiting?.complete();
  }

  @override
  Future<CapturedFrame> captureLive() async {
    final c = _controller;
    if (c == null || _state != CameraState.ready) throw StateError('Camera is not ready');
    if (kIsWeb || _streamBroken) return capture();
    try {
      if (!_streaming) {
        _streaming = true;
        await c.startImageStream(_onFrame);
      }
      if (_latest == null) {
        await (_nextFrame ??= Completer<void>()).future.timeout(const Duration(seconds: 3));
      }
      final image = _latest!;
      final at = _latestAt!;
      final signature = _latestSignature;
      final zoom = _zoom;
      _latest = null; // never analyse the same frame twice
      final [y, u, v, ...] = image.planes;
      final rotation = c.description.sensorOrientation;
      final jpeg = await _encoder.invokeMethod<Uint8List>('encode', {
        'y': y.bytes,
        'u': u.bytes,
        'v': v.bytes,
        'yStride': y.bytesPerRow,
        'uvStride': u.bytesPerRow,
        'uvPixelStride': u.bytesPerPixel ?? 1,
        'width': image.width,
        'height': image.height,
        'rotation': rotation,
        'maxSide': _liveSide,
        'quality': 80,
      });
      final upright = rotation % 180 == 0 ? image.width / image.height : image.height / image.width;
      return CapturedFrame(
          jpeg: jpeg!, capturedAt: at, id: 'v${++_counter}', signature: signature, aspectRatio: upright, zoom: zoom);
    } catch (e) {
      // Stopped or released while waiting: not a device problem.
      if (_controller != c || !_streaming) throw StateError('Camera is not ready');
      debugPrint('Live frames unavailable, using photos: $e');
      _streamBroken = true;
      await stopLive();
      return capture();
    }
  }

  @override
  Future<void> stopLive() async {
    final c = _controller;
    final wasStreaming = _streaming;
    _streaming = false;
    _latest = null;
    _latestSignature = null;
    if (!wasStreaming || c == null) return;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
  }

  @override
  bool viewChangedSince(CapturedFrame frame) {
    final then = frame.signature, now = _latestSignature;
    return then != null && now != null && now.isDifferentView(then);
  }

  @override
  double get previewAspectRatio {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return 3 / 4;
    return 1 / c.value.aspectRatio; // controller reports landscape ratio
  }

  @override
  Widget buildPreview() {
    final c = _controller;
    if (c == null) return const SizedBox.shrink();
    return CameraPreview(c);
  }

  @override
  Future<void> release() async {
    final c = _controller;
    await stopLive();
    _controller = null;
    _state = CameraState.uninitialised;
    await c?.dispose();
    notifyListeners();
  }
}
