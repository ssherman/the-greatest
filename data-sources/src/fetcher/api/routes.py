"""POST /fetch, POST /fetch_file and GET /health (spec §2).

No `from __future__ import annotations`: the request body's class is built at
runtime from Settings, and FastAPI must see that real class in the signature.
"""

import base64
from dataclasses import asdict

from fastapi import APIRouter, Header

from fetcher.api.schemas import (
    ErrorBody,
    FetchResponseBody,
    FileFetchResponseBody,
    fetch_file_request_model,
    fetch_request_model,
)
from fetcher.fetcher import ERROR_STATUS, Fetcher, FetchRequest, FileFetchRequest
from fetcher.limiter import Priority

ERROR_RESPONSES = {status: {"model": ErrorBody} for status in sorted(set(ERROR_STATUS.values()))}


def priority_from_header(value: str | None) -> Priority:
    """The caller's lane. Only an explicit `interactive` gets the reserved slot;
    anything else is bulk, so a typo or a missing header never errors a fetch.
    It is a header, not a body field, so it never changes the request schema."""
    return "interactive" if value is not None and value.strip().lower() == "interactive" else "bulk"


def build_router(fetcher: Fetcher) -> APIRouter:
    router = APIRouter()
    FetchRequestBody = fetch_request_model(fetcher.settings)
    FileFetchRequestBody = fetch_file_request_model(fetcher.settings)

    @router.post("/fetch", response_model=FetchResponseBody, responses=ERROR_RESPONSES)
    async def fetch(
        body: FetchRequestBody, x_fetch_priority: str | None = Header(default=None)
    ) -> FetchResponseBody:
        priority = priority_from_header(x_fetch_priority)
        result = await fetcher.fetch(FetchRequest(**body.model_dump(), priority=priority))
        return FetchResponseBody(**asdict(result))

    @router.post("/fetch_file", response_model=FileFetchResponseBody, responses=ERROR_RESPONSES)
    async def fetch_file(
        body: FileFetchRequestBody, x_fetch_priority: str | None = Header(default=None)
    ) -> FileFetchResponseBody:
        priority = priority_from_header(x_fetch_priority)
        result = await fetcher.fetch_file(FileFetchRequest(**body.model_dump(), priority=priority))
        fields = asdict(result)
        raw = fields.pop("body")
        return FileFetchResponseBody(**fields, body_base64=base64.b64encode(raw).decode("ascii"))

    @router.get("/health")
    def health() -> dict:
        return fetcher.health()

    return router
