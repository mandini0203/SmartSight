"""Pretrained multilingual sentence-embedding model (optional add-on).

``SentenceEncoder`` runs paraphrase-multilingual-MiniLM-L12-v2 (ONNX, 8-bit)
with onnxruntime: tokenise, run the transformer, mean-pool the token vectors
and L2-normalise. Two sentences with the same meaning, in any of 50+
languages, give vectors with a high cosine similarity.

``HybridIntentResolver`` keeps the rule-based resolver as the first step and
uses the model only where the rules are weak:

  1. The rules run unchanged. Their slots (the object to find, "my") are always
     kept, because the model does not extract slots.
  2. If the rules found no task keyword at all, the request is compared with
     example sentences for every task. A clear, confident nearest task is
     accepted; a close call between two tasks becomes "Did you want X or Y?";
     a weak match or a match to the "not a task" examples stays unsupported.
  3. If the rules found a task only weakly (one low-weight keyword) and the
     model is confident about a different task, the user is asked which one.

So the model can only add understanding; it never overrides a clear rule.
"""

from __future__ import annotations

import logging
from pathlib import Path

import numpy as np

from app.schemas.common import ComponentInfo
from app.schemas.intent import Intent, IntentAlternative, IntentRequest, IntentResponse, ResolutionStatus
from app.services.intent.examples import EXAMPLES, NOT_A_TASK
from app.services.intent.rule_based import RuleBasedIntentResolver

logger = logging.getLogger("smartsight.intent")

MODEL_NAME = "paraphrase-multilingual-MiniLM-L12-v2"
MESSAGES = {
    Intent.FIND_EXIT: "Looking for exit signs and doors.",
    Intent.FIND_SEAT: "Looking for a place to sit.",
    Intent.IDENTIFY_COLOUR: "Point the camera at the object to identify its colour.",
    Intent.DESCRIBE_SURROUNDINGS: "Describing your surroundings.",
    Intent.READ_SIGNS: "Reading signs, and looking for exits, toilets and doors.",
}


class SentenceEncoder:
    def __init__(self, model_dir: Path, max_tokens: int = 64) -> None:
        self.model_dir = Path(model_dir)
        self.max_tokens = max_tokens
        self.load_error: str | None = None
        self._session = None
        self._tokenizer = None

    def load(self) -> None:
        try:
            import onnxruntime as ort
            from tokenizers import Tokenizer

            model, vocab = self.model_dir / "model.onnx", self.model_dir / "tokenizer.json"
            if not model.exists() or not vocab.exists():
                raise FileNotFoundError(f"{self.model_dir} is missing; run scripts/download_intent_model.py")
            tok = Tokenizer.from_file(str(vocab))
            tok.enable_truncation(self.max_tokens)
            tok.enable_padding()
            opts = ort.SessionOptions()
            opts.log_severity_level = 3
            self._session = ort.InferenceSession(str(model), opts, providers=["CPUExecutionProvider"])
            self._inputs = {i.name for i in self._session.get_inputs()}
            self._tokenizer = tok
        except Exception as exc:  # pragma: no cover - depends on the machine
            self.load_error = f"sentence model unavailable: {exc}"
            logger.warning(self.load_error)

    def is_ready(self) -> bool:
        return self._session is not None

    def encode(self, texts: list[str]) -> np.ndarray:
        enc = self._tokenizer.encode_batch(texts)
        ids = np.array([e.ids for e in enc], dtype=np.int64)
        mask = np.array([e.attention_mask for e in enc], dtype=np.int64)
        feeds = {"input_ids": ids, "attention_mask": mask}
        if "token_type_ids" in self._inputs:
            feeds["token_type_ids"] = np.zeros_like(ids)
        tokens = self._session.run(None, feeds)[0]  # (batch, tokens, 384)
        m = mask[..., None].astype(np.float32)
        pooled = (tokens * m).sum(1) / np.clip(m.sum(1), 1e-9, None)
        return pooled / np.linalg.norm(pooled, axis=1, keepdims=True)


def _unit(z: float) -> float:
    """A standardised score shown as 0..1 (a score of 5 or more counts as certain)."""
    return round(min(max(z / 5.0, 0.0), 1.0), 2)


class HybridIntentResolver:
    """Rules first, the pretrained model for what the rules miss."""

    def __init__(self, rules: RuleBasedIntentResolver, encoder: SentenceEncoder,
                 min_score: float = 1.5, clear_gap: float = 0.3, override: float = 4.0) -> None:
        self.rules = rules
        self.encoder = encoder
        self.min_score, self.clear_gap, self.override = min_score, clear_gap, override
        self._labels: list[Intent | None] = []
        self._vectors: np.ndarray | None = None

    def load(self) -> None:
        self.encoder.load()
        if not self.encoder.is_ready():
            return
        sentences: list[str] = []
        for intent, examples in EXAMPLES.items():
            sentences += examples
            self._labels += [intent] * len(examples)
        sentences += NOT_A_TASK
        self._labels += [None] * len(NOT_A_TASK)
        self._vectors = self.encoder.encode(sentences)

    def is_ready(self) -> bool:
        return self._vectors is not None

    @property
    def load_error(self) -> str | None:
        return self.encoder.load_error

    @property
    def info(self) -> ComponentInfo:
        return ComponentInfo(
            name="hybrid_intent", version="1.0", is_trained_model=True,
            description=f"Rule-based resolver plus the pretrained {MODEL_NAME} sentence-embedding model "
                        "(nearest example sentences) for requests the rules do not cover.",
        )

    def scores(self, text: str) -> dict[Intent | None, float]:
        """How strongly the request matches each task (None = not a task).

        The cosine similarity to every example sentence is standardised
        against the request's own similarities (z-score), then the best
        example per task is kept. The model gives Sinhala and Tamil sentences
        high raw similarity to everything, so raw values are not comparable
        across languages; standardised ones are.
        """
        sims = self._vectors @ self.encoder.encode([text])[0]
        z = (sims - sims.mean()) / max(float(sims.std()), 1e-6)
        best: dict[Intent | None, float] = {}
        for label, s in zip(self._labels, z):
            best[label] = max(best.get(label, -99.0), float(s))
        return best

    def resolve(self, request: IntentRequest) -> IntentResponse:
        base = self.rules.resolve(request)
        if not self.is_ready() or "app_command" in base.matched_rules:
            return base
        rules_found_task = base.intent is not None
        clear_rule = base.status == ResolutionStatus.RESOLVED and base.confidence >= 0.8
        if clear_rule or (base.status == ResolutionStatus.UNSUPPORTED and rules_found_task):
            # Clear rules, or an object the detector can't see ("find my keys"): keep the rules' answer.
            return self._mark(base, None)

        scores = self.scores(request.text)
        ranked = sorted(((i, s) for i, s in scores.items() if i is not None), key=lambda kv: kv[1], reverse=True)
        (top, s1), (second, s2) = ranked[0], ranked[1]
        none_score = scores.get(None, -1.0)
        alternatives = [IntentAlternative(intent=i, score=_unit(s)) for i, s in ranked[:3]]

        if rules_found_task:
            # Weak rule (one low keyword) vs a confident model that disagrees: ask.
            if top != base.intent and s1 >= self.override and s1 > none_score:
                return self._ask(base, base.intent, top, alternatives, scores)
            return self._mark(base, scores)

        # The rules found nothing.
        if s1 < self.min_score or none_score >= s1:
            return self._mark(base, scores)
        # A clear winner is accepted; a close call between two tasks is asked about.
        if s1 - s2 >= self.clear_gap:
            return self._accept(base, top, s1, alternatives, scores)
        return self._ask(base, top, second, alternatives, scores)

    # ------------------------------------------------------------------ helpers
    def _mark(self, r: IntentResponse, scores) -> IntentResponse:
        rules = r.matched_rules + (["model_checked"] if scores is not None else [])
        return r.model_copy(update={"resolver": self.info, "matched_rules": rules})

    def _accept(self, base, intent: Intent, score: float, alternatives, scores) -> IntentResponse:
        slots = base.slots
        common = {"intent": intent, "alternatives": alternatives, "resolver": self.info,
                  "matched_rules": base.matched_rules + ["embedding_model"], "confidence": _unit(score)}
        if intent == Intent.FIND_OBJECT:
            q = "What would you like me to find?"
            if not slots.target_object:
                return base.model_copy(update={**common, "status": ResolutionStatus.NEEDS_CLARIFICATION,
                                               "message": q, "clarification_question": q})
            if not slots.target_supported_by_detector:
                return base.model_copy(update={**common, "status": ResolutionStatus.UNSUPPORTED})
            what = f"your {slots.target_object}" if slots.personal else f"a {slots.target_object}"
            return base.model_copy(update={**common, "status": ResolutionStatus.RESOLVED,
                                           "message": f"Looking for {what}."})
        return base.model_copy(update={**common, "status": ResolutionStatus.RESOLVED, "message": MESSAGES[intent],
                                       "clarification_question": None})

    def _ask(self, base, a: Intent, b: Intent, alternatives, scores) -> IntentResponse:
        q = f"Did you want to {a.value.replace('_', ' ')} or {b.value.replace('_', ' ')}?"
        ordered = [IntentAlternative(intent=a, score=0.5), IntentAlternative(intent=b, score=0.5)]
        return base.model_copy(update={
            "status": ResolutionStatus.NEEDS_CLARIFICATION, "intent": a, "message": q, "clarification_question": q,
            "alternatives": ordered, "confidence": 0.4, "resolver": self.info,
            "matched_rules": base.matched_rules + ["embedding_model"],
        })
