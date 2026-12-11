"""Fine-tunes YOLOv8n to find doors and exit signs (see make_door_sign_dataset.py).

  .venv/Scripts/python scripts/train_door_sign.py [--epochs 40]

The best weights are copied to models/door_sign_yolov8/best.pt.
"""

from __future__ import annotations

import argparse
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", type=Path, default=ROOT / "datasets" / "door_sign_yolo" / "data.yaml")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--imgsz", type=int, default=640)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--freeze", type=int, default=0, help="freeze the first N layers (backbone = 10)")
    args = ap.parse_args()

    from ultralytics import YOLO

    model = YOLO(str(ROOT / "models" / "yolov8n.pt"))  # COCO-pretrained start
    model.train(data=str(args.data), epochs=args.epochs, imgsz=args.imgsz, batch=args.batch, device="cpu",
                workers=args.workers, freeze=args.freeze or None, patience=12, project=str(ROOT / "runs"), name="door_sign", exist_ok=True,
                plots=True, seed=7, close_mosaic=8, degrees=3.0, fliplr=0.5, scale=0.5)
    best = ROOT / "runs" / "door_sign" / "weights" / "best.pt"
    out = ROOT / "models" / "door_sign_yolov8"
    out.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(best, out / "best.pt")
    print(f"Saved {out / 'best.pt'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
