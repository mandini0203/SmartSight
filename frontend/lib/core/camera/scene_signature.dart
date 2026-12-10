import 'dart:typed_data';

/// A tiny brightness thumbnail of a camera frame, used to notice that the
/// camera now points at something else.
class SceneSignature {
  const SceneSignature(this.cells);

  static const columns = 16;
  static const rows = 12;

  /// Average brightness difference (0..255) that counts as a new view.
  static const changeThreshold = 14.0;

  final Uint8List cells;

  /// Samples the luma plane of a frame; cheap enough for every frame.
  factory SceneSignature.fromLuma(Uint8List luma, int width, int height, int stride) {
    final out = Uint8List(columns * rows);
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < columns; c++) {
        var sum = 0;
        for (var i = 0; i < 4; i++) {
          for (var j = 0; j < 4; j++) {
            final y = (r * 4 + i) * height ~/ (rows * 4);
            final x = (c * 4 + j) * width ~/ (columns * 4);
            sum += luma[y * stride + x];
          }
        }
        out[r * columns + c] = sum >> 4;
      }
    }
    return SceneSignature(out);
  }

  /// Mean cell difference, ignoring overall brightness (auto exposure).
  double difference(SceneSignature other) {
    final n = cells.length;
    var shift = 0;
    for (var i = 0; i < n; i++) {
      shift += cells[i] - other.cells[i];
    }
    final mean = shift / n;
    var total = 0.0;
    for (var i = 0; i < n; i++) {
      total += (cells[i] - other.cells[i] - mean).abs();
    }
    return total / n;
  }

  bool isDifferentView(SceneSignature other) => difference(other) > changeThreshold;
}
