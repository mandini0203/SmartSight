from __future__ import annotations

from datetime import datetime
from enum import Enum

from typing import Literal

from pydantic import BaseModel, Field

from app.schemas.common import BoundingBox, ComponentInfo, DistanceEstimate, FrameInfo, RelativePosition


class SignKind(str, Enum):
    EXIT_SIGN = "exit_sign"
    DOOR = "door"
    RESTROOM_SIGN = "restroom_sign"
    SIGN = "sign"  # a board with readable text


class SignCandidate(BaseModel):
    kind: SignKind
    confidence: float = Field(..., ge=0, le=1, description="Combined confidence after verification checks.")
    detector_confidence: float | None = Field(None, ge=0, le=1)
    bbox: BoundingBox
    position: RelativePosition
    distance: DistanceEstimate | None = None
    evidence: list[str]
    sign_colour: str | None = None
    text: str | None = Field(None, description="Words read on the sign or door.")
    restroom: Literal["men", "women", "men_and_women"] | None = Field(
        None, description="Whose toilet a toilet sign is for, when the symbol or words say so.")


class SignsResponse(BaseModel):
    frame: FrameInfo
    timestamp: datetime
    candidates: list[SignCandidate]
    message: str
    detector: ComponentInfo
    text_reader: ComponentInfo | None = None
    processing_ms: float
    notes: list[str]
