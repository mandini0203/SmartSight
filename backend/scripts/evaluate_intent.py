"""Compares the rule-based resolver with rules + the pretrained sentence model.

Uses the held-out sentences in tests/data/intent_eval.json and prints, per
language and overall, how many requests each resolver:

  correct  started the right task (or, for small talk, correctly started nothing)
  asked    asked a question that offers the right task, instead of guessing
  missed   understood nothing for a real request
  badq     asked a question whose two choices are both wrong (the user says "no")
  wrong    started the wrong task (the worst outcome for a blind user)

Run:  .venv/Scripts/python scripts/evaluate_intent.py
"""

from __future__ import annotations

import json
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.schemas.intent import IntentRequest, ResolutionStatus  # noqa: E402
from app.services.intent.embedding import HybridIntentResolver, SentenceEncoder  # noqa: E402
from app.services.intent.rule_based import RuleBasedIntentResolver  # noqa: E402

CASES = json.loads((ROOT / "tests" / "data" / "intent_eval.json").read_text(encoding="utf-8"))["cases"]
OUTCOMES = ["correct", "asked", "missed", "badq", "wrong"]


def outcome(resolver, case) -> str:
    r = resolver.resolve(IntentRequest(text=case["text"]))
    want = case["intent"]
    got = r.intent.value if r.intent else None
    if want is None:
        if r.status == ResolutionStatus.NEEDS_CLARIFICATION:
            return "badq"
        return "correct" if r.status == ResolutionStatus.UNSUPPORTED or got is None else "wrong"
    if r.status == ResolutionStatus.RESOLVED:
        return "correct" if got == want else "wrong"
    if r.status == ResolutionStatus.NEEDS_CLARIFICATION:
        offered = {a.intent.value for a in r.alternatives[:2]} | {got}
        return "asked" if want in offered else "badq"
    # Unsupported: an object the detector can't see is still the right task.
    return "correct" if got == want else "missed"


def evaluate(resolver) -> dict[str, Counter]:
    per: dict[str, Counter] = defaultdict(Counter)
    for c in CASES:
        o = outcome(resolver, c)
        per[c["lang"]][o] += 1
        per["all"][o] += 1
    return per


def main() -> int:
    rules = RuleBasedIntentResolver()
    hybrid = HybridIntentResolver(RuleBasedIntentResolver(), SentenceEncoder(ROOT / "models" / "intent_minilm"))
    hybrid.load()
    if not hybrid.is_ready():
        print(hybrid.load_error)
        return 1
    results = {"rules only": evaluate(rules), "rules + model": evaluate(hybrid)}

    t = time.perf_counter()
    for c in CASES:
        hybrid.resolve(IntentRequest(text=c["text"]))
    ms = (time.perf_counter() - t) * 1000 / len(CASES)

    langs = ["en", "si", "ta", "ja", "all"]
    print(f"{len(CASES)} held-out requests. Columns: " + " / ".join(OUTCOMES))
    print(f"{'':15}" + "".join(f"{lang:>20}" for lang in langs))
    for name, per in results.items():
        row = "".join(f"{' / '.join(str(per[lang][o]) for o in OUTCOMES):>20}" for lang in langs)
        print(f"{name:15}{row}")
    for name, per in results.items():
        a = per["all"]
        n = sum(a.values())
        print(f"{name}: correct {a['correct'] / n:.0%}, correct or asked {(a['correct'] + a['asked']) / n:.0%}, "
              f"wrong question {a['badq'] / n:.0%}, wrong task started {a['wrong'] / n:.0%}")
    print(f"Average time with the model: {ms:.1f} ms per request (CPU)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
