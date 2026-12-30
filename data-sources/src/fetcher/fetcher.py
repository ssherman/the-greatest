"""One fetch, end to end (spec §2, §3, §6): check the URL, wait for a slot,
launch a fresh browser, load the page, and decide what the caller gets back.

Every decision is made here against the thin `Browser` protocol, so all of it is
tested with a fake browser.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import os
import time
from collections.abc import Awaitable, Callable, Iterator
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from urllib.parse import urlsplit

from fetcher.browser import (
    Browser,
    BrowserError,
    BrowserFailure,
    BrowserSession,
    DocumentResponse,
    DownloadStarted,
    InvalidSelector,
    LaunchFailed,
    NavigationTimeout,
    UpstreamUnreachable,
    WaitUntil,
)
from fetcher.budget import Budget, StageTimeout
from fetcher.guards import RequestFilter, first_non_public_hop
from fetcher.limiter import Limiter, Priority
from fetcher.settings import Settings
from fetcher.urlcheck import (
    HostChecker,
    InvalidUrl,
    Resolver,
    Unresolvable,
    origin,
    system_resolver,
)

log = logging.getLogger("fetcher")

# The selector wait stops this long before the deadline, so the HTML can still be read.
SELECTOR_RESERVE_S = 2.0
# A browser that takes longer than this to close is a leaked process (spec §3).
CLOSE_LIMIT_S = 5.0
# The redirect backstop's own limit, outside the budget: a page already read
# must not become a timeout because its redirect hops needed a DNS lookup.
REDIRECT_CHECK_LIMIT_S = 2.0
# A launch given at least this much budget that still times out is hung, not
# starved: launch + page takes about a second, so only a launch given this
# much room and still failing to finish points at a dead driver (spec §3).
LAUNCH_HANG_S = 10.0


@dataclass(frozen=True)
class FetchRequest:
    url: str
    wait_until: WaitUntil = "load"
    wait_for_selector: str | None = None
    timeout_ms: int = 30_000
    priority: Priority = "bulk"


@dataclass(frozen=True)
class FetchResult:
    url: str
    final_url: str
    status: int
    title: str
    html: str
    selector_found: bool | None
    elapsed_ms: int
    fetched_at: str


@dataclass(frozen=True)
class FileFetchRequest:
    url: str
    page_url: str | None = None
    timeout_ms: int = 30_000
    priority: Priority = "bulk"


@dataclass(frozen=True)
class FileFetchResult:
    url: str
    final_url: str
    status: int
    content_type: str | None
    body: bytes
    size_bytes: int
    elapsed_ms: int
    fetched_at: str


# The HTTP status each error code is sent under. The code is the contract; the
# status only has to get the body to the caller. Production reaches this service
# through a Cloudflare tunnel, and Cloudflare replaces the body of an origin 502
# or 504 with its own plain "error code: 502", so a code sent under either never
# arrives. Rails then cannot tell a dead site from this service being down: until
# 2026-12-29 every page failure reached it that way, and an agent was told to
# retry a host that does not exist. So a fetch that failed is a 500, whatever the
# reason. Never add 502 or 504 here.
ERROR_STATUS = {
    "invalid_url": 400,
    "invalid_selector": 400,
    "upstream_unreachable": 500,
    "html_too_large": 500,
    "file_too_large": 500,
    "browser_error": 500,
    "navigation_timeout": 500,
    "browser_unavailable": 503,
}


class FetchError(Exception):
    """A fetch that ends in the error body `{"error": code, "detail": detail}` (spec §2).
    Its status comes from ERROR_STATUS, so no call site can pick one."""

    def __init__(self, code: str, detail: str) -> None:
        super().__init__(f"{code}: {detail}")
        self.code = code
        self.http_status = ERROR_STATUS[code]
        self.detail = detail


@dataclass
class _LogLine:
    """One structured line per fetch (spec §9). Never the HTML."""

    event: str = "fetch"
    host: str | None = None
    outcome: str | None = None
    status: int | None = None
    elapsed_ms: int | None = None
    launch_ms: int | None = None
    waited: bool = False
    priority: str = "bulk"


@dataclass
class _FileLogLine(_LogLine):
    """A file fetch's line: the page line's keys plus the size. Never the bytes."""

    event: str = "fetch_file"
    size_bytes: int | None = None


def exit_process(reason: str) -> None:
    """The default fatal hook: log, then exit a second later so the current
    response still goes out. Compose's restart policy brings the container back
    with a new driver, display and fingerprint (spec §3)."""
    log.critical(json.dumps({"event": "exiting", "reason": reason}))
    asyncio.get_running_loop().call_later(1.0, os._exit, 1)


def _ms_since(started: float) -> int:
    return int((time.monotonic() - started) * 1000)


def _raise_for_refused_navigation(request_filter: RequestFilter) -> None:
    """A main-frame navigation the filter refused is why the page never loaded:
    in Firefox the refusal does not fail `goto`, which times out instead. Answer
    with the refusal's reason, so a caller sees a bad address as `invalid_url`
    and a dead host as `upstream_unreachable`, neither of which counts against
    the Rails breaker."""
    if request_filter.blocked_navigations:
        host = request_filter.blocked_navigations[0]
        detail = f"navigation to {host} was blocked: it resolves to a non-public address"
        raise FetchError("invalid_url", detail) from None
    if request_filter.unresolved_navigations:
        host = request_filter.unresolved_navigations[0]
        detail = f"navigation to {host} failed: the host does not resolve"
        raise FetchError("upstream_unreachable", detail) from None


def _drop_lone_surrogates(text: str) -> str:
    """A lone surrogate -- half of an emoji a JS `slice()` cut in two, restored
    that way by Playwright's own JSON transport -- cannot be UTF-8 encoded.
    Replace it with U+FFFD before anything downstream tries (spec §2)."""
    return text.encode("utf-16", "surrogatepass").decode("utf-16", "replace")


class Fetcher:
    def __init__(
        self,
        settings: Settings,
        browser: Browser,
        *,
        resolver: Resolver = system_resolver,
        on_fatal: Callable[[str], None] = exit_process,
        close_limit_s: float = CLOSE_LIMIT_S,
        launch_hang_s: float = LAUNCH_HANG_S,
    ) -> None:
        self.settings = settings
        self._browser = browser
        self._resolver = resolver
        self._on_fatal = on_fatal
        self._close_limit_s = close_limit_s
        self._launch_hang_s = launch_hang_s
        self._limiter = Limiter(
            settings.max_concurrency,
            settings.host_interval_ms / 1000,
            interactive_reserved=settings.interactive_reserved,
        )
        self._launch_failures = 0
        self._started_at = time.monotonic()
        self._counts = {"ok": 0, "failed": 0, "in_flight": 0}

    async def start(self) -> None:
        await self._browser.start()

    async def stop(self) -> None:
        await self._browser.stop()

    def health(self) -> dict:
        return {
            **self._browser.describe(),
            "uptime_s": int(time.monotonic() - self._started_at),
            "fetches": dict(self._counts),
            "launch_failures_in_a_row": self._launch_failures,
        }

    async def fetch(self, request: FetchRequest) -> FetchResult:
        started = time.monotonic()
        line = _LogLine()

        async def work(session, budget, request_filter):
            return await self._read(session, request, budget, request_filter, started)

        async def run() -> FetchResult:
            return await self._run(request.url, request.timeout_ms, request.priority, line, work)

        return await self._counted(line, started, run)

    async def fetch_file(self, request: FileFetchRequest) -> FileFetchResult:
        started = time.monotonic()
        line = _FileLogLine()
        page_url = request.page_url

        def choose_page_url() -> None:
            nonlocal page_url
            if page_url is None:
                parts = urlsplit(request.url)
                page_url = f"{parts.scheme}://{parts.netloc}/robots.txt"
            elif origin(page_url) != origin(request.url):
                raise FetchError("invalid_url", "page_url must have the same origin as url")

        async def work(session, budget, request_filter):
            return await self._read_file(
                session, request, page_url, budget, request_filter, started
            )

        async def run() -> FileFetchResult:
            return await self._run(
                request.url,
                request.timeout_ms,
                request.priority,
                line,
                work,
                before_launch=choose_page_url,
            )

        def on_ok(result: FileFetchResult) -> None:
            line.size_bytes = result.size_bytes

        return await self._counted(line, started, run, on_ok)

    async def _counted(self, line: _LogLine, started: float, run, on_ok=None):
        """Count the fetch and log its one line, whatever way it ends."""
        self._counts["in_flight"] += 1
        try:
            result = await run()
        except FetchError as exc:
            self._counts["failed"] += 1
            line.outcome = exc.code
            raise
        except asyncio.CancelledError:
            self._counts["failed"] += 1
            line.outcome = "cancelled"
            raise
        except Exception:
            self._counts["failed"] += 1
            line.outcome = "internal_error"
            raise
        else:
            self._counts["ok"] += 1
            line.outcome = "ok"
            line.status = result.status
            if on_ok is not None:
                on_ok(result)
            return result
        finally:
            self._counts["in_flight"] -= 1
            line.elapsed_ms = _ms_since(started)
            log.info(json.dumps(asdict(line)))

    async def _run(
        self,
        url: str,
        timeout_ms: int,
        priority: Priority,
        line: _LogLine,
        work: Callable[..., Awaitable],
        before_launch: Callable[[], None] | None = None,
    ):
        """Check the host, take a slot, launch a browser, run `work` on it, close it."""
        line.priority = priority
        budget = Budget(timeout_ms / 1000)
        hosts = HostChecker(self._resolver)
        try:
            try:
                target = await budget.run(hosts.check(url), "resolving the host")
                if before_launch is not None:
                    before_launch()
            except InvalidUrl as exc:
                raise FetchError("invalid_url", str(exc)) from None
            except Unresolvable as exc:
                raise FetchError("upstream_unreachable", str(exc)) from None
            line.host = target.host
            async with self._limiter.slot(target.host, budget, priority) as waited:
                line.waited = waited
                return await self._in_browser(budget, hosts, line, work)
        except StageTimeout as exc:
            detail = f"the budget ran out while {exc.stage}"
            raise FetchError("navigation_timeout", detail) from None

    async def _in_browser(
        self,
        budget: Budget,
        hosts: HostChecker,
        line: _LogLine,
        work: Callable[..., Awaitable],
    ):
        request_filter = RequestFilter(hosts)
        launch_started = time.monotonic()
        launch_budget_s = budget.remaining()
        try:
            session = await budget.run(
                self._browser.launch(request_filter, launch_budget_s), "launching the browser"
            )
        except StageTimeout:
            # A launch given at least LAUNCH_HANG_S and still not back is a dead
            # driver; one given less was starved of budget, not hung (spec §3).
            if launch_budget_s >= self._launch_hang_s:
                self._launch_failed()
            raise
        except LaunchFailed as exc:
            self._launch_failed()
            raise FetchError("browser_unavailable", str(exc)) from None
        self._launch_failures = 0
        line.launch_ms = _ms_since(launch_started)
        try:
            return await work(session, budget, request_filter)
        finally:
            await self._close(session)

    async def _check_hops(self, responses: list[DocumentResponse], what: str) -> None:
        """The redirect backstop: no hop of `responses` may be non-public."""
        try:
            hop = await asyncio.wait_for(
                first_non_public_hop(responses, self._resolver), timeout=REDIRECT_CHECK_LIMIT_S
            )
        except TimeoutError:
            hop = (f"the {what}'s redirect hops", "could not be checked in time")
        if hop is not None:
            host, reason = hop
            detail = f"the {what} went through {host}, which {reason}"
            # The backstop failed closed rather than found a non-public address:
            # that is this service's own DNS coming up empty or too slow, not
            # something wrong with the request, so it is retryable rather
            # than the caller's fault (400).
            if reason in ("no longer resolves", "could not be checked in time"):
                raise FetchError("upstream_unreachable", detail)
            raise FetchError("invalid_url", detail)

    async def _read(
        self,
        session: BrowserSession,
        request: FetchRequest,
        budget: Budget,
        request_filter: RequestFilter,
        started: float,
    ) -> FetchResult:
        with self._mapped("loading the page", request_filter):
            await budget.run(
                session.goto(request.url, request.wait_until, budget.remaining()),
                "loading the page",
            )

        selector_found = None
        if request.wait_for_selector is not None:
            selector_found = await self._wait_for_selector(
                session, request.wait_for_selector, budget, request_filter
            )

        with self._mapped("reading the HTML", request_filter):
            html = await budget.run(session.content(), "reading the HTML")
            title = await budget.run(session.title(), "reading the HTML")
        html = _drop_lone_surrogates(html)
        title = _drop_lone_surrogates(title)

        responses = session.document_responses()
        await self._check_hops(responses, "page")
        if not responses:
            raise FetchError("browser_error", "navigation produced no document response")

        size = len(html.encode("utf-8"))
        cap = self.settings.max_html_bytes
        if size > cap:
            raise FetchError("html_too_large", f"the HTML is {size} bytes, over the {cap}-byte cap")

        last = responses[-1]
        return FetchResult(
            url=request.url,
            final_url=last.url,
            status=last.status,
            title=title,
            html=html,
            selector_found=selector_found,
            elapsed_ms=_ms_since(started),
            fetched_at=datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        )

    async def _read_file(
        self,
        session: BrowserSession,
        request: FileFetchRequest,
        page_url: str,
        budget: Budget,
        request_filter: RequestFilter,
        started: float,
    ) -> FileFetchResult:
        with self._mapped("loading the page", request_filter):
            try:
                await budget.run(
                    session.goto(page_url, "load", budget.remaining()), "loading the page"
                )
            except DownloadStarted:
                detail = (
                    "page_url is not a displayable page: loading it started a download; "
                    "pass a different page_url"
                )
                raise FetchError("invalid_url", detail) from None

        responses = session.document_responses()
        await self._check_hops(responses, "page")
        if not responses:
            raise FetchError("browser_error", "navigation produced no document response")
        landed = responses[-1].url
        try:
            same_origin = origin(landed) == origin(request.url)
        except InvalidUrl:
            same_origin = False
        if not same_origin:
            parts = urlsplit(landed)
            detail = (
                f"the page load landed on {parts.scheme}://{parts.hostname}, not url's origin; "
                "pass a page_url on url's origin, or request the file from the origin "
                "the site redirects to"
            )
            raise FetchError("invalid_url", detail)

        cap = self.settings.max_file_bytes
        with self._mapped("downloading the file", request_filter):
            outcome = await budget.run(session.fetch_file(request.url, cap), "downloading the file")

        file_responses = session.file_responses()
        await self._check_hops(file_responses, "file request")
        if outcome.outcome == "rejected":
            detail = f"the in-page request for the file was rejected: {outcome.detail}"
            raise FetchError("upstream_unreachable", detail)
        size = outcome.size_bytes if outcome.outcome == "too_large" else len(outcome.body)
        if outcome.outcome == "too_large" or size > cap:
            raise FetchError("file_too_large", f"the file is {size} bytes, over the {cap}-byte cap")
        if not file_responses:
            raise FetchError("browser_error", "the file request produced no recorded response")

        return FileFetchResult(
            url=request.url,
            final_url=outcome.final_url or request.url,
            status=outcome.status or 0,
            content_type=outcome.content_type,
            body=outcome.body,
            size_bytes=len(outcome.body),
            elapsed_ms=_ms_since(started),
            fetched_at=datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        )

    async def _wait_for_selector(
        self,
        session: BrowserSession,
        selector: str,
        budget: Budget,
        request_filter: RequestFilter,
    ) -> bool:
        wait_s = budget.remaining() - SELECTOR_RESERVE_S
        if wait_s <= 0:
            return False
        with self._mapped("waiting for the selector", request_filter):
            return await budget.run(
                session.wait_for_selector(selector, wait_s), "waiting for the selector"
            )

    @contextlib.contextmanager
    def _mapped(self, stage: str, request_filter: RequestFilter) -> Iterator[None]:
        """Translate a browser failure during `stage` into the caller's answer (spec §2)."""
        try:
            yield
        except StageTimeout:
            _raise_for_refused_navigation(request_filter)
            raise
        except NavigationTimeout:
            _raise_for_refused_navigation(request_filter)
            raise StageTimeout(stage) from None
        except UpstreamUnreachable as exc:
            raise FetchError("upstream_unreachable", str(exc)) from None
        except InvalidSelector as exc:
            raise FetchError("invalid_selector", str(exc)) from None
        except BrowserError as exc:
            _raise_for_refused_navigation(request_filter)
            raise FetchError("browser_error", str(exc)) from None
        except BrowserFailure as exc:
            raise FetchError("browser_error", str(exc)) from None

    async def _close(self, session: BrowserSession) -> None:
        try:
            await asyncio.wait_for(session.close(), timeout=self._close_limit_s)
        except TimeoutError:
            # A Firefox that will not close is a leaked process (spec §3).
            self._on_fatal(f"a browser did not close within {self._close_limit_s:g}s")
        except Exception:  # an already-crashed browser can fail to close; it is gone anyway
            log.warning(json.dumps({"event": "close_failed"}))

    def _launch_failed(self) -> None:
        self._launch_failures += 1
        if self._launch_failures == self.settings.max_launch_failures:
            self._on_fatal(f"{self._launch_failures} browser launches failed in a row")
