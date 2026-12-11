"""Builds the training set for SmartSight's door and exit-sign detector.

Doors: real photos and boxes from the DoorDetect dataset (Arduengo et al.,
Open Images + MCIndoor20000), class "door" only.

Exit signs: no free labelled set exists, so realistic exit signs are drawn
(ISO 7010 green running-man signs with arrows and words, red / green "EXIT"
signs, lit LED signs) and pasted into the same indoor photos with random size,
perspective, lighting, glare, blur, noise and JPEG compression. The box of
each pasted sign is its label. The detector is tested on *real* exit-sign
photos only (see evaluate_signs.py), never on drawn ones.

  .venv/Scripts/python scripts/make_door_sign_dataset.py datasets/doordetect datasets/door_sign_yolo
"""

from __future__ import annotations

import argparse
import math
import random
import shutil
import sys
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

CLASSES = ["door", "exit_sign"]
WORDS = ["EXIT", "FIRE EXIT", "EMERGENCY EXIT", "Fire exit", "Exit", "WAY OUT", "EXIT ONLY", "Emergency exit"]
FONTS = ["arialbd.ttf", "arial.ttf", "calibrib.ttf", "verdanab.ttf", "tahomabd.ttf", "segoeuib.ttf"]


def font(size: int) -> ImageFont.FreeTypeFont:
    for name in random.sample(FONTS, len(FONTS)):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default()


# ------------------------------------------------------------------ drawing
def running_man(d: ImageDraw.ImageDraw, x: float, y: float, s: float, colour, facing: int) -> None:
    """A running figure in the ISO 7010 style, s = height in pixels."""
    w = max(2, int(s * 0.13))
    f = facing
    head = (x + f * 0.12 * s, y + 0.1 * s)
    r = 0.09 * s
    d.ellipse([head[0] - r, head[1] - r, head[0] + r, head[1] + r], fill=colour)
    neck = (x + f * 0.05 * s, y + 0.25 * s)
    hip = (x - f * 0.08 * s, y + 0.58 * s)
    j = lambda a, b: (a + random.uniform(-0.04, 0.04) * s, b + random.uniform(-0.04, 0.04) * s)  # noqa: E731
    d.line([neck, hip], fill=colour, width=int(w * 1.4))
    d.line([neck, j(x + f * 0.25 * s, y + 0.38 * s), j(x + f * 0.42 * s, y + 0.3 * s)], fill=colour, width=w, joint="curve")
    d.line([neck, j(x - f * 0.18 * s, y + 0.36 * s), j(x - f * 0.3 * s, y + 0.5 * s)], fill=colour, width=w, joint="curve")
    d.line([hip, j(x + f * 0.18 * s, y + 0.75 * s), j(x + f * 0.12 * s, y + 0.98 * s)], fill=colour, width=w, joint="curve")
    d.line([hip, j(x - f * 0.12 * s, y + 0.8 * s), j(x - f * 0.38 * s, y + 0.88 * s)], fill=colour, width=w, joint="curve")


def arrow(d: ImageDraw.ImageDraw, cx: float, cy: float, s: float, colour, direction: str) -> None:
    w = max(2, int(s * 0.16))
    vec = {"left": (-1, 0), "right": (1, 0), "down": (0, 1), "up": (0, -1), "downleft": (-0.7, 0.7)}[direction]
    tail = (cx - vec[0] * s * 0.4, cy - vec[1] * s * 0.4)
    tip = (cx + vec[0] * s * 0.4, cy + vec[1] * s * 0.4)
    d.line([tail, tip], fill=colour, width=w)
    ang = math.atan2(vec[1], vec[0])
    for da in (2.5, -2.5):
        d.polygon([tip, (tip[0] + math.cos(ang + da) * s * 0.35, tip[1] + math.sin(ang + da) * s * 0.35),
                   (tip[0] + math.cos(ang + da * 0.9) * s * 0.22, tip[1] + math.sin(ang + da * 0.9) * s * 0.22)],
                  fill=colour)
        d.line([tip, (tip[0] + math.cos(ang + da) * s * 0.33, tip[1] + math.sin(ang + da) * s * 0.33)],
               fill=colour, width=w)


def iso_sign() -> Image.Image:
    """Green panel, white running man, door, arrow, sometimes words."""
    h = 200
    parts = random.choice(["man_door_arrow", "arrow_man_door", "man_arrow", "man_door", "man_only", "man_door_arrow"])
    words = random.random() < 0.45
    w = int(h * {"man_only": 1.0, "man_door": 1.5, "man_arrow": 1.7}.get(parts, 2.2))
    th = int(h * 0.42) if words else 0
    text = random.choice(WORDS) if words else ""
    if words:
        w = max(w, int(ImageDraw.Draw(Image.new("RGB", (1, 1))).textlength(text, font=font(int(th * 0.6)))) + int(h * 0.3))
    green = (random.randint(0, 40), random.randint(120, 175), random.randint(50, 100))
    white = (random.randint(235, 255),) * 3
    img = Image.new("RGB", (w, h + th), green)
    d = ImageDraw.Draw(img)
    m = h * 0.1
    d.rectangle([m * 0.3, m * 0.3, w - m * 0.3, h + th - m * 0.3], outline=white, width=max(1, int(h * 0.02)))
    facing = random.choice([1, -1])
    slots = parts.split("_")
    step = (w - 2 * m) / len(slots)
    for i, part in enumerate(slots):
        cx = m + step * (i + 0.5)
        if part == "man":
            running_man(d, cx, m, h - 2 * m, white, facing)
        elif part == "door":
            dw = step * 0.55
            d.rectangle([cx - dw / 2, m, cx + dw / 2, h - m], fill=white)
            d.rectangle([cx - dw / 2 + h * 0.06, m + h * 0.06, cx + dw / 2 - h * 0.06, h - m], fill=green)
        else:
            arrow(d, cx, h / 2, min(step, h) * 0.8, white, random.choice(["left", "right", "down", "up", "downleft"]))
    if words:
        f = font(int(th * 0.6))
        tw = d.textlength(text, font=f)
        d.text(((w - tw) / 2, h - m * 0.2), text, font=f, fill=white)
    return img


def text_sign() -> Image.Image:
    """"EXIT" in red or green letters, maybe with an arrow (North American style)."""
    text = random.choice(["EXIT", "EXIT", "EXIT", "FIRE EXIT", "SORTIE", "EXIT ONLY"])
    letters = random.choice([(220, 20, 30), (230, 40, 40), (20, 170, 70), (250, 250, 250)])
    back = random.choice([(245, 245, 245), (20, 20, 20), (200, 30, 30) if letters[0] > 240 else (240, 240, 235)])
    f = font(120)
    probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    tw = int(probe.textlength(text, font=f))
    pad = 40
    with_arrow = random.random() < 0.4
    w = tw + 2 * pad + (110 if with_arrow else 0)
    img = Image.new("RGB", (w, 190), back)
    d = ImageDraw.Draw(img)
    d.text((pad, 25), text, font=f, fill=letters)
    if with_arrow:
        arrow(d, w - pad - 50, 95, 90, letters, random.choice(["left", "right"]))
    if random.random() < 0.5:
        d.rectangle([4, 4, w - 5, 185], outline=(90, 90, 90), width=6)
    return img


def led_sign() -> Image.Image:
    base = random.choice([iso_sign, text_sign])()
    arr = np.asarray(base).astype(np.float32)
    arr = np.clip(arr * random.uniform(1.1, 1.5) + 20, 0, 255)
    return Image.fromarray(arr.astype(np.uint8))


def make_sign() -> tuple[Image.Image, bool]:
    r = random.random()
    if r < 0.6:
        return iso_sign(), False
    if r < 0.85:
        return text_sign(), False
    return led_sign(), True


# --------------------------------------------------------------- compositing
def paste(bg: np.ndarray, sign: Image.Image, lit: bool) -> tuple[np.ndarray, tuple[float, float, float, float]] | None:
    h, w = bg.shape[:2]
    s = np.asarray(sign.convert("RGB")).astype(np.float32)
    sh, sw = s.shape[:2]
    target_w = w * random.choice([random.uniform(0.03, 0.08), random.uniform(0.06, 0.18), random.uniform(0.15, 0.4)])
    scale = target_w / sw
    tw, th = sw * scale, sh * scale
    if th > h * 0.6 or tw < 12:
        return None
    x0 = random.uniform(0, w - tw)
    y0 = random.uniform(0, h - th) if random.random() < 0.4 else random.uniform(0, max(1, h * 0.5 - th))
    # Mild perspective: the sign is seen from below or from the side.
    jx, jy = tw * 0.15, th * 0.15
    dst = np.float32([[x0 + random.uniform(0, jx), y0 + random.uniform(0, jy)],
                      [x0 + tw - random.uniform(0, jx), y0 + random.uniform(0, jy)],
                      [x0 + tw - random.uniform(0, jx), y0 + th - random.uniform(0, jy)],
                      [x0 + random.uniform(0, jx), y0 + th - random.uniform(0, jy)]])
    src = np.float32([[0, 0], [sw, 0], [sw, sh], [0, sh]])
    M = cv2.getPerspectiveTransform(src, dst)
    warped = cv2.warpPerspective(s, M, (w, h), flags=cv2.INTER_AREA)
    mask = cv2.warpPerspective(np.ones((sh, sw), np.float32), M, (w, h), flags=cv2.INTER_LINEAR)[..., None]
    # Lighting: match the scene a little, plus glare for lit signs.
    scene = bg.astype(np.float32).mean() / 128
    gain = random.uniform(0.6, 1.15) * (0.6 + 0.4 * scene)
    warped = warped * gain + random.uniform(-15, 15)
    if random.random() < 0.3:
        warped = cv2.GaussianBlur(warped, (0, 0), random.uniform(0.5, 1.6))
    out = bg.astype(np.float32) * (1 - mask) + warped * mask
    if lit or random.random() < 0.2:
        glow = cv2.GaussianBlur(warped * mask, (0, 0), max(2.0, tw * 0.05))
        out = out + glow * random.uniform(0.2, 0.6)
    x1, y1 = dst[:, 0].min(), dst[:, 1].min()
    x2, y2 = dst[:, 0].max(), dst[:, 1].max()
    return np.clip(out, 0, 255).astype(np.uint8), (x1, y1, x2, y2)


def degrade(img: np.ndarray) -> np.ndarray:
    if random.random() < 0.3:
        k = random.choice([3, 5, 7])
        kernel = np.zeros((k, k), np.float32)
        kernel[k // 2] = 1 / k
        img = cv2.filter2D(img, -1, kernel if random.random() < 0.5 else kernel.T)
    if random.random() < 0.4:
        img = np.clip(img + np.random.normal(0, random.uniform(2, 8), img.shape), 0, 255).astype(np.uint8)
    q = random.randint(45, 95)
    ok, enc = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, q])
    return cv2.imdecode(enc, cv2.IMREAD_COLOR)


# ---------------------------------------------------------------- dataset
def door_labels(path: Path, door_ids: set[int]) -> list[str]:
    if not path.exists():
        return []
    out = []
    for line in path.read_text().split("\n"):
        p = line.split()
        if len(p) == 5 and int(p[0]) in door_ids:
            out.append("0 " + " ".join(p[1:]))
    return out


def yolo_line(cls: int, box, w: int, h: int) -> str:
    x1, y1, x2, y2 = box
    x1, x2 = max(0, x1), min(w, x2)
    y1, y2 = max(0, y1), min(h, y2)
    return f"{cls} {(x1 + x2) / 2 / w:.6f} {(y1 + y2) / 2 / h:.6f} {(x2 - x1) / w:.6f} {(y2 - y1) / h:.6f}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("doordetect", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--val", type=float, default=0.15)
    ap.add_argument("--test", type=float, default=0.15)
    ap.add_argument("--max-side", type=int, default=800)
    ap.add_argument("--seed", type=int, default=7)
    args = ap.parse_args()
    random.seed(args.seed)
    np.random.seed(args.seed)

    names = (args.doordetect / "obj.names").read_text().split("\n")
    door_ids = {i for i, n in enumerate(names) if n.strip() == "door"}
    images = sorted(p for p in (args.doordetect / "images").iterdir() if p.suffix.lower() in {".jpg", ".jpeg", ".png"})
    random.shuffle(images)
    n_test, n_val = int(len(images) * args.test), int(len(images) * args.val)
    splits = {"test": images[:n_test], "val": images[n_test:n_test + n_val], "train": images[n_test + n_val:]}
    if args.out.exists():
        shutil.rmtree(args.out)
    counts = {}
    for split, files in splits.items():
        (args.out / split / "images").mkdir(parents=True)
        (args.out / split / "labels").mkdir(parents=True)
        n_signs = 0
        for p in files:
            bgr = cv2.imread(str(p))
            if bgr is None:
                continue
            h, w = bgr.shape[:2]
            f = min(1.0, args.max_side / max(h, w))
            if f < 1:
                bgr = cv2.resize(bgr, (int(w * f), int(h * f)), interpolation=cv2.INTER_AREA)
            h, w = bgr.shape[:2]
            doors = door_labels(args.doordetect / "labels" / (p.stem + ".txt"), door_ids)
            # The real photo, doors only (the test split stays untouched).
            cv2.imwrite(str(args.out / split / "images" / f"{p.stem}.jpg"), bgr, [cv2.IMWRITE_JPEG_QUALITY, 92])
            (args.out / split / "labels" / f"{p.stem}.txt").write_text("\n".join(doors))
            if split == "test":
                continue
            # A copy with 1-3 drawn exit signs.
            img, lines = bgr.copy(), list(doors)
            for _ in range(random.choice([1, 1, 2, 3])):
                sign, lit = make_sign()
                sign = sign.rotate(random.uniform(-4, 4), expand=True, fillcolor=(128, 128, 128)) \
                    if random.random() < 0.2 else sign
                done = paste(img, sign, lit)
                if done:
                    img, box = done
                    lines.append(yolo_line(1, box, w, h))
                    n_signs += 1
            cv2.imwrite(str(args.out / split / "images" / f"{p.stem}_sign.jpg"), degrade(img))
            (args.out / split / "labels" / f"{p.stem}_sign.txt").write_text("\n".join(lines))
        counts[split] = (len(files), n_signs)
    (args.out / "data.yaml").write_text(
        f"path: {args.out.resolve().as_posix()}\ntrain: train/images\nval: val/images\ntest: test/images\n"
        f"names:\n" + "".join(f"  {i}: {n}\n" for i, n in enumerate(CLASSES)))
    for split, (n, s) in counts.items():
        print(f"{split}: {n} photos, {s} drawn exit signs")
    return 0


if __name__ == "__main__":
    sys.exit(main())
