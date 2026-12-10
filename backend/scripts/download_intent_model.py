"""Downloads the pretrained sentence-embedding model used to understand requests.

Model: sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2 (Apache-2.0),
exported to ONNX and 8-bit quantised by Xenova. It maps a sentence in 50+
languages (including English, Sinhala, Tamil and Japanese) to a 384-number
vector; sentences that mean the same thing get similar vectors.

Run once:  .venv/Scripts/python scripts/download_intent_model.py
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

from huggingface_hub import hf_hub_download

REPO = "Xenova/paraphrase-multilingual-MiniLM-L12-v2"
FILES = {"onnx/model_quantized.onnx": "model.onnx", "tokenizer.json": "tokenizer.json"}
TARGET = Path(__file__).resolve().parents[1] / "models" / "intent_minilm"


def main() -> int:
    TARGET.mkdir(parents=True, exist_ok=True)
    for remote, local in FILES.items():
        path = hf_hub_download(REPO, remote)
        shutil.copyfile(path, TARGET / local)
        print(f"{local}: {(TARGET / local).stat().st_size / 1e6:.1f} MB")
    print(f"Saved to {TARGET}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
