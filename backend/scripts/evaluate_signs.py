"""Measures door / sign detection on labelled photos (YOLO-format labels).

For each kind it reports precision, recall and AP50 (average precision at
IoU 0.5), the standard object-detection measures:

  precision  of the boxes reported, how many are real doors / signs
  recall     of the real doors / signs, how many were found
  AP50       precision averaged over all confidence thresholds

Usage:
  .venv/Scripts/python scripts/evaluate_signs.py DATASET_DIR --classes door=0 [--detector yolo_world|trained]
         [--split test.txt] [--limit 200]

DATASET_DIR holds images/ and labels/ (one .txt per image: class cx cy w h, normalised).
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.config import Settings  # noqa: E402


def load_labels(path: Path, w: int, h: int, wanted: dict[int, str]) -> list[tuple[str, tuple]]:
    out = []
    if not path.exists():
        return out
    for line in path.read_text().split("\n"):
        parts = line.split()
        if len(parts) != 5 or int(parts[0]) not in wanted:
            continue
        c, cx, cy, bw, bh = int(parts[0]), *map(float, parts[1:])
        out.append((wanted[c], ((cx - bw / 2) * w, (cy - bh / 2) * h, (cx + bw / 2) * w, (cy + bh / 2) * h)))
    return out


def iou(a, b) -> float:
    iw = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    ih = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = iw * ih
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def average_precision(scored: list[tuple[float, bool]], n_true: int) -> float:
    if n_true == 0:
        return float("nan")
    scored.sort(key=lambda s: -s[0])
    tp = np.cumsum([s[1] for s in scored])
    fp = np.cumsum([not s[1] for s in scored])
    recall = tp / n_true
    precision = tp / np.maximum(tp + fp, 1)
    # All-point interpolation (as in COCO / VOC 2010+).
    mrec = np.concatenate([[0], recall, [1]])
    mpre = np.concatenate([[1], precision, [0]])
    for i in range(len(mpre) - 2, -1, -1):
        mpre[i] = max(mpre[i], mpre[i + 1])
    idx = np.where(mrec[1:] != mrec[:-1])[0]
    return float(np.sum((mrec[idx + 1] - mrec[idx]) * mpre[idx + 1]))


def evaluate(detector, images: list[Path], label_dir: Path, wanted: dict[int, str], threshold: float = 0.3):
    kinds = sorted(set(wanted.values()))
    scored = {k: [] for k in kinds}
    n_true = {k: 0 for k in kinds}
    t0 = time.perf_counter()
    for path in images:
        rgb = np.asarray(Image.open(path).convert("RGB"))
        h, w = rgb.shape[:2]
        truth = load_labels(label_dir / (path.stem + ".txt"), w, h, wanted)
        preds = [c for c in detector.detect(rgb) if c.kind in scored]
        for k in kinds:
            gts = [b for kk, b in truth if kk == k]
            n_true[k] += len(gts)
            used = set()
            for c in sorted((c for c in preds if c.kind == k), key=lambda c: -c.confidence):
                best, best_iou = None, 0.5
                for i, g in enumerate(gts):
                    v = iou(c.box, g)
                    if i not in used and v >= best_iou:
                        best, best_iou = i, v
                if best is not None:
                    used.add(best)
                scored[k].append((c.confidence, best is not None))
    ms = (time.perf_counter() - t0) * 1000 / max(len(images), 1)
    report = {}
    for k in kinds:
        s = scored[k]
        kept = [ok for conf, ok in s if conf >= threshold]
        tp = sum(kept)
        report[k] = {
            "images": len(images), "objects": n_true[k],
            "precision": tp / len(kept) if kept else 0.0,
            "recall": tp / n_true[k] if n_true[k] else float("nan"),
            "ap50": average_precision(list(s), n_true[k]),
        }
    return report, ms


def image_level(detector, images: list[Path], kind: str, threshold: float) -> tuple[int, int, float]:
    """Photos in which at least one `kind` is reported at `threshold` or above."""
    hits, t0 = 0, time.perf_counter()
    for path in images:
        rgb = np.asarray(Image.open(path).convert("RGB"))
        hits += any(c.kind == kind and c.confidence >= threshold for c in detector.detect(rgb))
    return hits, len(images), (time.perf_counter() - t0) * 1000 / max(len(images), 1)


def build(kind: str, settings: Settings):
    from app.services.signs.detector import YoloWorldDoorSignDetector

    if kind == "trained":
        from app.services.signs.detector import TrainedDoorSignDetector

        d = TrainedDoorSignDetector(settings.door_sign_trained_model_path, settings.door_sign_confidence,
                                    settings.detection_image_size, settings.inference_device,
                                    YoloWorldDoorSignDetector(settings.door_sign_model_path,
                                                              settings.door_sign_confidence,
                                                              settings.detection_image_size,
                                                              settings.inference_device))
    else:
        d = YoloWorldDoorSignDetector(settings.door_sign_model_path, settings.door_sign_confidence,
                                      settings.detection_image_size, settings.inference_device)
    d.load()
    if not d.is_ready():
        raise SystemExit(d.load_error)
    return d


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("dataset", type=Path)
    ap.add_argument("--classes", default="door=0", help="kind=class_id,... e.g. door=0,exit_sign=1")
    ap.add_argument("--detector", default="yolo_world", choices=["yolo_world", "trained"])
    ap.add_argument("--split", help="text file listing image file names to use")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--threshold", type=float, default=0.3, help="confidence used for precision / recall")
    ap.add_argument("--image-level", metavar="KIND",
                    help="no labels needed: count photos where KIND is reported (e.g. exit_sign)")
    args = ap.parse_args()

    wanted = {int(v): k for k, v in (p.split("=") for p in args.classes.split(","))}
    img_dir = args.dataset / "images"
    if args.split:
        names = [n.strip() for n in Path(args.split).read_text().split("\n") if n.strip()]
        images = [img_dir / Path(n).name for n in names]
    else:
        images = sorted(p for p in img_dir.iterdir() if p.suffix.lower() in {".jpg", ".jpeg", ".png"})
    if args.limit:
        images = images[: args.limit]
    if args.image_level:
        hits, n, ms = image_level(build(args.detector, Settings()), images, args.image_level, args.threshold)
        print(f"detector={args.detector}  {args.image_level} reported in {hits}/{n} photos ({hits / max(n, 1):.0%})  "
              f"{ms:.0f} ms/image  (confidence >= {args.threshold})")
        return 0
    report, ms = evaluate(build(args.detector, Settings()), images, args.dataset / "labels", wanted, args.threshold)
    print(f"detector={args.detector}  {len(images)} images  {ms:.0f} ms/image  (precision/recall at confidence "
          f"{args.threshold})")
    for k, r in report.items():
        print(f"  {k:12} objects {r['objects']:4}  precision {r['precision']:.0%}  recall {r['recall']:.0%}  "
              f"AP50 {r['ap50']:.0%}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
