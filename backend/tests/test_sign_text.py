"""Reading signs: text classification, grouping, fusion with boxes, toilet
symbols and the spoken summary. Images here are drawn by the tests."""

from __future__ import annotations

import io

import cv2
import numpy as np
import pytest
from PIL import Image

from app.schemas.common import FrameInfo
from app.schemas.signs import SignCandidate, SignKind
from app.services.interfaces import RawSignCandidate
from app.services.signs.detector import merge_restroom, pictogram_evidence
from app.services.signs.fusion import fuse, group_lines
from app.services.signs.text_reader import SignTextReader, TextLine, classify_text, is_readable
from app.services.spatial import relative_position
from app.api.routes.signs import describe


@pytest.mark.parametrize("text, kind, restroom", [
    ("EXIT", "exit_sign", None),
    ("Emergency Exit", "exit_sign", None),
    ("WAY OUT", "exit_sign", None),
    ("非常口", "exit_sign", None),
    ("TOILETS", "restroom_sign", None),
    ("LADIES", "restroom_sign", "women"),
    ("Women", "restroom_sign", "women"),
    ("GENTS", "restroom_sign", "men"),
    ("Men's Restroom", "restroom_sign", "men"),
    ("MEN WOMEN", "restroom_sign", "men_and_women"),
    ("女性トイレ", "restroom_sign", "women"),
    ("Room 101", "sign", None),
    ("Pharmacy", "sign", None),
])
def test_classify_text(text, kind, restroom):
    assert classify_text(text) == (kind, restroom)


def test_women_is_not_read_as_men():
    assert classify_text("WOMEN")[1] == "women"


def test_noise_is_not_readable():
    assert not is_readable("|")
    assert not is_readable("7")
    assert is_readable("WC")
    assert is_readable("出口")


def test_lines_on_one_sign_are_joined():
    lines = [TextLine("EXIT", 0.9, (100, 140, 200, 170)), TextLine("EMERGENCY", 0.9, (90, 100, 210, 130)),
             TextLine("Pharmacy", 0.9, (600, 100, 760, 130))]
    blocks = group_lines(lines)
    assert sorted(b.text for b in blocks) == ["EMERGENCY EXIT", "Pharmacy"]


def test_text_confirms_a_detected_exit_sign():
    weak = RawSignCandidate("exit_sign", 0.2, 0.3, (100, 100, 300, 160), ["box"])
    out = fuse([weak], [TextLine("EXIT", 0.95, (150, 110, 250, 150))], 1000, 800)
    assert len(out) == 1 and out[0].text == "EXIT"
    assert out[0].confidence >= 0.8


def test_text_alone_makes_a_toilet_sign():
    out = fuse([], [TextLine("LADIES", 0.9, (400, 200, 520, 240))], 1000, 800)
    assert [(c.kind, c.restroom, c.text) for c in out] == [("restroom_sign", "women", "LADIES")]


def test_words_on_a_door_are_attached_to_it():
    door = RawSignCandidate("door", 0.6, 0.6, (300, 100, 500, 700), ["box"])
    out = fuse([door], [TextLine("Room 12", 0.9, (360, 200, 440, 230))], 1000, 800)
    assert [(c.kind, c.text) for c in out] == [("door", "Room 12")]


def test_symbols_say_whose_toilet():
    sign = RawSignCandidate("restroom_sign", 0.5, 0.5, (100, 100, 300, 300), ["sign"])
    man = RawSignCandidate("restroom_sign", 0.4, 0.4, (110, 120, 190, 280), ["man"], restroom="men")
    woman = RawSignCandidate("restroom_sign", 0.4, 0.4, (210, 120, 290, 280), ["woman"], restroom="women")
    merged = merge_restroom([sign, man, woman])
    assert len(merged) == 1 and merged[0].restroom == "men_and_women"


def _figure(dress: bool) -> np.ndarray:
    img = np.full((120, 60, 3), (20, 60, 160), np.uint8)
    cv2.circle(img, (30, 18), 10, (255, 255, 255), -1)
    if dress:
        cv2.fillPoly(img, [np.array([[30, 32], [8, 90], [52, 90]])], (255, 255, 255))
    else:
        cv2.rectangle(img, (18, 32), (42, 80), (255, 255, 255), -1)
    cv2.rectangle(img, (20, 88), (27, 115), (255, 255, 255), -1)
    cv2.rectangle(img, (33, 88), (40, 115), (255, 255, 255), -1)
    return cv2.cvtColor(img, cv2.COLOR_BGR2RGB)


def test_printed_symbol_is_pictogram_like_but_a_photo_is_not():
    assert pictogram_evidence(_figure(True))[0] >= 0.4
    rng = np.random.default_rng(0)
    photo = np.clip(rng.normal(120, 45, (120, 60, 3)), 0, 255).astype(np.uint8)
    assert pictogram_evidence(photo)[0] < 0.4


def _cand(kind, x1, x2, conf=0.8, text=None, restroom=None) -> SignCandidate:
    from app.schemas.common import BoundingBox

    frame = FrameInfo(width=1000, height=800)
    box = BoundingBox(x1=x1, y1=300, x2=x2, y2=400)
    return SignCandidate(kind=kind, confidence=conf, bbox=box, position=relative_position(box, frame, 66),
                         evidence=["x"], text=text, restroom=restroom)


def test_spoken_summary_orders_exit_toilet_then_text():
    msg = describe([
        _cand(SignKind.SIGN, 800, 950, text="Pharmacy"),
        _cand(SignKind.RESTROOM_SIGN, 50, 150, restroom="women"),
        _cand(SignKind.EXIT_SIGN, 450, 550),
    ])
    assert msg == ("An exit sign may be straight ahead, at 12 o'clock. "
                   "A women's toilet sign may be on your left, at 11 o'clock. "
                   'A sign on your right, at 1 o\'clock, reads "Pharmacy".')


def test_spoken_summary_when_nothing_is_found():
    assert describe([]).startswith("I can't see an exit sign, a door, a toilet sign or any writing")


def _png(draw) -> bytes:
    img = np.full((480, 640, 3), (150, 150, 145), np.uint8)
    draw(img)
    buf = io.BytesIO()
    Image.fromarray(img).save(buf, "PNG")
    return buf.getvalue()


@pytest.fixture(scope="module")
def reader():
    r = SignTextReader()
    r.load()
    if not r.is_ready():
        pytest.skip(r.load_error)
    return r


def test_reader_reads_a_printed_sign(reader):
    img = np.full((240, 480, 3), 255, np.uint8)
    cv2.putText(img, "LADIES", (40, 150), cv2.FONT_HERSHEY_SIMPLEX, 3, (0, 0, 0), 8)
    lines = reader.read(img)
    assert any("LADIES" in l.text.upper() for l in lines), lines


def test_signs_endpoint_reads_an_exit_sign(client):
    def draw(img):
        cv2.rectangle(img, (180, 60), (460, 170), (0, 150, 60), -1)
        cv2.putText(img, "EXIT", (215, 145), cv2.FONT_HERSHEY_SIMPLEX, 2.6, (255, 255, 255), 8)

    body = client.post("/api/v1/signs/detect", files={"image": ("e.png", _png(draw), "image/png")}).json()
    if body.get("text_reader") is None:
        pytest.skip("text reader not installed")
    exits = [c for c in body["candidates"] if c["kind"] == "exit_sign"]
    assert exits and "EXIT" in (exits[0]["text"] or "").upper()
    assert body["message"].startswith("An exit sign may be")


def test_scan_find_exit_speaks_the_sign_summary(client):
    def draw(img):
        cv2.rectangle(img, (180, 60), (460, 170), (255, 255, 255), -1)
        cv2.putText(img, "TOILETS", (190, 140), cv2.FONT_HERSHEY_SIMPLEX, 2.0, (0, 0, 0), 6)

    body = client.post("/api/v1/scan", files={"image": ("t.png", _png(draw), "image/png")},
                       data={"task": "find_exit"}).json()
    if body["signs"].get("text_reader") is None:
        pytest.skip("text reader not installed")
    assert body["context"]["guidance"]["message"] == body["signs"]["message"]
    assert "toilet sign" in body["context"]["guidance"]["message"]
