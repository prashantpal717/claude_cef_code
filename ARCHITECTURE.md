# SCA backend — architecture map

A map, not an encyclopedia. Every claim is verified against code at `05d92e21`. Detail lives in
`docs/architecture/modules/`; contradictions with the supplied design documents are in
`DISCREPANCIES.md`.

This file is **read on demand**. It is deliberately not imported from `CLAUDE.md`.

---

## What this is, and what it is not

Two Python Azure Function Apps under `Supercharged_Code/SCA.Functions`, both on the **v2
programming model**. There are no `function.json` files; triggers are decorators in `function_app.py`.

**It is not** a standalone Flask service — though it contains one. **It is not** the frontend; the
Angular client is a sibling directory in the same monorepo. **It is not** where answer generation
happens: the retrieval endpoints return chunks and stop.

## Request lifecycle

### Path 1 — ChatGPT Action → native Functions route

A custom GPT calls an Action. The request crosses App Gateway and APIM, which impose the
`/<env>/data-analyzer` base path — **that prefix exists nowhere in this codebase**; `host.json` sets
`routePrefix: ""`.

It arrives at one of 8 routes registered in `az_ai_search/function_app.py:54-83`. Each decorated
function contains exactly one line: `return handle_request(req, endpoints.<name>_code)`.
`handle_request` is the authentication gate. It validates the bearer token — RS256, signing key
fetched from JWKS and matched by `kid`, issuer and audience both mandatory — then calls the handler
with a `user_details` dict.

The handler does its work and returns an `HttpResponse`. SQL-touching handlers wrap an audit write
in a `finally`.

### Path 2 — Web client → Flask route

The Angular client calls `/sca-api/<route>`. That matches a single wildcard Functions route
(`function_app.py:104`), which re-implements the same authentication check inline, injects the
authenticated email into the WSGI environ, and hands off to an embedded Flask application
(`endpoints/sca_api.py:15`) through `WsgiMiddleware`.

Inside Flask, `@auth_validation()` reads that injected header. It performs **no** validation of its
own; it is safe only because the wrapper overwrote any client-supplied value first.

13 routes serve the web client. **None of this path appears in any supplied design document.**

### Path 3 — Ingestion (no HTTP)

`data_ingestion` has no routes. A timer or an API-triggered enqueue puts a message on a queue; queue
and blob triggers drive everything else. See `docs/architecture/data-flows.md`.

## Trust boundaries

| Boundary | What crosses | What is checked |
|---|---|---|
| APIM → Function App | Bearer token, JSON body | Token signature, issuer, audience. **Not** `exp` when the claim is absent. Rate limiting and payload caps exist only at APIM — the app has none. |
| Caller → search filter | `refine` OData string | Field **names** validated against the live index schema. **Operators, structure, and values are not** — the string is concatenated in verbatim. |
| Caller → SQL endpoints | A complete SQL statement | `startswith("SELECT")` + a regex denylist. **Bypassable**; see `DISCREPANCIES.md` B5. |
| Ingested document → LLM prompt | Document text, taxonomy values | **Nothing.** Content is interpolated into prompts undelimited, and one template puts it in the *system* message. |
| Metadata workbook → index schema | User-authored column names | Validated API-side, loosely re-validated worker-side; the two diverge. |
| Function App → Azure services | Credentials | Key Vault by secret name for most; a plaintext `AZURE_CLIENT_SECRET` fallback exists. |

**There is no tenant boundary inside the application.** Isolation depends entirely on each
environment being deployed with differently-named containers and indexes (`2-raw-input`,
`2-dev-index`). No route scopes a read by caller identity, and no table carries a tenant column.
Authentication is real; **authorization is not** — the `roles` claim is checked for existence only.

## Subsystems

| Subsystem | One line | Doc |
|---|---|---|
| HTTP surface | 8 native Action routes + 13 Flask routes behind one wildcard bridge | [http-surface](docs/architecture/modules/http-surface.md) |
| RAG / retrieval | Embed → vector or hybrid search → best-effort semantic rerank → return chunks | [rag-retrieval](docs/architecture/modules/rag-retrieval.md) |
| Ingestion | SharePoint → blob → OCR → PII redaction → chunk → embed → JSONL → index | [ingestion](docs/architecture/modules/ingestion.md) |
| Metadata | Workbook → folder/file merge → persisted snapshot → read-time Applied/Not Added | [metadata](docs/architecture/modules/metadata.md) |
| Data layer | PostgreSQL, 13 tables, no migrations, model-generated SQL on 4 endpoints | [data-layer](docs/architecture/modules/data-layer.md) |
| Cross-cutting | Two `Config` classes, Key Vault, JWT auth, logging, clients | [cross-cutting](docs/architecture/modules/cross-cutting.md) |
| MDE | Bulk Q&A over a workbook, answered from the index or from generated SQL | [mde](docs/architecture/modules/mde.md) |
| Classification | 3-level spend taxonomy; 25 LLM prompts | [classification](docs/architecture/modules/classification.md) |
| Soda validation | LLM-authored data contracts run by `soda-core-postgres`; advisory only | [soda-validation](docs/architecture/modules/soda-validation.md) |

Ground facts — triggers, dependencies, conventions, vendor-directory hazards — are in
[00-system-map](docs/architecture/00-system-map.md).

## External dependencies

Azure OpenAI (embeddings + chat), Azure AI Search, Azure Document Intelligence, Azure Language
Service, Azure Blob Storage, Azure Storage Queues, Azure Key Vault, Microsoft Graph (SharePoint),
PostgreSQL, and LibreOffice as a subprocess. **No call anywhere has a timeout or a retry policy.**

Full detail, including which env var names configure each:
[external-dependencies](docs/architecture/external-dependencies.md).

## How to verify a change

This is the canonical procedure; module docs do not repeat it.

There is **no test suite, no linter, no type checker, and no CI pipeline in the product repo**, and
none may be added to it. Verification lives in the sidecar (decision D1).

1. **Automated.** Write tests under `<sidecar>/tests/` and run them with the sidecar venv:
   `<ctx>/.venv/Scripts/python -m pytest <ctx>/tests -q`. That venv is **Python 3.12.10** — matching
   the Functions worker — not the 3.14.3 first on `PATH`. If it is missing, run `setup.ps1`.
2. **What is worth testing.** Pure logic with no Azure dependency: the SQL validator regexes, the
   folder/file merge precedence, workbook validation rules, status transitions, response shaping.
   These carry the real risk and need no live services.
3. **Manual.** `func start` from the app's own directory, then a documented request. Paste the actual
   request and response into the PR.
4. **Always report honestly.** If tests did not run, say so. Do not describe a change as verified on
   the strength of a reading.

Because these tests live outside the product repo, they run for nobody else and in no pipeline. That
is a known and accepted cost — see `OPEN-QUESTIONS.md` C2.

## Where the sharp edges are

If you are new to this codebase, these five surprise people most:

1. **The Flask layer is invisible in the design docs** and is half the HTTP surface.
2. **Metadata precedence is row-granular**: a file listed on the File sheet takes that entire row, and
   blank cells erase folder-inherited values rather than falling through.
3. **The merged metadata is persisted**, so changing merge logic does nothing until re-applied.
4. **Feature flags read as `bool(os.getenv(...))`** — `"false"` is true.
5. **Every container, index, model, and schedule is env-driven.** No literal exists in code, so no
   document's stated value can be trusted.
