"""Combines the words read on signs with the door / sign boxes.

* Lines of text close together are one sign ("EMERGENCY" above "EXIT").
* Text that says EXIT, TOILET, LADIES, GENTS... confirms a detected sign, or
  becomes a candidate of that kind on its own: printed words are stronger
  evidence than the shape of a box.
* Men's / women's words say whose toilet it is.
* Other readable text is a sign board; its words are attached to a door or
  sign it sits on, or reported as a sign of its own.
"""

from __future__ import annotations

from app.services.interfaces import RawSignCandidate
from app.services.signs.text_reader import TextLine, classify_text

MAX_TEXT_SIGNS = 5


def group_lines(lines: list[TextLine]) -> list[TextLine]:
    """Joins lines stacked on one sign, top to bottom."""
    blocks: list[list[TextLine]] = []
    for line in sorted(lines, key=lambda l: (l.box[1], l.box[0])):
        lh = line.box[3] - line.box[1]
        for b in blocks:
            last = b[-1]
            gap = line.box[1] - last.box[3]
            overlap = min(line.box[2], last.box[2]) - max(line.box[0], last.box[0])
            similar = 0.5 <= lh / max(last.box[3] - last.box[1], 1) <= 2
            if -lh < gap < 0.9 * lh and overlap > 0.3 * min(line.box[2] - line.box[0], last.box[2] - last.box[0]) \
                    and similar:
                b.append(line)
                break
        else:
            blocks.append([line])
    out = []
    for b in blocks:
        box = (min(l.box[0] for l in b), min(l.box[1] for l in b), max(l.box[2] for l in b), max(l.box[3] for l in b))
        out.append(TextLine(" ".join(l.text for l in b), min(l.confidence for l in b), box))
    return out


def _inside(text: tuple[float, float, float, float], box: tuple[float, float, float, float]) -> bool:
    """Most of the text lies within the box grown by a fifth."""
    dx, dy = (box[2] - box[0]) * 0.2, (box[3] - box[1]) * 0.2
    g = (box[0] - dx, box[1] - dy, box[2] + dx, box[3] + dy)
    w = max(0.0, min(text[2], g[2]) - max(text[0], g[0]))
    h = max(0.0, min(text[3], g[3]) - max(text[1], g[1]))
    area = max((text[2] - text[0]) * (text[3] - text[1]), 1e-6)
    return w * h / area >= 0.6


def _pad(box: tuple[float, float, float, float], w: int, h: int) -> tuple[float, float, float, float]:
    dx, dy = (box[2] - box[0]) * 0.15, (box[3] - box[1]) * 0.4
    return max(0.0, box[0] - dx), max(0.0, box[1] - dy), min(float(w), box[2] + dx), min(float(h), box[3] + dy)


def fuse(cands: list[RawSignCandidate], lines: list[TextLine], width: int, height: int) -> list[RawSignCandidate]:
    out = list(cands)
    text_signs: list[RawSignCandidate] = []
    for block in group_lines(lines):
        kind, restroom = classify_text(block.text)
        said = f'reads "{block.text}" (text reader {block.confidence:.2f})'
        holder = next((c for c in sorted(out, key=lambda c: (c.kind != kind, -c.confidence))
                       if _inside(block.box, c.box) and (c.kind == kind or kind == "sign")), None)
        if holder is not None:
            holder.text = f"{holder.text} {block.text}" if holder.text else block.text
            holder.evidence.append(said)
            if kind != "sign":
                # Printed words confirm what the box looked like.
                holder.confidence = round(max(holder.confidence, 0.45 + 0.45 * block.confidence), 2)
                if restroom:
                    holder.restroom = restroom if holder.restroom in (None, restroom) else "men_and_women"
            continue
        conf = 0.45 + 0.45 * block.confidence if kind != "sign" else 0.3 + 0.5 * block.confidence
        made = RawSignCandidate(kind, round(min(conf, 0.95), 2), None, _pad(block.box, width, height),
                                [said, "found from its text"], text=block.text, restroom=restroom)
        (text_signs if kind == "sign" else out).append(made)
    # Larger, clearer writing first; a few boards are enough to speak.
    text_signs.sort(key=lambda c: -((c.box[2] - c.box[0]) * (c.box[3] - c.box[1]) * c.confidence))
    out += text_signs[:MAX_TEXT_SIGNS]
    out.sort(key=lambda c: c.confidence, reverse=True)
    return out
