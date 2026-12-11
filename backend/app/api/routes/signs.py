from __future__ import annotations

import time
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, File, Form, UploadFile

from app.api.deps import get_services, validate_fov
from app.errors import ServiceUnavailableError
from app.schemas.common import BoundingBox, ErrorResponse, FrameInfo
from app.schemas.signs import SignCandidate, SignKind, SignsResponse
from app.services.distance import spoken_distance
from app.services.registry import Services
from app.services.signs.fusion import fuse
from app.services.spatial import relative_position
from app.utils.image_io import DecodedImage, load_upload

router = APIRouter(prefix="/api/v1/signs", tags=["doors and signs"])

# Distance priors exist for these; a toilet sign is about the size of an exit sign.
DISTANCE_LABEL = {SignKind.EXIT_SIGN: "exit sign", SignKind.DOOR: "door", SignKind.RESTROOM_SIGN: "exit sign"}
WEAK = 0.35
MAX_SENTENCES = 3


def _where(c: SignCandidate) -> str:
    text = c.position.description.split(",")[0] + f", at {c.position.clock_label}"
    if c.distance:
        text += f", {spoken_distance(c.distance)}"
    return text


def _toilet(c: SignCandidate) -> str:
    return {
        "men": "A men's toilet sign",
        "women": "A women's toilet sign",
        "men_and_women": "A toilet sign for men and women",
    }.get(c.restroom or "", "A toilet sign")


def describe(candidates: list[SignCandidate]) -> str:
    """Spoken summary: the exit first, then toilets, a door and what signs say."""
    def best(kind: SignKind) -> SignCandidate | None:
        return next((c for c in candidates if c.kind == kind), None)

    sentences: list[str] = []
    exit_sign = best(SignKind.EXIT_SIGN)
    if exit_sign:
        sentences.append(f"An exit sign may be {_where(exit_sign)}."
                         + (" This is a weak candidate; please confirm it." if exit_sign.confidence < WEAK else ""))
    toilet = best(SignKind.RESTROOM_SIGN)
    if toilet:
        sentences.append(f"{_toilet(toilet)} may be {_where(toilet)}.")
    door = best(SignKind.DOOR)
    if door:
        sentences.append(f"A door may be {_where(door)}."
                         + (f' It reads "{door.text}".' if door.text else ""))
    for c in candidates:
        if len(sentences) >= MAX_SENTENCES:
            break
        if c.kind == SignKind.SIGN and c.text:
            sentences.append(f'A sign {_where(c)}, reads "{c.text}".')
    if not sentences:
        return "I can't see an exit sign, a door, a toilet sign or any writing in this view. Turn slowly and scan again."
    return " ".join(sentences)


async def run_sign_detection(img: DecodedImage, frame: FrameInfo, services: Services,
                             fov: float | None) -> SignsResponse:
    if not services.door_sign.is_ready():
        raise ServiceUnavailableError("The door and sign detector is not available.")
    start = time.perf_counter()
    # Run one after the other: side by side, both models compete for the same
    # CPU cores and a scan was slower overall.
    raw = await services.gate.run(services.door_sign.detect, img.rgb)
    if services.sign_text is not None:
        lines = await services.gate.run(services.sign_text.read, img.rgb)
        raw = fuse(raw, lines, img.width, img.height)
    fov = fov or services.settings.camera_fov_degrees
    candidates: list[SignCandidate] = []
    for r in raw[:15]:
        bbox = BoundingBox(x1=round(r.box[0], 1), y1=round(r.box[1], 1), x2=round(r.box[2], 1), y2=round(r.box[3], 1))
        kind = SignKind(r.kind)
        label = DISTANCE_LABEL.get(kind)
        candidates.append(SignCandidate(
            kind=kind, confidence=r.confidence, detector_confidence=r.detector_confidence,
            bbox=bbox, position=relative_position(bbox, frame, fov),
            distance=services.distance.estimate(label, bbox, frame, fov) if services.distance and label else None,
            evidence=r.evidence, sign_colour=r.sign_colour, text=r.text, restroom=r.restroom,
        ))
    notes = ["Candidates must be confirmed by the user; signs and doors can be missed or confused."]
    if "door" not in services.door_sign.supported_kinds:
        notes.append("Door detection is unavailable with the current fallback detector.")
    if services.sign_text is None:
        notes.append("Text on signs is not read: the text reader is unavailable.")
    return SignsResponse(
        frame=frame, timestamp=datetime.now(timezone.utc), candidates=candidates, message=describe(candidates),
        detector=services.door_sign.info, text_reader=services.sign_text.info if services.sign_text else None,
        processing_ms=round((time.perf_counter() - start) * 1000, 1), notes=notes,
    )


@router.post(
    "/detect",
    response_model=SignsResponse,
    responses={413: {"model": ErrorResponse}, 415: {"model": ErrorResponse}, 422: {"model": ErrorResponse},
               503: {"model": ErrorResponse}, 504: {"model": ErrorResponse}},
    summary="Find exits, doors, toilet signs and the text on signs",
)
async def detect_signs(
    image: UploadFile = File(...),
    frame_id: str | None = Form(None, max_length=64),
    camera_fov_degrees: float | None = Form(None),
    services: Services = Depends(get_services),
) -> SignsResponse:
    fov = validate_fov(camera_fov_degrees)
    img = await load_upload(image, services.settings)
    frame = FrameInfo(width=img.width, height=img.height, frame_id=frame_id)
    return await run_sign_detection(img, frame, services, fov)
