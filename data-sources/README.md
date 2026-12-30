# data-sources

Backend book-data sources for The Greatest. Each source distills public bulk data
into an immutable Parquet artifact and serves it over a small read-only HTTP API.
Nothing here writes to the Rails database.

- `src/common/` — shared, versioned normalizer, schemas, comparators, build gates.
- `src/openlibrary/` — the Open Library source: pipeline, matcher, API, evaluation set.
- `src/fetcher/` — the page fetcher: URL in, rendered HTML out, one Camoufox browser per fetch.

## Commands

    uv sync --locked --extra fetcher   # install; FAILS if uv.lock does not match pyproject.toml
    uv run pytest             # tests (fixture data only, never the real artifact)
    uv run ruff check .
    uv run ruff format --check .

Building an artifact is documented in `docs/features/open-library-data-service.md`
at the project root.

## Running the API

The service is **never on a public request path** -- it is a private backend
that Rails (or anything else internal) reaches over plain HTTP. Run it
alongside the Rails app, or on trusted infrastructure only.

**Local**, against an artifact already built at `OL_DATA_ROOT`:

    OL_DATA_ROOT=/home/shane/ol-data OL_DATA_VERSION=2026-07-31 \
      uv run uvicorn --factory openlibrary.api.main:factory --host 127.0.0.1 --port 8080

`OL_DATA_VERSION` is required (an explicit version directory, never a
symlink, and one whose `manifest.json` records `gates_passed: true` -- see
`deps.py`; a missing variable is a `ConfigurationError` naming it).
`OL_API_MEMORY_LIMIT` (default `8GB`) and `OL_API_TEMP_DIR` (default the
system temp dir) are optional.

**Docker**, via the compose file in this directory:

    docker compose up -d api                              # serves 127.0.0.1:8080, artifact mounted read-only
    docker compose --profile build run --rm build          # rebuild an artifact; artifact mounted writable

`OL_DATA_HOST` (default `/home/shane/ol-data`) picks the artifact root on the
host; `OL_DATA_VERSION` (default `2026-07-31`) picks the version directory.
Override either on the command line: `OL_DATA_VERSION=2026-08-31 docker
compose up -d api`. The port binds to loopback by default (`OL_API_BIND`,
default `127.0.0.1`): set `OL_API_BIND=0.0.0.0` only where Rails is not on
the same host, and never put the service on a public request path.

**Endpoints** (full response shapes and measured latencies are in
`docs/features/open-library-data-service.md`, "Service, measured"):

    GET  /version                          curl localhost:8080/version
    GET  /works/{key}                      curl localhost:8080/works/OL81205W
    GET  /works/{key}/editions             curl localhost:8080/works/OL81205W/editions
    GET  /works/{key}/editions/page        curl 'localhost:8080/works/OL52267W/editions/page?limit=25&language=eng'
    GET  /editions/{key}                   curl localhost:8080/editions/OL3955085M
    GET  /authors/{key}                    curl localhost:8080/authors/OL19964A
    GET  /authors/{key}/works              curl 'localhost:8080/authors/OL19964A/works?limit=10'
    GET  /authors/{key}/works/page         curl 'localhost:8080/authors/OL13066A/works/page?limit=25'
    GET  /identifiers/{type}/{value}       curl localhost:8080/identifiers/isbn13/9780141181722
    POST /works/batch                      curl -X POST localhost:8080/works/batch \
                                              -H 'content-type: application/json' -d '{"keys":["OL81205W"]}'
    POST /authors/batch                    curl -X POST localhost:8080/authors/batch \
                                              -H 'content-type: application/json' -d '{"keys":["OL19964A"]}'
    POST /resolve                          curl -X POST localhost:8080/resolve \
                                              -H 'content-type: application/json' \
                                              -d '{"title":"The Great Gatsby","author_names":["F. Scott Fitzgerald"],"year":1925}'

Request bodies are strict: an unknown field (`"author"`, `"isbn"`) is a 422
naming it, never a 200 that silently ignored it.

## Running the WorldCat API

The `worldcat` package serves exact ISBN and OCLC lookups from a frozen
WorldCat dump (Anna's Archive, 2025-09-04). Full doc:
`docs/features/worldcat-data-service.md`. The artifact is built once on the
development machine (the zstd reader is a build-only extra, never in the
image):

    uv run python -m worldcat.pipeline.build \
        --source "/mnt/e/annas archive worldcat/<aacid file>.jsonl.seekable.zst" \
        --root /home/shane/wc-data --dump-date 2025-09-04 --workers 8 --memory-limit 30GB --threads 16 \
        --catalogue-isbns /home/shane/wc-data/our_isbns.txt

The API (`worldcat.Dockerfile`) refuses to boot unless the version directory's
`manifest.json` has `gates_passed: true`. Its compose service sits behind the
`worldcat` profile, so a plain `docker compose up` never starts it:

    docker compose --profile worldcat up -d --build worldcat   # serves 127.0.0.1:8082
    curl -s localhost:8082/version

There is no refresh: the dump is frozen, so a new version means a new build.
A build that dies after extract keeps its shards: add `--resume` to distill them
instead of extracting again.

## Running the page fetcher

Its own image (`fetcher.Dockerfile`) and compose service, so the Open Library
image never carries Firefox. Full doc: `docs/features/page-fetcher-service.md`.

    docker compose up -d --build fetcher        # serves 127.0.0.1:8081
    curl -s localhost:8081/health

Tests need the extra (`uv sync --locked --extra fetcher`) but never a browser.
The port binds to loopback by default (`FETCHER_BIND`): the same rule as the
API above.

## Running the recommender

The collaborative-filtering trainer for book recommendations
(`docs/features/recommendations.md`, "Collaborative signal"). Install with the
`recommender` extra; it is never part of the Open Library or fetcher images.

```bash
uv sync --locked --extra fetcher --extra recommender
# files in, files out (development, the Rails harness loop):
uv run python -m recommender.cli train --input <export.csv.gz> --output-dir <dir> --name <export-name>
# store in, store out (what the home server's timer runs; --store-dir for a local store):
uv run python -m recommender.cli run --store-dir <dir> --work-dir /tmp/recommender
```

`train` writes `<name>.csv.gz` (`item_id,neighbor_id,weight`) and `<name>.json`
(the manifest, including the trainer's own hold-one-out hit@10 and recall@50).
`run` pulls the latest export, refuses one older than `--max-export-age-days`,
trains, pushes, and moves the `latest` pointer only when the new model's hit@10
is at least `--gate-ratio` × the previous model's. The image:
`docker compose --profile recommender build recommender`.
