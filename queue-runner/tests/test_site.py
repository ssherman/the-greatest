import httpx
import pytest

from queue_runner.site import QueueInfo, SiteAuthError, SiteClient, SiteError, SiteUnavailable

URL = "https://books.example.test"


def row(key, waiting=1):
    return {
        "key": key,
        "label": key.title(),
        "waiting": waiting,
        "lease_minutes": 30,
        "batch_limit": 5,
        "prompt": f"work {key}",
    }


@pytest.fixture
def client():
    return SiteClient(URL, "secret")


def test_list_queues_parses_rows_in_order(httpx_mock, client):
    httpx_mock.add_response(json={"data": [row("corrections"), row("origin", 7)]})
    queues = client.list_queues(1, {})
    assert [q.key for q in queues] == ["corrections", "origin"]
    assert queues[1] == QueueInfo("origin", "Origin", 7, 30, 5, "work origin")
    request = httpx_mock.get_request()
    assert request.headers["Authorization"] == "Bearer secret"
    assert request.url.path == "/api/v1/admin/agent_queues"


def test_list_queues_sends_claims_params(httpx_mock, client):
    httpx_mock.add_response(json={"data": []})
    client.list_queues(1, {"origin": 3})
    assert httpx_mock.get_request().url.query == b"claims_per_session=1&claims%5Borigin%5D=3"


def test_list_queues_401_says_renew_the_token(httpx_mock, client):
    httpx_mock.add_response(status_code=401, json={"error": "no"})
    with pytest.raises(SiteAuthError, match="expired; renew it"):
        client.list_queues(1, {})


def test_list_queues_403_names_the_scope_and_snippets_the_body(httpx_mock, client):
    httpx_mock.add_response(status_code=403, text="blocked " + "x" * 500)
    with pytest.raises(SiteAuthError, match="lacks books:admin:merge") as info:
        client.list_queues(1, {})
    assert "renew it" not in str(info.value)
    assert "blocked" in str(info.value) and len(str(info.value)) < 400


@pytest.mark.parametrize("status", [429, 503])
def test_list_queues_retryable_statuses_raise_unavailable(httpx_mock, client, status):
    httpx_mock.add_response(status_code=status)
    with pytest.raises(SiteUnavailable):
        client.list_queues(1, {})


def test_list_queues_400_raises_site_error_with_detail(httpx_mock, client):
    httpx_mock.add_response(status_code=400, json={"error": "claims out of range"})
    with pytest.raises(SiteError, match="claims out of range") as info:
        client.list_queues(1, {})
    assert not isinstance(info.value, SiteAuthError | SiteUnavailable)


def test_list_queues_timeout_raises_unavailable(httpx_mock, client):
    httpx_mock.add_exception(httpx.ReadTimeout("slow"))
    with pytest.raises(SiteUnavailable):
        client.list_queues(1, {})


def test_list_queues_connection_error_raises_unavailable(httpx_mock, client):
    httpx_mock.add_exception(httpx.ConnectError("down"))
    with pytest.raises(SiteUnavailable):
        client.list_queues(1, {})


def test_list_queues_non_transport_http_error_is_plain_site_error(httpx_mock, client):
    httpx_mock.add_exception(httpx.TooManyRedirects("loop"))
    with pytest.raises(SiteError) as info:
        client.list_queues(1, {})
    assert not isinstance(info.value, SiteUnavailable)


def test_list_queues_non_json_200_raises_site_error(httpx_mock, client):
    httpx_mock.add_response(text="<html>oops</html>")
    with pytest.raises(SiteError, match="unexpected response"):
        client.list_queues(1, {})
