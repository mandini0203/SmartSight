"""The optional pretrained sentence model ("Smarter understanding" in the app)."""

import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
URL = "/api/v1/intent/resolve"


@pytest.fixture(scope="module")
def model_ready(services):
    if services.intent_model is None:
        pytest.skip("sentence model not downloaded (scripts/download_intent_model.py)")
    return services.intent_model


def ask(client, text, use_model):
    return client.post(URL, json={"text": text, "use_model": use_model}).json()


def test_rules_only_is_the_default(client, model_ready):
    body = client.post(URL, json={"text": "my feet hurt"}).json()
    assert body["resolver"]["name"] == "rule_based_intent"
    assert body["status"] == "UNSUPPORTED"


@pytest.mark.parametrize("text,intent", [
    ("my feet hurt", "find_seat"),
    ("I need to pee", "read_signs"),
    ("can you check if my socks match", "identify_colour"),
    ("is it safe to cross", "describe_surroundings"),
    ("I'd like to go out of here", "find_exit"),
    ("どこかに座りたいです", "find_seat"),
    ("කලිසම මොන පාටද", "identify_colour"),
])
def test_model_understands_new_phrasings(client, model_ready, text, intent):
    assert ask(client, text, False)["status"] == "UNSUPPORTED"
    body = ask(client, text, True)
    assert body["status"] == "RESOLVED", body
    assert body["intent"] == intent
    assert body["resolver"]["name"] == "hybrid_intent"
    assert body["resolver"]["is_trained_model"] is True
    assert "embedding_model" in body["matched_rules"]


@pytest.mark.parametrize("text", ["what time is it", "play a song", "hello there", "good night"])
def test_small_talk_starts_nothing(client, model_ready, text):
    assert ask(client, text, True)["status"] == "UNSUPPORTED"


def test_clear_rules_are_never_overridden(client, model_ready):
    for text in ["find my phone", "find the exit", "where is the toilet", "what colour is this"]:
        rules, both = ask(client, text, False), ask(client, text, True)
        assert (both["status"], both["intent"], both["slots"]) == (rules["status"], rules["intent"], rules["slots"])
        assert "embedding_model" not in both["matched_rules"]


def test_unknown_objects_and_app_commands_stay_with_the_rules(client, model_ready):
    assert ask(client, "find my keys", True)["message"].startswith("I can't recognise keys")
    assert ask(client, "open colour finder", True)["matched_rules"] == ["app_command"]


def test_a_close_call_asks_which_task(client, model_ready):
    body = ask(client, "මට එළියට යන්න පාර පෙන්නන්න", True)  # "show me the way out" in Sinhala
    assert body["status"] == "NEEDS_CLARIFICATION"
    assert body["clarification_question"].startswith("Did you want to find exit or")
    assert body["alternatives"][0]["intent"] == "find_exit"


def test_model_flag_falls_back_to_rules_when_not_loaded(settings, services):
    import dataclasses

    from fastapi.testclient import TestClient

    from app.main import create_app

    with TestClient(create_app(settings, dataclasses.replace(services, intent_model=None))) as c:
        body = c.post(URL, json={"text": "my feet hurt", "use_model": True}).json()
        assert body["resolver"]["name"] == "rule_based_intent"
        assert body["status"] == "UNSUPPORTED"
        assert c.get("/api/v1/status").json()["intent_model"] is None


def test_held_out_accuracy_beats_the_rules(model_ready):
    """The comparison reported by scripts/evaluate_intent.py, as a guard."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import evaluate_intent as ev
    from app.services.intent.rule_based import RuleBasedIntentResolver

    rules, model = ev.evaluate(RuleBasedIntentResolver())["all"], ev.evaluate(model_ready)["all"]
    n = len(json.loads((ROOT / "tests" / "data" / "intent_eval.json").read_text(encoding="utf-8"))["cases"])
    assert model["correct"] / n >= 0.75 > rules["correct"] / n
    assert model["wrong"] <= rules["wrong"] + 1  # never starts noticeably more wrong tasks
