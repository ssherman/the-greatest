"""Client for the books admin agent-queue endpoint."""

from __future__ import annotations

from dataclasses import dataclass

import httpx

PATH = "/api/v1/admin/agent_queues"


class SiteError(Exception):
    """The site refused the request; retrying will not help (a bug on our side)."""


class SiteAuthError(SiteError):
    """401 (token missing, wrong or expired) or 403 (scope missing or request blocked)."""


class SiteUnavailable(SiteError):
    """5xx, 429, a timeout or a connection error: worth retrying later."""


@dataclass(frozen=True)
class QueueInfo:
    key: str
    label: str
    waiting: int
    lease_minutes: int
    batch_limit: int
    prompt: str


class SiteClient:
    def __init__(self, base_url: str, token: str, http: httpx.Client | None = None):
        self._base_url = base_url.rstrip("/")
        self._token = token
        self._http = http or httpx.Client(timeout=30.0)

    def list_queues(self, default_claims: int, claims: dict[str, int]) -> list[QueueInfo]:
        params: dict[str, int] = {"claims_per_session": default_claims}
        params.update({f"claims[{key}]": count for key, count in claims.items()})
        try:
            response = self._http.get(
                self._base_url + PATH,
                params=params,
                headers={"Authorization": f"Bearer {self._token}", "Accept": "application/json"},
            )
        except httpx.TransportError as error:
            raise SiteUnavailable(f"site unreachable: {error}") from error
        except httpx.HTTPError as error:
            raise SiteError(f"request failed: {error!r}") from error

        status = response.status_code
        if status == 401:
            raise SiteAuthError(
                "site answered 401: the token is missing, wrong or expired; renew it"
            )
        if status == 403:
            raise SiteAuthError(
                "site answered 403: the token lacks books:admin:merge, or the request was "
                f"blocked ({self._detail(response)[:200]})"
            )
        if status == 429 or status >= 500:
            raise SiteUnavailable(f"site answered {status}")
        if status != 200:
            raise SiteError(f"site answered {status}: {self._detail(response)}")
        try:
            rows = response.json()["data"]
            return [
                QueueInfo(**{name: row[name] for name in QueueInfo.__annotations__}) for row in rows
            ]
        except (ValueError, KeyError, TypeError) as error:
            raise SiteError(f"unexpected response shape: {error!r}") from error

    @staticmethod
    def _detail(response: httpx.Response) -> str:
        try:
            body = response.json()
        except ValueError:
            return response.text[:200]
        if isinstance(body, dict):
            return str(body.get("error") or body.get("detail") or body)
        return str(body)
