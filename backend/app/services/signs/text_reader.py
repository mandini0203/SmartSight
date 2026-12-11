"""Reads text on signs (EXIT, TOILET, LADIES, room names, shop boards).

Uses RapidOCR: the PP-OCR text detector and recogniser run with ONNX Runtime,
with the model files shipped inside the ``rapidocr_onnxruntime`` package, so
it works offline. It reads Latin letters, digits and Chinese characters (so
Japanese kanji such as 出口 or 男 / 女, but not kana). It does not read
Sinhala or Tamil script.
"""

from __future__ import annotations

import logging
import re
import threading
from dataclasses import dataclass

import cv2
import numpy as np

from app.schemas.common import ComponentInfo

logger = logging.getLogger("smartsight.signs.text")


@dataclass
class TextLine:
    text: str
    confidence: float
    box: tuple[float, float, float, float]


# What a piece of text on a sign means. Words are matched whole, so "women"
# is never read as "men".
EXIT_WORDS = {"exit", "exits", "emergency exit", "fire exit", "way out", "出口", "非常口"}
RESTROOM_WORDS = {
    "toilet", "toilets", "restroom", "restrooms", "washroom", "washrooms", "wc", "w.c", "lavatory", "lavatories",
    "bathroom", "bathrooms", "loo", "トイレ", "化粧室", "お手洗い", "便所", "厕所", "洗手间",
}
MEN_WORDS = {"men", "mens", "men's", "gents", "gent", "gentlemen", "gentleman", "male", "boys", "男", "男性", "殿方"}
WOMEN_WORDS = {
    "women", "womens", "women's", "ladies", "lady", "female", "girls", "女", "女性", "婦人",
}
ACCESSIBLE_WORDS = {"accessible", "disabled", "wheelchair"}


def _phrases(text: str) -> set[str]:
    """Lower-case words and two-word phrases of a line ("emergency exit")."""
    t = text.lower().replace("’", "'")
    words = re.findall(r"[a-z]+(?:'[a-z]+)?|[぀-ヿ一-鿿]+", t)
    out = set(words) | {f"{a} {b}" for a, b in zip(words, words[1:])}
    # Japanese has no spaces: look for the known words inside longer runs.
    for w in words:
        if re.match(r"[぀-ヿ一-鿿]", w):
            out |= {k for k in EXIT_WORDS | RESTROOM_WORDS | MEN_WORDS | WOMEN_WORDS if k in w}
    return out


def classify_text(text: str) -> tuple[str, str | None]:
    """("exit_sign" | "restroom_sign" | "sign", restroom: "men" | "women" |
    "men_and_women" | None)."""
    p = _phrases(text)
    men, women = bool(p & MEN_WORDS), bool(p & WOMEN_WORDS)
    restroom = "men_and_women" if men and women else "men" if men else "women" if women else None
    if p & EXIT_WORDS:
        return "exit_sign", None
    if p & RESTROOM_WORDS or restroom:
        return "restroom_sign", restroom
    return "sign", None


def is_readable(text: str) -> bool:
    """Skips OCR noise: lone characters and strings without a letter."""
    t = text.strip()
    if re.search(r"[぀-ヿ一-鿿]", t):
        return True
    return len(re.findall(r"[A-Za-z]", t)) >= 2


class SignTextReader:
    def __init__(self, min_confidence: float = 0.6, max_side: int = 1280) -> None:
        self.min_confidence = min_confidence
        self.max_side = max_side
        self._engine = None
        self._lock = threading.Lock()
        self.load_error: str | None = None

    def load(self) -> None:
        try:
            from rapidocr_onnxruntime import RapidOCR

            self._engine = RapidOCR()
            self.load_error = None
            logger.info("Loaded RapidOCR text reader")
        except Exception as exc:  # pragma: no cover - environment dependent
            self.load_error = f"Text reader unavailable: {exc}"
            logger.warning(self.load_error)

    def is_ready(self) -> bool:
        return self._engine is not None

    @property
    def info(self) -> ComponentInfo:
        return ComponentInfo(
            name="rapidocr_sign_text",
            version="pp-ocr (rapidocr_onnxruntime)",
            is_trained_model=True,
            description="Pretrained PP-OCR text reader (not fine-tuned). Reads English letters, numbers and "
                        "kanji; not Sinhala or Tamil script.",
        )

    def read(self, rgb: np.ndarray) -> list[TextLine]:
        if self._engine is None:
            raise RuntimeError(self.load_error or "Text reader not loaded")
        h, w = rgb.shape[:2]
        scale = min(1.0, self.max_side / max(h, w))
        bgr = np.ascontiguousarray(rgb[:, :, ::-1])
        if scale < 1.0:
            bgr = cv2.resize(bgr, (round(w * scale), round(h * scale)), interpolation=cv2.INTER_AREA)
        # Sign text is upright, so the 180-degree angle classifier is skipped:
        # on the exit-sign photos it changed no words and cost about 30% of the time.
        with self._lock:
            result, _ = self._engine(bgr, use_cls=False)
        lines: list[TextLine] = []
        for pts, text, score in result or []:
            score = float(score)
            text = " ".join(str(text).split())
            if score < self.min_confidence or not is_readable(text):
                continue
            xs = [p[0] / scale for p in pts]
            ys = [p[1] / scale for p in pts]
            box = (float(np.clip(min(xs), 0, w)), float(np.clip(min(ys), 0, h)),
                   float(np.clip(max(xs), 0, w)), float(np.clip(max(ys), 0, h)))
            if box[2] - box[0] >= 4 and box[3] - box[1] >= 4:
                lines.append(TextLine(text, round(score, 3), box))
        return lines
