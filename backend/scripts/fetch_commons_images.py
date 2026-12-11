"""Downloads freely licensed photos from a Wikimedia Commons category (1024 px).

Used to build a small real-world test set (e.g. exit signs). Keeps a
credits.csv with each file's page and licence.

  .venv/Scripts/python scripts/fetch_commons_images.py "Category:Exit signs" datasets/commons_exit --max 80
"""

from __future__ import annotations

import argparse
import csv
import sys
import time
from pathlib import Path

import requests

API = "https://commons.wikimedia.org/w/api.php"
HEADERS = {"User-Agent": "SmartSight-research-evaluation/1.0 (student project)"}


def members(category: str, depth: int, seen: set[str]):
    params = {"action": "query", "list": "categorymembers", "cmtitle": category, "cmlimit": 500,
              "cmtype": "file|subcat", "format": "json"}
    while True:
        data = requests.get(API, params=params, headers=HEADERS, timeout=30).json()
        for m in data["query"]["categorymembers"]:
            if m["ns"] == 6:
                yield m["title"]
            elif m["ns"] == 14 and depth > 0 and m["title"] not in seen:
                seen.add(m["title"])
                yield from members(m["title"], depth - 1, seen)
        if "continue" not in data:
            return
        params.update(data["continue"])


def write_credits(out: Path, rows: list[dict]) -> None:
    with open(out / "credits.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["file", "title", "licence", "page"])
        w.writeheader()
        w.writerows(rows)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("category")
    ap.add_argument("out", type=Path)
    ap.add_argument("--max", type=int, default=80)
    ap.add_argument("--depth", type=int, default=1)
    args = ap.parse_args()
    (args.out / "images").mkdir(parents=True, exist_ok=True)
    rows = []
    for title in members(args.category, args.depth, {args.category}):
        if len(rows) >= args.max:
            break
        if not title.lower().endswith((".jpg", ".jpeg", ".png")):
            continue
        info = requests.get(API, headers=HEADERS, timeout=30, params={
            "action": "query", "titles": title, "prop": "imageinfo", "iiprop": "url|extmetadata|size",
            "iiurlwidth": 1024, "format": "json"}).json()
        page = next(iter(info["query"]["pages"].values()))
        ii = (page.get("imageinfo") or [{}])[0]
        url = ii.get("thumburl") or ii.get("url")
        if not url or ii.get("width", 0) < 400:
            continue
        suffix = Path(url.split("?")[0]).suffix.lower()
        name = f"{len(rows):03d}{suffix if suffix in ('.jpg', '.jpeg', '.png') else '.jpg'}"
        r = requests.get(url, headers=HEADERS, timeout=60)
        if r.status_code != 200:
            continue
        (args.out / "images" / name).write_bytes(r.content)
        meta = ii.get("extmetadata", {})
        rows.append({"file": name, "title": title, "licence": meta.get("LicenseShortName", {}).get("value", ""),
                     "page": ii.get("descriptionurl", "").split("?")[0]})
        write_credits(args.out, rows)
        time.sleep(0.2)
    write_credits(args.out, rows)
    print(f"{len(rows)} images saved to {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
