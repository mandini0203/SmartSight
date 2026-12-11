"""Writes frontend/test/fixtures/offline_parity.json.

The app's offline mode copies the server's rules to Dart. This script runs
hand-written boxes (test inputs, not model output) through the real server
code, exactly as POST /api/v1/scan does after detection, and records what the
server would say. The Flutter test feeds the same boxes to the app's copy and
expects the same answers.

    python scripts/make_offline_parity_fixture.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import Settings  # noqa: E402
from app.schemas.common import FrameInfo  # noqa: E402
from app.schemas.context import ContextRequest, InputDetection, SeatObservation, TaskType  # noqa: E402
from app.services.context.rule_based import RuleBasedContextReasoner  # noqa: E402
from app.services.distance import KnownSizeDistanceEstimator  # noqa: E402
from app.services.interfaces import RawDetection  # noqa: E402
from app.services.seats.occupancy import merge_seats  # noqa: E402
from app.schemas.common import BoundingBox  # noqa: E402

COCO = Settings().model_path  # only to confirm the backend imports; classes below
OUT = Path(__file__).resolve().parents[2] / "frontend" / "test" / "fixtures" / "offline_parity.json"

W, H = 1000, 800
DETECTION_CONF = Settings().detection_confidence
SEAT_CONF = Settings().seat_occupancy_confidence
CASES = [
    ("empty view", "describe_surroundings", None, 66, [], []),
    ("street", "describe_surroundings", None, 66, [
        ("person", 0.91, 100, 150, 260, 700), ("person", 0.85, 300, 160, 420, 690),
        ("bus", 0.88, 500, 100, 990, 600), ("bicycle", 0.6, 20, 500, 200, 790),
    ], []),
    ("many kinds", "describe_surroundings", None, 40, [
        ("cup", 0.7, 100, 300, 150, 360), ("bottle", 0.6, 200, 250, 240, 360), ("laptop", 0.8, 300, 250, 600, 450),
        ("book", 0.5, 620, 330, 700, 360), ("mouse", 0.55, 710, 340, 740, 360), ("keyboard", 0.5, 320, 460, 600, 500),
        ("dining table", 0.75, 50, 350, 950, 790),
    ], []),
    ("phone on table", "find_object", "cell phone", 66, [
        ("dining table", 0.8, 100, 400, 900, 790), ("cell phone", 0.77, 600, 380, 680, 430),
        ("cell phone", 0.41, 50, 100, 90, 160),
    ], []),
    ("missing object", "find_object", "cup", 66, [("chair", 0.8, 100, 300, 300, 700)], []),
    ("unknown object", "find_object", "keys", 66, [], []),
    ("free chair (model)", "find_seat", None, 66, [("chair", 0.82, 600, 400, 800, 700)],
     [("unoccupied", 0.88, 595, 390, 805, 705)]),
    ("occupied chair (model)", "find_seat", None, 66, [
        ("chair", 0.8, 400, 450, 600, 750), ("person", 0.9, 410, 150, 590, 740)],
     [("occupied", 0.9, 390, 140, 610, 760)]),
    ("bag on chair (model)", "find_seat", None, 50, [("chair", 0.8, 100, 400, 300, 700)],
     [("with_object", 0.7, 95, 395, 305, 705)]),
    ("seat only the model sees", "find_seat", None, 66, [], [("unoccupied", 0.66, 200, 300, 400, 650)]),
    ("model free but person sits", "find_seat", None, 66, [
        ("chair", 0.8, 400, 400, 600, 750), ("person", 0.9, 410, 200, 590, 720)],
     [("unoccupied", 0.8, 400, 400, 600, 750)]),
    ("sofa with one free place", "find_seat", None, 66, [("couch", 0.8, 100, 400, 900, 750)],
     [("occupied", 0.9, 100, 380, 400, 750), ("unoccupied", 0.7, 550, 400, 900, 750)]),
    ("model missed a chair", "find_seat", None, 66, [
        ("chair", 0.8, 50, 400, 250, 700), ("chair", 0.45, 700, 400, 900, 700), ("backpack", 0.6, 80, 420, 200, 520)],
     []),
    ("all occupied", "find_seat", None, 66, [
        ("chair", 0.8, 50, 400, 250, 700), ("chair", 0.8, 700, 400, 900, 700)],
     [("occupied", 0.9, 50, 400, 250, 700), ("occupied", 0.8, 700, 400, 900, 700)]),
    ("no seats", "find_seat", None, 66, [("person", 0.9, 100, 100, 300, 700)], []),
    ("describe with free seat", "describe_surroundings", None, 66, [
        ("chair", 0.8, 300, 300, 500, 790), ("tv", 0.7, 600, 100, 900, 300)],
     [("unoccupied", 0.8, 300, 300, 500, 790)]),
    ("weak chair the model confirms", "find_seat", None, 66, [("chair", 0.25, 600, 400, 800, 700)],
     [("unoccupied", 0.3, 605, 395, 805, 705)]),
    ("weak boxes that do not agree", "find_seat", None, 66, [("chair", 0.25, 600, 400, 800, 700)],
     [("unoccupied", 0.3, 100, 100, 300, 400)]),
    ("one chair, two names and two verdicts", "find_seat", None, 66, [
        ("chair", 0.8, 100, 300, 300, 600), ("couch", 0.6, 105, 305, 300, 600)],
     [("unoccupied", 0.8, 110, 290, 305, 610), ("occupied", 0.5, 95, 280, 310, 620),
      ("unoccupied", 0.45, 120, 300, 280, 380)]),
    ("unsure free verdict, empty chair", "find_seat", None, 66, [("chair", 0.9, 400, 400, 600, 750)],
     [("unoccupied", 0.42, 400, 400, 600, 750)]),
    ("weak occupied verdict and a sitter", "find_seat", None, 66, [
        ("chair", 0.9, 400, 400, 600, 750), ("person", 0.9, 410, 200, 590, 720)],
     [("occupied", 0.35, 400, 200, 600, 750)]),
    ("bag on chair, weak verdicts", "find_seat", None, 66, [
        ("chair", 0.9, 400, 400, 600, 750), ("backpack", 0.7, 450, 450, 550, 600)],
     [("with_object", 0.4, 400, 400, 600, 750), ("unoccupied", 0.35, 400, 400, 600, 750)]),
    ("person partly over a free chair", "find_seat", None, 66, [
        ("chair", 0.85, 400, 400, 600, 750), ("person", 0.8, 560, 150, 760, 760)],
     [("unoccupied", 0.7, 400, 400, 600, 750)]),
]


def run(task, target, fov, boxes, seats):
    frame = FrameInfo(width=W, height=H)
    raw = [RawDetection(l, 0, c, x1, y1, x2, y2) for l, c, x1, y1, x2, y2 in boxes]
    observations = None
    # As the app does: the detector runs low; weaker chairs only confirm seats.
    weak = [d for d in raw if d.confidence < DETECTION_CONF]
    raw = [d for d in raw if d.confidence >= DETECTION_CONF]
    if task in ("find_seat", "describe_surroundings"):
        trained = [RawDetection(l, 0, c, x1, y1, x2, y2) for l, c, x1, y1, x2, y2 in seats]
        raw, obs = merge_seats(raw, trained, weak, SEAT_CONF)
        observations = [SeatObservation(detection_id=o.detection_index, occupancy=o.occupancy,
                                        confidence=round(o.confidence, 4)) for o in obs]
    distance = KnownSizeDistanceEstimator(66.0)
    reasoner = RuleBasedContextReasoner(distance, 66.0, COCO_CLASSES)
    inputs = [InputDetection(id=i, label=d.label, confidence=d.confidence,
                             bbox=BoundingBox(x1=d.x1, y1=d.y1, x2=d.x2, y2=d.y2)) for i, d in enumerate(raw)]
    ctx = reasoner.analyse(ContextRequest(frame=frame, detections=inputs, task=TaskType(task),
                                          target_label=target, seat_occupancy=observations), fov)
    return {
        "labels": [d.label for d in raw],
        "message": ctx.guidance.message,
        "details": ctx.guidance.details,
        "relevant": ctx.relevant_object_ids,
        "seats": [[s.detection_id, s.label, s.status.value, s.confidence, s.source] for s in ctx.seats],
        "clocks": [o.position.clock_label for o in ctx.objects],
        "distances": [o.distance.metres if o.distance else None for o in ctx.objects],
    }


from ultralytics import YOLO  # noqa: E402

COCO_CLASSES = list(YOLO(str(COCO)).names.values())

if __name__ == "__main__":
    cases = []
    for name, task, target, fov, boxes, seats in CASES:
        cases.append({
            "name": name, "task": task, "target": target, "fov": fov, "width": W, "height": H,
            "boxes": boxes, "seat_boxes": seats, "expected": run(task, target, fov, boxes, seats),
        })
    OUT.write_text(json.dumps(cases, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Wrote {len(cases)} cases to {OUT}")
