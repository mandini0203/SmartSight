"""Trained seat-occupancy model and how its verdicts reach the user.

Boxes and verdicts in the context tests are hand-written test inputs, not
model output.
"""

from app.config import BACKEND_DIR
from app.services.interfaces import RawDetection
from app.services.seats.occupancy import SeatOccupancyDetector, merge_seats

from tests.test_context import FRAME, det


def raw(label, x1, y1, x2, y2, conf=0.9):
    return RawDetection(label, 0, conf, x1, y1, x2, y2)


def analyse(client, detections, seat_occupancy, task="find_seat"):
    body = {"frame": FRAME, "detections": detections, "task": task, "seat_occupancy": seat_occupancy}
    r = client.post("/api/v1/context/analyse", json=body)
    assert r.status_code == 200, r.text
    return r.json()


def verdict(i, occupancy, conf=0.9):
    return {"detection_id": i, "occupancy": occupancy, "confidence": conf}


# -- the model file ---------------------------------------------------------
def test_model_loads_with_its_three_classes(services):
    seat = services.seat_occupancy
    assert seat is not None and seat.is_ready()
    assert sorted(seat.classes) == ["occupied", "unoccupied", "with_object"]
    assert seat.info.is_trained_model


def test_a_model_with_other_classes_is_refused():
    wrong = SeatOccupancyDetector(BACKEND_DIR / "models" / "yolov8n.pt", confidence=0.4, iou=0.45,
                                  image_size=640, max_results=10, device="cpu")
    wrong.load()
    assert not wrong.is_ready() and "expected" in wrong.load_error


def test_status_lists_the_seat_model(client):
    body = client.get("/api/v1/status").json()
    assert body["seat_occupancy"]["ready"] is True
    assert "seat occupancy" in body["seat_occupancy"]["component"]["name"]


def test_scan_runs_the_seat_model_only_for_seat_tasks(client, bus_jpg):
    def scan(task):
        return client.post("/api/v1/scan", files={"image": ("b.jpg", bus_jpg, "image/jpeg")},
                           data={"task": task}).json()

    assert scan("find_seat")["seat_model"]["num_classes"] == 3
    assert scan("describe_surroundings")["seat_model"] is not None
    assert scan("find_object")["seat_model"] is None


# -- linking model boxes to the detector's seats -------------------------------
def test_matching_box_takes_the_chair_and_others_become_seats():
    chair = raw("chair", 100, 300, 300, 600)
    person = raw("person", 500, 50, 700, 700)
    merged, seen = merge_seats(
        [person, chair],
        [raw("unoccupied", 110, 290, 305, 610, 0.8), raw("occupied", 800, 300, 950, 600, 0.7)],
    )
    assert [d.label for d in merged] == ["person", "chair", "seat"]
    assert [(o.detection_index, o.occupancy) for o in seen] == [(1, "unoccupied"), (2, "occupied")]


def test_tall_occupied_box_with_the_sitter_still_matches_the_chair():
    chair = raw("chair", 400, 450, 600, 750)
    merged, seen = merge_seats([chair], [raw("occupied", 390, 150, 610, 760)])
    assert len(merged) == 1 and seen[0].detection_index == 0


def test_one_seat_is_one_box():
    chair = raw("chair", 100, 300, 300, 600)
    # The model calls the same chair both free and occupied, and reports its back alone.
    merged, seen = merge_seats([chair, raw("couch", 105, 305, 300, 600, 0.6)], [
        raw("unoccupied", 110, 290, 305, 610, 0.8), raw("occupied", 95, 280, 310, 620, 0.5),
        raw("unoccupied", 120, 300, 280, 380, 0.45),
    ])
    assert [d.label for d in merged] == ["chair"]
    assert {o.detection_index for o in seen} == {0}


def test_weak_boxes_count_only_when_both_detectors_agree():
    weak_chair = raw("chair", 600, 300, 800, 600, 0.25)
    lone_weak_chair = raw("chair", 0, 0, 100, 100, 0.25)
    merged, seen = merge_seats([], [
        raw("unoccupied", 605, 295, 805, 605, 0.3),   # weak, confirmed by the weak chair
        raw("unoccupied", 300, 300, 400, 400, 0.3),   # weak and alone: dropped
    ], [weak_chair, lone_weak_chair], seat_confidence=0.4)
    assert merged == [weak_chair]
    assert [(o.detection_index, o.confidence) for o in seen] == [(0, 0.3)]


def test_no_seat_model_boxes_changes_nothing():
    dets = [raw("chair", 0, 0, 10, 10)]
    assert merge_seats(dets, []) == (dets, [])


# -- verdicts in the guidance ------------------------------------------------
def test_free_verdict_is_spoken_as_may_be_free(client):
    body = analyse(client, [det("chair", 600, 400, 800, 700)], [verdict(0, "unoccupied")])
    s = body["seats"][0]
    assert (s["status"], s["source"]) == ("POTENTIALLY_UNOCCUPIED", "trained_model")
    assert any("trained seat-occupancy model" in e for e in s["evidence"])
    assert "may be free" in body["guidance"]["message"]


def test_occupied_verdict_overrides_the_rules(client):
    # Rules alone would call this empty chair free.
    body = analyse(client, [det("chair", 600, 400, 800, 700)], [verdict(0, "occupied")])
    assert body["seats"][0]["status"] == "LIKELY_OCCUPIED"
    assert "occupied" in body["guidance"]["message"]


def test_something_on_the_seat(client):
    body = analyse(client, [det("chair", 600, 400, 800, 700)], [verdict(0, "with_object")])
    assert body["seats"][0]["status"] == "HAS_OBJECT"
    assert body["guidance"]["message"].endswith("but something is on it.")


def test_free_verdict_with_a_person_sitting_there_is_uncertain(client):
    body = analyse(client, [det("chair", 400, 400, 600, 750), det("person", 410, 200, 590, 720)],
                   [verdict(0, "unoccupied")])
    assert body["seats"][0]["status"] == "UNCERTAIN"


def test_unsure_free_verdict_on_an_empty_chair_may_be_free(client):
    # Nobody overlaps the chair, which backs up the model's weak verdict.
    body = analyse(client, [det("chair", 400, 400, 600, 750)], [verdict(0, "unoccupied", 0.42)])
    assert body["seats"][0]["status"] == "POTENTIALLY_UNOCCUPIED"


def test_unsure_free_verdict_with_someone_sitting_is_not_free(client):
    body = analyse(client, [det("chair", 400, 400, 600, 750), det("person", 410, 200, 590, 720)],
                   [verdict(0, "unoccupied", 0.42)])
    assert body["seats"][0]["status"] in ("UNCERTAIN", "LIKELY_OCCUPIED")


def test_weak_occupied_verdict_and_a_sitter_agree(client):
    body = analyse(client, [det("chair", 400, 400, 600, 750), det("person", 410, 200, 590, 720)],
                   [verdict(0, "occupied", 0.35)])
    assert body["seats"][0]["status"] == "LIKELY_OCCUPIED"


def test_bag_on_the_chair_supports_a_with_object_verdict(client):
    body = analyse(client, [det("chair", 400, 400, 600, 750), det("backpack", 450, 450, 550, 600)],
                   [verdict(0, "with_object", 0.4), verdict(0, "unoccupied", 0.35)])
    assert body["seats"][0]["status"] == "HAS_OBJECT"


def test_one_free_place_on_a_sofa_is_enough(client):
    body = analyse(client, [det("couch", 100, 400, 900, 750)],
                   [verdict(0, "occupied", 0.9), verdict(0, "unoccupied", 0.7)])
    assert body["seats"][0]["status"] == "POTENTIALLY_UNOCCUPIED"


def test_free_seat_comes_first_and_missed_seats_use_rules(client):
    body = analyse(client, [
        det("chair", 50, 400, 250, 700), det("chair", 400, 400, 600, 700), det("chair", 700, 400, 900, 700),
    ], [verdict(0, "occupied"), verdict(1, "with_object"), verdict(2, "unoccupied")])
    assert [s["status"] for s in body["seats"]] == ["POTENTIALLY_UNOCCUPIED", "HAS_OBJECT", "LIKELY_OCCUPIED"]

    body = analyse(client, [det("chair", 50, 400, 250, 700)], [])
    s = body["seats"][0]
    assert s["source"] == "rules" and any("did not find this seat" in e for e in s["evidence"])


def test_seat_found_only_by_the_model(client):
    body = analyse(client, [det("seat", 600, 400, 800, 700)], [verdict(0, "unoccupied")])
    assert body["seats"][0]["label"] == "seat"
    assert body["guidance"]["message"].startswith("A seat that may be free is")


def test_without_the_model_rules_decide_as_before(client):
    r = client.post("/api/v1/context/analyse", json={
        "frame": FRAME, "detections": [det("chair", 600, 400, 800, 700)], "task": "find_seat"})
    s = r.json()["seats"][0]
    assert s["source"] == "rules" and not any("did not find" in e for e in s["evidence"])
