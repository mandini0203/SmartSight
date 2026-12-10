from __future__ import annotations

import logging

from fastapi import APIRouter, Depends

from app.api.deps import get_services
from app.schemas.common import ErrorResponse
from app.schemas.intent import IntentRequest, IntentResponse
from app.services.registry import Services

router = APIRouter(prefix="/api/v1/intent", tags=["intent"])
logger = logging.getLogger("smartsight.intent")


@router.post("/resolve", response_model=IntentResponse, responses={422: {"model": ErrorResponse}},
             summary="Resolve a spoken or typed task intention (rules, optionally plus the sentence model)")
def resolve(request: IntentRequest, services: Services = Depends(get_services)) -> IntentResponse:
    """Maps text such as "where is my phone" to a supported task.

    In-app navigation and scan control are handled by the phone and return
    ``UNSUPPORTED`` with the matched rule ``app_command``.

    With ``use_model: true`` the pretrained sentence model also helps, for
    requests the rules do not cover. Without it (the default), or if the model
    is not loaded, only the rules are used.
    """
    resolver = services.intent_model if request.use_model and services.intent_model else services.intent
    result = resolver.resolve(request)
    # Log the outcome only, never the user's words.
    logger.info("intent=%s status=%s chars=%d", result.intent, result.status.value, len(request.text))
    return result
