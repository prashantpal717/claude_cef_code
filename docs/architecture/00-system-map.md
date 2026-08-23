# System map — verified ground facts

Every claim here was verified against the repository at commit `05d92e21` (branch
`Dev_August_Claude`). Claims sourced from the supplied design docs are **not** recorded here;
see `DISCREPANCIES.md`.

## Repository shape

This is a **monorepo**, and the backend is a subdirectory of it — not the repo root.

| | Path |
|---|---|
| Git repo root | `C:\Users\prashant.kumar.pal\SuperChargedAnalytics` |
| Backend / Claude Code project root | `<repo>\Supercharged_Code\SCA.Functions` |
| Git host | Azure DevOps — `dev.azure.com/Ava-myRnD/SuperChargedAnalytics` |

404 tracked files repo-wide. Top-level split:

- `Supercharged_Code/SCA.Functions/` — **the backend.** Two Python Azure Function Apps, 41 `.py`
  files, ~15,900 lines. This is the only in-scope tree.
- `Supercharged_Code/SCA.WebClients/` — Angular ClientApp + ASP.NET host (`.csproj`). Out of scope.
- `Supercharged_Code/SCA.SharedLibrary/` — `.csproj`. Out of scope.
- `Supercharged_Scripts/` — Notebooks, Database scripts, GPT OpenAPI schemas. Out of scope except
  as contract evidence.
- `Supercharged_BE_Demo/` — untracked leftover scaffolding. Contains **zero** `.py` source files:
  only `.venv`, `.vscode`, `.idea`, `__pycache__`. Ignore it; never let a glob match it.

### Vendor directories will swamp a naive glob

`az_ai_search/venv/` exists in the working tree (git-ignored, so `git status` stays clean). A bare
`**/*.py` under the project root matches **7,664** files, of which **7,624 are vendored
site-packages**. The real source tree is **41 files**.

Any glob — in a rule's `paths:`, in `.docmap.json` `sources`, or in a subagent prompt — must either
enumerate real paths or exclude `venv/`, `.venv/`, `site-packages/`, and `__pycache__/`. The rule
files enumerate explicit paths for this reason.

## The two Function Apps

Both are Python, both use the **v2 programming model** (`func.FunctionApp()`, decorator-based
registration in `function_app.py`). There is no `function.json` anywhere. There is no Node.js app.

### `az_ai_search` — HTTP surface (2 layers)

`function_app.py:15` declares `app = func.FunctionApp()`. `host.json` sets `"routePrefix": ""`,
so there is **no `/api` prefix**; any `/<env>/data-analyzer` base path is imposed upstream
(App Gateway / APIM), not by this app.

**Layer 1 — 8 native Azure Functions HTTP routes** (`function_app.py:54-83`). This is the
GPT-facing surface reached via ChatGPT Actions:

| Route | Method | Line |
|---|---|---|
| `structure` | GET | `function_app.py:54` |
| `ddl` | POST | `function_app.py:58` |
| `talkToYourData` | POST | `function_app.py:62` |
| `talkToYourDataCSV` | POST | `function_app.py:66` |
| `talkToYourDataCSV64` | POST | `function_app.py:70` |
| `highlight_document` | POST | `function_app.py:74` |
| `multi_doc_index_search` | POST | `function_app.py:78` |
| `faceted_search` | POST | `function_app.py:82` |

Plus one timer: `@app.schedule(...)` at `function_app.py:87`, highlight-file cleanup, schedule from
`Config.sp_highlight_cleanup_sync_schedule`.

**Layer 2 — an embedded Flask app behind a wildcard route.** `function_app.py:104` registers
`@app.route(route="sca-api/{*route}", methods=["GET","POST"])`, which bridges into a real Flask
application declared at `endpoints/sca_api.py:15` (`app = Flask(__name__)`). `utils/auth.py:64`
injects the authenticated user email into the WSGI environ for the downstream Flask routes.

This is the **web-client-facing API** and it is entirely absent from the supplied design docs.
13 Flask routes (`endpoints/sca_api.py`):

| Route | Methods | Line |
|---|---|---|
| `/config` | GET | `sca_api.py:18` |
| `/GetIngestionStatus` | GET, POST | `sca_api.py:48` |
| `/GetStatusCount` | GET, POST | `sca_api.py:84` |
| `/TriggerIngestion` | POST | `sca_api.py:168` |
| `/DeleteFile` | POST | `sca_api.py:207` |
| `/GetSodaValidationResults` | POST | `sca_api.py:240` |
| `/GetSodaFailedSummary` | POST | `sca_api.py:288` |
| `/ApplyMetadata` | POST | `sca_api.py:347` |
| `/DownloadMetadataTemplate` | GET | `sca_api.py:434` |
| `/GetMetadataView` | GET, POST | `sca_api.py:458` |
| `/mde_run` | POST | `sca_api.py:479` |
| `/mde_list` | GET | `sca_api.py:490` |
| `/mde_delete` | POST | `sca_api.py:498` |

`utils/metadata_view.py` (144 lines) backs `/GetMetadataView`. **The Section 8 "Add Metadata View"
story therefore has a pre-existing backend implementation** — that endpoint and its module already
exist. Any story touching it is an extension, not a greenfield build.

### `data_ingestion` — no HTTP surface

`function_app.py:14` declares `app = func.FunctionApp()`. All triggers, no routes:

- **Timers (4):** ingestion SharePoint sync (`:16`, `Config.schedule_ingestion_sync`),
  classification sync (`:338`, `Config.schedule_classification_sync`), classification status sync
  (`:422`, `Config.schedule_classification_status_sync`).
- **Queue triggers (4):** ingestion queue (`:80`), file processing (`:123`), file-processing
  **poison** queue (`:215`), soda validation (`:270`). All bound to `AzureWebJobsStorage`.
- **Blob triggers (5):** MDE input (`:292`), taxonomy (`:357`), classification evaluation (`:379`),
  classification (`:401`).

Cron expressions are **not literals in code** — every schedule comes from `Config.*`, which reads
env vars. Resolve actual values from app settings, not from source.

The `AzureWebJobs.<FunctionName>.Disabled` keys in `local.settings.json` enumerate the deployed
trigger function names and are a reliable inventory of what exists.

## Runtime and tooling

| Fact | Value |
|---|---|
| `FUNCTIONS_WORKER_RUNTIME` | `python` (both apps) |
| Extension bundle | `[4.*, 5.0.0)` (both) |
| `functionTimeout` | `-1` (unbounded — implies Premium/Dedicated plan, not Consumption) |
| Dependency manager | `pip` + `requirements.txt` per app. No `pyproject.toml`, no lockfile. |
| Azure Functions Core Tools | `func` 4.6.0 installed |
| Python on PATH | 3.14.3 — **newer than any runtime Azure Functions supports.** See `OPEN-QUESTIONS.md`. |

### There are no backend tests

No `pytest`, no `conftest.py`, no test directory, no coverage config, and no test/lint/format
dependency in either `requirements.txt`. Every `*.spec.ts` in the repo belongs to the Angular
frontend. `pytest`, `ruff`, `flake8`, `black`, `mypy` are all absent from PATH.

**Consequence:** "run the tests" is not a verification strategy that exists here. Any change must
be verified by reading, by targeted manual execution, or by tests introduced alongside the change.

### There is no CI pipeline in this repo

The only YAML tracked repo-wide is `Supercharged_Scripts/GPTs/Discover_AI/OpenAPI_Schema_Discover_AI.yaml`
— a GPT Action schema, not a pipeline. No `azure-pipelines.yml`, no `.github/workflows/`. Any
SAST / OSS-scan / pen-test gate runs outside this repository.

### No pre-existing AI tooling configuration

No `.cursorrules`, no `AGENTS.md`, no `.github/copilot-instructions.md`, no prior `CLAUDE.md`.
Nothing was removed.

## Dependencies (from `requirements.txt`, verified)

Shared by both apps: `azure-functions`, `azure-identity`, `azure-keyvault-secrets`,
`azure-storage-blob`, `azure-storage-queue`, `azure-search-documents`,
`azure-ai-documentintelligence`, `cryptography`, `openai`, `psycopg2-binary`, `msgraph-sdk`,
`pandas`, `pyarrow`, `openpyxl`, `pypdf`, `requests`.

`az_ai_search` only: `Flask`, `PyJWT`, `pillow`.

`data_ingestion` only: `azure-ai-textanalytics`, `langchain`, `langchain-openai`,
`langchain-text-splitters`, `llama-index`, `llama-index-embeddings-azure-openai`, `tiktoken`,
`pydantic`, `pyyaml`, `soda-core-postgres`, `python-pptx`, `python-docx`, `xlrd`, `polars`,
`polars[excel]`, `scikit-learn`.

Notable: **`msal` is absent** (SharePoint auth is `msgraph-sdk`). **`PyMuPDF` is absent**
(PDF work is `pypdf` + `pillow`). Both LangChain **and** LlamaIndex are present — the chunking
question cannot be settled from the manifest alone.

## Repository etiquette (observed)

- **Branch naming:** `Dev_<Month>[_<Name|Feature>]` — e.g. `Dev_August`, `Dev_Aug_Prashant`,
  `Dev_Sept_Highlight`, `Dev_May_Soda_Validation`. Long-lived per-developer branches. Current
  branch: `Dev_August_Claude`.
- **PR target:** `main`. Merge commits read `Merged PR <id>: <Month> Release Updates`.
- **Commit messages:** there is **no** convention to follow. Author commits in history read
  `commiting changes`, `commit changes`, `updates`. Do not imitate these; do not invent a
  conventional-commits scheme either without asking.
- **PR mechanism:** Azure DevOps → `az repos pr create`. `az` is **not installed**; `gh` would not
  work here regardless.
