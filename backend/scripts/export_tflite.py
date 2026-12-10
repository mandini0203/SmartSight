"""Exports the server's YOLOv8 models to TensorFlow Lite for the app's offline mode.

Ultralytics exports TFLite only on Linux and macOS, so this does it in two
steps that also work on Windows: PyTorch -> ONNX (Ultralytics), then
ONNX -> TFLite (onnx2tf). The server does not need TensorFlow, so use a
separate environment that can also import ultralytics, in a short folder
(TensorFlow's file paths exceed Windows' 260-character limit otherwise):

    py -m venv C:\\Users\\<you>\\sstf
    C:\\Users\\<you>\\sstf\\Scripts\\pip install -r requirements.txt tensorflow onnx2tf onnx onnxslim onnxruntime tf_keras sng4onnx onnx_graphsurgeon ai-edge-litert
    C:\\Users\\<you>\\sstf\\Scripts\\python scripts/export_tflite.py [more test photos]

Writes float16 TFLite models next to the originals, copies them into
frontend/assets/models/, then checks each one against the PyTorch model on
sample photos, decoding the output exactly as the app does
(OnDeviceDetector.kt).
"""

from __future__ import annotations

import shutil
import sys
import tempfile
from pathlib import Path

import cv2
import numpy as np

BACKEND = Path(__file__).resolve().parent.parent
ASSETS = BACKEND.parent / "frontend" / "assets" / "models"
MODELS = [
    # (PyTorch model, TFLite copy, app asset name, confidence used by the app)
    (BACKEND / "models" / "yolov8n.pt", BACKEND / "models" / "yolov8n_float16.tflite",
     "yolov8n_float16.tflite", 0.35),
    (BACKEND / "models" / "seat_occupancy_yolov8" / "best.pt",
     BACKEND / "models" / "seat_occupancy_yolov8" / "best_float16.tflite", "seat_occupancy_float16.tflite", 0.40),
]


def local_test_images() -> np.ndarray:
    """onnx2tf checks its conversion on sample images that it would otherwise
    download as a pickled file; these come from Ultralytics' own photos."""
    import ultralytics

    patches = []
    for f in sorted((Path(ultralytics.__file__).parent / "assets").glob("*.jpg")):
        rgb = cv2.cvtColor(cv2.imread(str(f)), cv2.COLOR_BGR2RGB)
        h, w = rgb.shape[:2]
        for i in range(10):
            y, x = (h - 256) * i // 9, (w - 256) * (9 - i) // 9
            patches.append(cv2.resize(rgb[y:y + 256, x:x + 256], (128, 128)))
    return np.stack(patches[:20]).astype(np.float32) / 255.0


def export(pt: Path, tflite: Path) -> None:
    import onnx2tf
    import onnx2tf.onnx2tf as converter
    from ultralytics import YOLO

    converter.download_test_image_data = local_test_images

    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp) / pt.name  # keeps any ONNX file next to the original untouched
        shutil.copyfile(pt, work)
        onnx = YOLO(str(work)).export(format="onnx", imgsz=640, opset=17, simplify=True, nms=False)
        out = Path(tmp) / "tf"
        onnx2tf.convert(input_onnx_file_path=str(onnx), output_folder_path=str(out), non_verbose=True)
        shutil.copyfile(next(out.glob("*_float16.tflite")), tflite)


# -- the app's decoding (OnDeviceDetector.kt), for the check -------------------
def letterbox(rgb: np.ndarray, size: int) -> tuple[np.ndarray, float, int, int]:
    h, w = rgb.shape[:2]
    scale = min(size / w, size / h)
    nw, nh = round(w * scale), round(h * scale)
    px, py = (size - nw) // 2, (size - nh) // 2
    boxed = np.full((size, size, 3), 114, np.uint8)
    boxed[py:py + nh, px:px + nw] = cv2.resize(rgb, (nw, nh), interpolation=cv2.INTER_LINEAR)
    return boxed.astype(np.float32)[None] / 255.0, scale, px, py


def app_detect(interpreter, rgb: np.ndarray, conf: float, iou: float = 0.45, max_results: int = 50):
    inp, out_d = interpreter.get_input_details()[0], interpreter.get_output_details()[0]
    size = inp["shape"][1]
    x, scale, px, py = letterbox(rgb, size)
    interpreter.set_tensor(inp["index"], x)
    interpreter.invoke()
    out = interpreter.get_tensor(out_d["index"])[0]
    shape = out.shape
    if out.shape[0] > out.shape[1]:
        out = out.T  # features x anchors
    unit = size if max(out[0].max(), out[1].max()) <= 2 else 1
    h, w = rgb.shape[:2]
    scores = out[4:]
    cls, score = scores.argmax(0), scores.max(0)
    found = []
    for a in np.nonzero(score >= conf)[0]:
        cx, cy, bw, bh = out[:4, a] * unit
        x1 = np.clip((cx - bw / 2 - px) / scale, 0, w)
        y1 = np.clip((cy - bh / 2 - py) / scale, 0, h)
        x2 = np.clip((cx + bw / 2 - px) / scale, 0, w)
        y2 = np.clip((cy + bh / 2 - py) / scale, 0, h)
        if x2 - x1 >= 1 and y2 - y1 >= 1:
            found.append((int(cls[a]), float(score[a]), np.array([x1, y1, x2, y2])))
    kept = []
    for b in sorted(found, key=lambda b: -b[1]):
        if len(kept) >= max_results:
            break
        if all(k[0] != b[0] or _iou(k[2], b[2]) <= iou for k in kept):
            kept.append(b)
    return kept, (tuple(inp["shape"]), shape)


def _iou(a, b) -> float:
    w = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    h = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = w * h
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union else 0.0


def compare(pt: Path, tflite: Path, conf: float, images: list[Path]) -> None:
    from ai_edge_litert.interpreter import Interpreter
    from ultralytics import YOLO

    model = YOLO(str(pt))
    interpreter = Interpreter(model_path=str(tflite))
    interpreter.allocate_tensors()
    for image in images:
        rgb = cv2.cvtColor(cv2.imread(str(image)), cv2.COLOR_BGR2RGB)
        r = model.predict(np.ascontiguousarray(rgb[:, :, ::-1]), imgsz=640, conf=conf, iou=0.45, verbose=False)[0]
        ref = [(int(c), float(p), b) for c, p, b in
               zip(r.boxes.cls.cpu().numpy(), r.boxes.conf.cpu().numpy(), r.boxes.xyxy.cpu().numpy())]
        got, shapes = app_detect(interpreter, rgb, conf)
        print(f"  {image.name}: PyTorch {len(ref)} boxes, TFLite {len(got)} boxes (in/out {shapes})")
        for c, p, box in ref:
            best = max((g for g in got if g[0] == c), default=None, key=lambda g: _iou(box, g[2]))
            name = model.names[c]
            if best is None:
                print(f"    {name} {p:.2f}: missing")
            else:
                print(f"    {name} {p:.2f} -> {best[1]:.2f}, IoU {_iou(box, best[2]):.3f}")


def main() -> int:
    import ultralytics

    samples = sorted((Path(ultralytics.__file__).parent / "assets").glob("*.jpg"))
    samples += [Path(a) for a in sys.argv[1:]]
    ASSETS.mkdir(parents=True, exist_ok=True)
    for pt, tflite, asset, conf in MODELS:
        print(f"Exporting {pt.relative_to(BACKEND)}")
        export(pt, tflite)
        shutil.copyfile(tflite, ASSETS / asset)
        print(f"  {tflite.relative_to(BACKEND)} ({tflite.stat().st_size / 1e6:.1f} MB) "
              f"-> frontend/assets/models/{asset}")
        compare(pt, tflite, conf, samples)
    return 0


if __name__ == "__main__":
    sys.exit(main())
