"""Trained seat-occupancy detector (YOLOv8n fine-tuned for SmartSight).

The model finds seats and classifies each one as ``occupied``,
``unoccupied`` or ``with_object`` (something is lying on it). Its boxes are
linked to the general detector's chair / couch / bench boxes so that every
seat keeps one id, one name and one distance. A seat the general detector
missed is reported as a plain "seat".
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from app.schemas.detection import ModelInfo
from app.services.detection.yolo_detector import YoloV8Detector
from app.services.interfaces import RawDetection

OCCUPANCY_CLASSES = ("occupied", "unoccupied", "with_object")
COCO_SEATS = {"chair", "couch", "bench"}
SEAT_LABEL = "seat"
SEAT_CLASS_ID = 1000  # not a COCO class

# A trained box belongs to a detector seat when the boxes mostly coincide, or
# when the detector's seat lies mostly inside a larger trained box (a seated
# person makes the trained box taller than the chair).
MATCH_IOU = 0.3
MATCH_INSIDE = 0.7
MATCH_INSIDE_MIN_IOU = 0.15

TEST_RESULTS = (
    "Test set (34 images): precision 91.2 %, recall 89.3 %, mAP@50 94.5 %, mAP@50-95 62.4 %; "
    "real-world mAP@50 93.7 %."
)


class SeatOccupancyDetector(YoloV8Detector):
    @property
    def info(self) -> ModelInfo:
        return ModelInfo(
            name="SmartSight seat occupancy (YOLOv8n, fine-tuned)",
            version=self.model_path.parent.name,
            is_trained_model=True,
            description=(
                "YOLOv8n fine-tuned on the SmartSight seat-occupancy dataset (251 training, "
                "72 validation, 34 test images; 100 epochs, best epoch 78). Classes: occupied, "
                f"unoccupied, with_object. {TEST_RESULTS}"
            ),
            model_file=f"{self.model_path.parent.name}/{self.model_path.name}",
            dataset="SmartSight seat-occupancy dataset (3 classes)",
            licence="AGPL-3.0 (Ultralytics YOLOv8 base model)",
            num_classes=len(self._names),
        )

    def load(self) -> None:
        super().load()
        if self._model is not None and set(self._names.values()) != set(OCCUPANCY_CLASSES):
            self.load_error = (
                f"{self.model_path.name} has classes {sorted(self._names.values())}, "
                f"expected {list(OCCUPANCY_CLASSES)}"
            )
            self._model = None


@dataclass(frozen=True)
class SeatObservationRaw:
    """One trained-model verdict, attached to a detection index."""

    detection_index: int
    occupancy: str
    confidence: float


def _area(d: RawDetection) -> float:
    return max(d.x2 - d.x1, 0.0) * max(d.y2 - d.y1, 0.0)


def _intersection(a: RawDetection, b: RawDetection) -> float:
    w = min(a.x2, b.x2) - max(a.x1, b.x1)
    h = min(a.y2, b.y2) - max(a.y1, b.y1)
    return max(w, 0.0) * max(h, 0.0)


def _match_score(trained: RawDetection, seat: RawDetection) -> float:
    inter = _intersection(trained, seat)
    if inter <= 0:
        return 0.0
    iou = inter / (_area(trained) + _area(seat) - inter)
    inside = inter / max(_area(seat), 1e-6)
    if iou >= MATCH_IOU or (inside >= MATCH_INSIDE and iou >= MATCH_INSIDE_MIN_IOU):
        return iou
    return 0.0


def merge_seats(
    detections: list[RawDetection], seats: list[RawDetection],
) -> tuple[list[RawDetection], list[SeatObservationRaw]]:
    """Returns the detections plus a "seat" for every trained box without a
    matching chair, couch or bench, and the verdicts by detection index."""
    merged = list(detections)
    observations: list[SeatObservationRaw] = []
    for s in sorted(seats, key=lambda d: d.confidence, reverse=True):
        best, best_score = None, 0.0
        for i, d in enumerate(merged):
            if d.label not in COCO_SEATS and d.label != SEAT_LABEL:
                continue
            score = _match_score(s, d)
            if score > best_score:
                best, best_score = i, score
        if best is None or (merged[best].label == SEAT_LABEL and best_score < 0.5):
            merged.append(RawDetection(SEAT_LABEL, SEAT_CLASS_ID, s.confidence, s.x1, s.y1, s.x2, s.y2))
            best = len(merged) - 1
        observations.append(SeatObservationRaw(best, s.label, s.confidence))
    return merged, observations


def load_seat_detector(path: Path, *, confidence: float, iou: float, image_size: int,
                       device: str) -> SeatOccupancyDetector:
    det = SeatOccupancyDetector(path, confidence=confidence, iou=iou, image_size=image_size,
                                max_results=30, device=device)
    det.load()
    return det
