# SCA backend — Azure Functions (Python)

Two Python Azure Function Apps in `Supercharged_Code/SCA.Functions`, both on the **v2 programming
model** (decorators in `function_app.py`; there are no `function.json` files). `az_ai_search` serves
8 native HTTP routes for ChatGPT Actions **and** bridges a wildcard route into an *embedded Flask
app* reached at `/sca-api/<route>`. `data_ingestion` is triggers only — no HTTP. This is **not** a
standalone Flask service, and it is **not** the frontend: the Angular client is a sibling directory
and out of scope. Retrieval returns chunks to the caller; **generation happens outside this repo.**

## Layout

The project root is a **subdirectory of a monorepo**; the git root is two levels up, so
`git status` reports the frontend and scripts too. `<ctx>` below means
`../../../SuperChargedAnalytics-context/` — the sidecar, a sibling of the git root, where all docs
live.

## Commands

There is **no test suite, no linter, no type checker, and no CI pipeline in the product repo.**
Do not go looking for them. Verification tooling lives in the sidecar (decision D1).

```bash
func start                                                        # from an app's own directory
<ctx>/.venv/Scripts/python -m pytest <ctx>/tests -q               # 3.12.10 venv, NOT the 3.14 on PATH
<ctx>/.venv/Scripts/python -m pytest <ctx>/tests/t.py::test_x -q  # single test
```

If `<ctx>/.venv` is missing run `<ctx>/setup.ps1`; never install into the interpreter on `PATH`.

## Gotchas that cost an hour if unknown

- **Python on `PATH` is 3.14.3; the Functions worker needs 3.12.** Always use the sidecar venv.
- **`Supercharged_BE_Demo/` is stale scaffolding with zero source files.** Never read it; never let
  a glob match it.
- **No `/api` route prefix** (`routePrefix: ""`). The `/<env>/data-analyzer` base path is imposed by
  APIM, not this app, and appears nowhere in backend code.
- **Flask routes are reached at `/sca-api/<route>`**, not `/<route>`.
- **Container, index, and model names and every cron schedule are env-driven.** No literal exists in
  code. Never hardcode one and never trust a value from a design document — see `<ctx>/DISCREPANCIES.md`.
- **There are two separate `Config` classes**, one per app, read at import time. They drift. Changing
  one does not change the other.
- **`local.settings.json` is tracked in git and appears to hold live credentials.** Never open it,
  never echo it, never copy a value from it.

## Navigation — read only what the task touches

| Working on | Read |
|---|---|
| Adding/changing an HTTP route, request or response shape | `<ctx>/docs/architecture/modules/http-surface.md` |
| Search, vector/hybrid query, OData filters, highlighting | `<ctx>/docs/architecture/modules/rag-retrieval.md` |
| Ingestion, SharePoint sync, OCR, PII, chunking | `<ctx>/docs/architecture/modules/ingestion.md` |
| Metadata attributes, workbook, apply/view, precedence | `<ctx>/docs/architecture/modules/metadata.md` |
| Postgres, SQL construction, text-to-SQL, `/ddl` | `<ctx>/docs/architecture/modules/data-layer.md` |
| Config, secrets, auth, logging, retries, Azure clients | `<ctx>/docs/architecture/modules/cross-cutting.md` |
| Mass data extraction | `<ctx>/docs/architecture/modules/mde.md` |
| Classification, taxonomy, LLM prompts | `<ctx>/docs/architecture/modules/classification.md` |
| Soda data validation | `<ctx>/docs/architecture/modules/soda-validation.md` |
| Runtime facts, triggers, dependencies, conventions | `<ctx>/docs/architecture/00-system-map.md` |
| A design doc contradicts the code | `<ctx>/DISCREPANCIES.md` |
| Why a decision was made; what is unresolved | `<ctx>/OPEN-QUESTIONS.md` |

Prefer the module doc over exploratory reading, and `pattern-scout` over both.

## How to work here

Hard prohibitions live in `.claude/rules/00-guardrails.md`, which always loads. This section is the
positive guidance.

- **Follow the pattern already in the file you are editing.** Do not introduce a new one. Where the
  codebase is inconsistent, the relevant rule file says which side is canonical — or says it is
  parked, in which case stop and ask.
- **Ask instead of assuming.** A wrong assumption here propagates into every future story. The
  decisions already taken, with their reasons, are in `<ctx>/OPEN-QUESTIONS.md` Part 1.
- **UI-only acceptance criteria are out of scope.** Colour, spacing, layout, and scrollbars are
  frontend work — carry them forward in an explicit out-of-scope list rather than dropping them.
- **Take a design document's vocabulary, never its facts.** The supplied design docs are partly
  stale; `<ctx>/DISCREPANCIES.md` records 14 refuted claims. Verify against code.

## When compacting

Always preserve: the list of files modified so far; the acceptance criteria being implemented and
their triage classification; every unresolved question and blocked item; and the verification command
plus its last actual output. Never carry forward a summary that claims work was verified when the
test output is not in context.
