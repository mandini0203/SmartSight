"""Door and exit-sign candidate detection.

COCO-pretrained YOLOv8 has no "door" or "exit sign" class, so this component
is separate from the main detector:

* ``YoloWorldDoorSignDetector`` - pretrained open-vocabulary YOLOv8-World
  (``yolov8s-worldv2.pt``) prompted with "door", "exit sign", toilet signs and
  the male / female toilet symbols (CLIP text embeddings computed once at
  load). Not fine-tuned. Every box is then checked with transparent
  colour/shape rules, and the final confidence combines both. A "symbol" box
  must look like a flat, two-tone pictogram, so real people are not taken for
  toilet symbols.
* ``HeuristicExitSignDetector`` - OpenCV-only fallback that finds bright,
  saturated green or red rectangles typical of illuminated exit signs. It does
  not detect doors.

Outputs are *candidates* for the user to confirm, never guaranteed exits.
"""

from __future__ import annotations

import logging
import os
import threading
from pathlib import Path

import cv2
import numpy as np

os.environ.setdefault("YOLO_AUTOINSTALL", "False")
os.environ.setdefault("YOLO_OFFLINE", "True")

from app.schemas.common import ComponentInfo  # noqa: E402
from app.services.interfaces import DoorSignDetector, RawSignCandidate  # noqa: E402

logger = logging.getLogger("smartsight.signs")

PROMPTS = {
    "exit sign": "exit_sign",
    "door": "door",
    "restroom sign": "restroom_sign",
    "toilet sign": "restroom_sign",
    "male toilet symbol": "men",
    "female toilet symbol": "women",
}
SYMBOL_GENDER = {"men", "women"}


def sign_colour_evidence(rgb_patch: np.ndarray) -> tuple[float, str | None, list[str]]:
    """Fraction of bright saturated green / red pixels typical of exit signs."""
    if rgb_patch.size == 0:
        return 0.0, None, ["empty region"]
    hsv = cv2.cvtColor(rgb_patch, cv2.COLOR_RGB2HSV)
    h, s, v = hsv[..., 0], hsv[..., 1], hsv[..., 2]
    vivid = (s >= 90) & (v >= 90)
    green = vivid & (h >= 40) & (h <= 90)
    red = vivid & ((h <= 8) | (h >= 170))
    white = (s < 50) & (v >= 180)
    g, r, w = float(green.mean()), float(red.mean()), float(white.mean())
    colour = "green" if g >= r else "red"
    frac = max(g, r)
    evidence = [f"{frac:.0%} of the region is vivid {colour}"]
    if w > 0.05:
        evidence.append(f"{w:.0%} bright white pixels (lettering or pictogram)")
    score = float(np.clip(frac / 0.35, 0, 1)) * (1.0 if w > 0.03 else 0.8)
    return score, (colour if frac >= 0.1 else None), evidence


def _aspect_score_exit(w: float, h: float) -> tuple[float, str]:
    ar = w / max(h, 1e-6)
    ok = 1.2 <= ar <= 5.0
    return (1.0 if ok else 0.4), f"width/height ratio {ar:.1f} ({'typical' if ok else 'atypical'} for an exit sign)"


def _aspect_score_door(w: float, h: float, frame_h: int) -> tuple[float, list[str]]:
    ar = h / max(w, 1e-6)
    ok = 1.5 <= ar <= 3.8
    tall = h / frame_h
    ev = [f"height/width ratio {ar:.1f} ({'typical' if ok else 'atypical'} for a door)",
          f"spans {tall:.0%} of the image height"]
    return (1.0 if ok else 0.5) * (1.0 if tall >= 0.3 else 0.7), ev


def pictogram_evidence(rgb_patch: np.ndarray) -> tuple[float, list[str]]:
    """How much a region looks like a printed pictogram: two flat colours with
    strong contrast (a white figure on blue, a black figure on white), unlike
    a photo of a real person."""
    if rgb_patch.size == 0 or min(rgb_patch.shape[:2]) < 6:
        return 0.0, ["region too small"]
    grey = cv2.cvtColor(cv2.resize(rgb_patch, (48, 48), interpolation=cv2.INTER_AREA), cv2.COLOR_RGB2GRAY)
    _, mask = cv2.threshold(grey, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    fg, bg = grey[mask > 0].astype(float), grey[mask == 0].astype(float)
    if fg.size < 20 or bg.size < 20:
        return 0.0, ["no clear figure on a background"]
    contrast = abs(fg.mean() - bg.mean())
    spread = (fg.std() * fg.size + bg.std() * bg.size) / grey.size
    score = float(np.clip((contrast - 40) / 80, 0, 1) * np.clip(1 - (spread - 12) / 30, 0, 1))
    return score, [f"two-tone contrast {contrast:.0f}, texture {spread:.0f} "
                   f"({'pictogram-like' if score >= 0.4 else 'not pictogram-like'})"]


def _iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    w = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    h = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = w * h
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def _near(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> bool:
    """Boxes that touch or overlap once each is grown by half its size."""
    def grow(r):
        dx, dy = (r[2] - r[0]) / 2, (r[3] - r[1]) / 2
        return r[0] - dx, r[1] - dy, r[2] + dx, r[3] + dy
    g, k = grow(a), grow(b)
    return g[0] < k[2] and k[0] < g[2] and g[1] < k[3] and k[1] < g[3]


def merge_restroom(cands: list[RawSignCandidate]) -> list[RawSignCandidate]:
    """One toilet sign per place: overlapping "restroom sign" / "toilet sign"
    boxes become one, and a nearby male or female symbol says whose it is
    (both symbols together: men and women)."""
    signs = [c for c in cands if c.kind == "restroom_sign"]
    others = [c for c in cands if c.kind != "restroom_sign"]
    merged: list[RawSignCandidate] = []
    for c in sorted(signs, key=lambda c: -c.confidence):
        same = next((m for m in merged if _iou(m.box, c.box) > 0.3 or _near(m.box, c.box)), None)
        if same is None:
            merged.append(c)
            continue
        same.box = (min(same.box[0], c.box[0]), min(same.box[1], c.box[1]),
                    max(same.box[2], c.box[2]), max(same.box[3], c.box[3]))
        same.evidence += [e for e in c.evidence if e not in same.evidence]
        genders = {g for g in (same.restroom, c.restroom) if g}
        if genders:
            same.restroom = "men_and_women" if len(genders) > 1 or "men_and_women" in genders else genders.pop()
        same.confidence = max(same.confidence, c.confidence)
    return others + merged


class YoloWorldDoorSignDetector(DoorSignDetector):
    def __init__(self, model_path: Path, confidence: float, image_size: int, device: str,
                 prompts: dict[str, str] | None = None) -> None:
        self.prompts = dict(prompts or PROMPTS)
        self.model_path = Path(model_path)
        self.confidence = confidence
        self.image_size = image_size
        self.device = device
        self._model = None
        self._names: dict[int, str] = {}
        self._lock = threading.Lock()
        self.load_error: str | None = None

    def load(self) -> None:
        if not self.model_path.is_file():
            self.load_error = f"YOLO-World model not found at {self.model_path}"
            logger.warning(self.load_error)
            return
        clip_dir = self.model_path.parent / "clip"
        if not (clip_dir / "ViT-B-32.pt").is_file():
            self.load_error = f"CLIP text encoder weights not found in {clip_dir}"
            logger.warning(self.load_error)
            return
        try:
            import ultralytics.nn.text_model as text_model
            from ultralytics import YOLOWorld

            text_model.WEIGHTS_DIR = self.model_path.parent  # keep CLIP weights inside models/
            model = YOLOWorld(str(self.model_path))
            model.set_classes(list(self.prompts))
            self._names = {int(k): str(v) for k, v in model.names.items()}
            self._model = model
            self.load_error = None
            logger.info("Loaded YOLO-World door/sign detector")
        except Exception as exc:  # pragma: no cover - environment dependent
            self.load_error = f"Failed to load YOLO-World: {exc}"
            logger.exception("Failed to load YOLO-World")

    @property
    def info(self) -> ComponentInfo:
        return ComponentInfo(
            name="yolo_world_door_sign",
            version=self.model_path.stem,
            is_trained_model=True,
            description=(
                "Pretrained open-vocabulary YOLOv8-World prompted with doors, exit signs and toilet signs "
                "(not fine-tuned), checked by colour and shape rules."
            ),
        )

    @property
    def supported_kinds(self) -> list[str]:
        kinds = {"restroom_sign" if k in SYMBOL_GENDER else k for k in self.prompts.values()}
        return [k for k in ("exit_sign", "door", "restroom_sign") if k in kinds]

    def is_ready(self) -> bool:
        return self._model is not None

    def detect(self, image: np.ndarray) -> list[RawSignCandidate]:
        if self._model is None:
            raise RuntimeError(self.load_error or "Door/sign detector not loaded")
        bgr = np.ascontiguousarray(image[:, :, ::-1])
        with self._lock:
            result = self._model.predict(bgr, conf=self.confidence, imgsz=self.image_size,
                                         device=self.device, verbose=False)[0]
        h, w = image.shape[:2]
        out: list[RawSignCandidate] = []
        if result.boxes is None:
            return out
        for (x1, y1, x2, y2), p, c in zip(result.boxes.xyxy.cpu().numpy(), result.boxes.conf.cpu().numpy(),
                                          result.boxes.cls.cpu().numpy().astype(int)):
            x1, x2 = float(np.clip(x1, 0, w)), float(np.clip(x2, 0, w))
            y1, y2 = float(np.clip(y1, 0, h)), float(np.clip(y2, 0, h))
            if x2 - x1 < 4 or y2 - y1 < 4:
                continue
            kind = self.prompts[self._names[int(c)]]
            det_conf = float(p)
            evidence = [f"YOLO-World '{self._names[int(c)]}' score {det_conf:.2f}"]
            colour = None
            restroom = None
            if kind in SYMBOL_GENDER:
                patch = image[int(y1):int(np.ceil(y2)), int(x1):int(np.ceil(x2))]
                pscore, pev = pictogram_evidence(patch)
                evidence += pev
                if pscore < 0.4:
                    continue  # most likely a real person, not a printed symbol
                restroom, kind = kind, "restroom_sign"
                combined = det_conf * (0.5 + 0.5 * pscore)
            elif kind == "restroom_sign":
                patch = image[int(y1):int(np.ceil(y2)), int(x1):int(np.ceil(x2))]
                pscore, pev = pictogram_evidence(patch)
                evidence += pev
                combined = det_conf * (0.6 + 0.4 * pscore)
            elif kind == "exit_sign":
                patch = image[int(y1):int(np.ceil(y2)), int(x1):int(np.ceil(x2))]
                cscore, colour, cev = sign_colour_evidence(patch)
                ascore, aev = _aspect_score_exit(x2 - x1, y2 - y1)
                evidence += cev + [aev]
                verify = 0.7 * cscore + 0.3 * ascore
                combined = det_conf * (0.4 + 0.6 * verify)
                if cscore < 0.2:
                    evidence.append("no typical green/red exit-sign colour; weak candidate")
            else:
                ascore, aev = _aspect_score_door(x2 - x1, y2 - y1, h)
                evidence += aev
                combined = det_conf * (0.5 + 0.5 * ascore)
            out.append(RawSignCandidate(kind, round(float(min(combined, 0.95)), 2), round(det_conf, 3),
                                        (x1, y1, x2, y2), evidence, colour, restroom=restroom))
        out = merge_restroom(out)
        out.sort(key=lambda c: c.confidence, reverse=True)
        return out


RESTROOM_PROMPTS = {k: v for k, v in PROMPTS.items() if v in {"restroom_sign", "men", "women"}}
TRAINED_KINDS = {0: "door", 1: "exit_sign"}


class TrainedDoorSignDetector(DoorSignDetector):
    """SmartSight's own YOLOv8n, fine-tuned to find doors and exit signs.

    Trained on real door photos (DoorDetect) and exit signs drawn into real
    indoor photos (scripts/make_door_sign_dataset.py), and tested on real
    exit-sign photos. Toilet signs and the men's / women's symbols still come
    from the open-vocabulary YOLO-World model, prompted for those only.
    """

    def __init__(self, model_path: Path, confidence: float, image_size: int, device: str,
                 restroom: YoloWorldDoorSignDetector | None = None) -> None:
        self.model_path = Path(model_path)
        self.confidence = confidence
        self.image_size = image_size
        self.device = device
        self.restroom = restroom
        self._model = None
        self._lock = threading.Lock()
        self.load_error: str | None = None

    def load(self) -> None:
        if not self.model_path.is_file():
            self.load_error = f"Door/exit-sign model not found at {self.model_path}"
            logger.warning(self.load_error)
            return
        try:
            from ultralytics import YOLO

            self._model = YOLO(str(self.model_path))
            self.load_error = None
        except Exception as exc:  # pragma: no cover - environment dependent
            self.load_error = f"Failed to load the door/exit-sign model: {exc}"
            logger.exception("Failed to load the door/exit-sign model")
            return
        if self.restroom is not None:
            self.restroom.prompts = dict(RESTROOM_PROMPTS)
            self.restroom.load()
            if not self.restroom.is_ready():
                logger.warning("Toilet signs unavailable: %s", self.restroom.load_error)
                self.restroom = None

    @property
    def info(self) -> ComponentInfo:
        return ComponentInfo(
            name="trained_door_sign",
            version=self.model_path.parent.name,
            is_trained_model=True,
            description=(
                "SmartSight's YOLOv8n fine-tuned for doors and exit signs; toilet signs from the pretrained "
                "open-vocabulary YOLO-World model."
            ),
        )

    @property
    def supported_kinds(self) -> list[str]:
        return ["exit_sign", "door"] + (["restroom_sign"] if self.restroom else [])

    def is_ready(self) -> bool:
        return self._model is not None

    def detect(self, image: np.ndarray) -> list[RawSignCandidate]:
        if self._model is None:
            raise RuntimeError(self.load_error or "Door/exit-sign detector not loaded")
        bgr = np.ascontiguousarray(image[:, :, ::-1])
        with self._lock:
            result = self._model.predict(bgr, conf=self.confidence, imgsz=self.image_size,
                                         device=self.device, verbose=False)[0]
        h, w = image.shape[:2]
        out: list[RawSignCandidate] = []
        if result.boxes is not None:
            for (x1, y1, x2, y2), p, c in zip(result.boxes.xyxy.cpu().numpy(), result.boxes.conf.cpu().numpy(),
                                              result.boxes.cls.cpu().numpy().astype(int)):
                kind = TRAINED_KINDS.get(int(c))
                x1, x2 = float(np.clip(x1, 0, w)), float(np.clip(x2, 0, w))
                y1, y2 = float(np.clip(y1, 0, h)), float(np.clip(y2, 0, h))
                if kind is None or x2 - x1 < 4 or y2 - y1 < 4:
                    continue
                conf = float(p)
                evidence = [f"SmartSight door/sign model: {kind.replace('_', ' ')} {conf:.2f}"]
                colour = None
                if kind == "exit_sign":
                    patch = image[int(y1):int(np.ceil(y2)), int(x1):int(np.ceil(x2))]
                    _, colour, cev = sign_colour_evidence(patch)
                    evidence += cev
                else:
                    evidence += _aspect_score_door(x2 - x1, y2 - y1, h)[1]
                out.append(RawSignCandidate(kind, round(min(conf, 0.95), 2), round(conf, 3),
                                            (x1, y1, x2, y2), evidence, colour))
        if self.restroom is not None:
            out += self.restroom.detect(image)
        out.sort(key=lambda c: c.confidence, reverse=True)
        return out


class HeuristicExitSignDetector(DoorSignDetector):
    @property
    def info(self) -> ComponentInfo:
        return ComponentInfo(
            name="heuristic_exit_sign",
            version="1.0",
            is_trained_model=False,
            description="OpenCV colour/shape heuristic for illuminated green or red exit signs. Doors not supported.",
        )

    @property
    def supported_kinds(self) -> list[str]:
        return ["exit_sign"]

    def is_ready(self) -> bool:
        return True

    def detect(self, image: np.ndarray) -> list[RawSignCandidate]:
        h, w = image.shape[:2]
        hsv = cv2.cvtColor(image, cv2.COLOR_RGB2HSV)
        hh, s, v = hsv[..., 0], hsv[..., 1], hsv[..., 2]
        vivid = (s >= 110) & (v >= 120)
        masks = {
            "green": (vivid & (hh >= 40) & (hh <= 90)).astype(np.uint8) * 255,
            "red": (vivid & ((hh <= 8) | (hh >= 170))).astype(np.uint8) * 255,
        }
        kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5))
        out: list[RawSignCandidate] = []
        for colour, mask in masks.items():
            mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, kernel, iterations=2)
            contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
            for cnt in contours:
                x, y, bw, bh = cv2.boundingRect(cnt)
                if bw * bh < 0.001 * w * h:
                    continue
                fill = cv2.contourArea(cnt) / float(bw * bh)
                ascore, aev = _aspect_score_exit(bw, bh)
                if fill < 0.5 or ascore < 1.0:
                    continue
                cscore, _, cev = sign_colour_evidence(image[y:y + bh, x:x + bw])
                conf = round(0.45 * (0.5 * cscore + 0.5 * fill), 2)
                out.append(RawSignCandidate(
                    "exit_sign", conf, None, (float(x), float(y), float(x + bw), float(y + bh)),
                    [f"vivid {colour} rectangle, {fill:.0%} filled", aev, *cev,
                     "colour heuristic only; many green/red objects look similar"], colour,
                ))
        out.sort(key=lambda c: c.confidence, reverse=True)
        return out[:10]
