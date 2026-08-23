# External dependencies

Every service and library this backend depends on, how it is configured, and what happens when it
fails. Verified at `05d92e21`.

**The single most important fact on this page: no external call in this codebase has an explicit
timeout, and only some have retries.** A hung dependency hangs the function, and `host.json` sets
`functionTimeout: "-1"`.

---

## Azure services

| Service | Used for | Configured by (env var **names**) | Timeout | Retry |
|---|---|---|---|---|
| **Azure OpenAI** | Query + document embeddings; chat completions during ingestion, classification, MDE, Soda | `AZURE_OPENAI_ENDPOINT`, `AZURE_OPENAI_API_VERSION`, `EMBEDDINGS_MODEL`, `EMBEDDINGS_MODEL_Name`, `GPT_MODEL` | none | some paths only — **Soda has none** |
| **Azure AI Search** | Vector + hybrid retrieval, faceting, taxonomy lookup | `AZURE_SEARCH_SERVICE_ENDPOINT`, `INDEX_NAME`, `TAXONOMY_INDEX_NAME`, `TAXONOMY_SEARCH_TOP_K` | none | degrade ladder on search only |
| **Azure Document Intelligence** | OCR, `prebuilt-layout` | `AZURE_FORM_RECOGNIZER_ENDPOINT` | none | **none** |
| **Azure AI Language** | PII entity detection | `AZURE_TEXT_ANALYTICS_ENDPOINT`, `IS_PII_TEXT_REDACTION` | none | none |
| **Azure Blob Storage** | Raw input, JSONL output, MDE, taxonomy, classification | `AzureWebJobsStorage`, the `*_CONTAINER_*` family | none | SDK default only |
| **Azure Storage Queues** | Pipeline orchestration | `FILE_PROCESSING_QUEUE_NAME` (+ `-poison`), `SODA_VALIDATION_QUEUE_NAME`, `Schedule_Ingestion_Queue` | n/a | `maxDequeueCount: 1` (`data_ingestion/host.json`) |
| **Azure Key Vault** | Secret retrieval at runtime | `KEY_VAULT_URL` | none | none |
| **Microsoft Graph** | SharePoint file discovery, download, upload | `SHAREPOINT_URL`, `SHAREPOINT_SITE_PATH`, `SHAREPOINT_FOLDER_PATH`, `SHAREPOINT_ClientId`, `SHAREPOINT_ClientSecret`, `SHAREPOINT_TenantId` | none | none |
| **Azure AD (JWKS)** | Token signing keys | `AUTH_CLIENT_ID`, `AUTH_TENANT_ID` | none | none; key cached forever |
| **PostgreSQL** | All persistence | `DB_CONNECTION`, `DB_CONNECTION_SUPER` (Key Vault secret names) | **no `connect_timeout`** | none; no pooling |

### Notes that matter

- **`maxDequeueCount: 1`** means a failed queue message goes straight to the poison queue with no
  retry. Combined with both `process_*_file` entry points swallowing top-level exceptions, the poison
  path in practice never fires — failures are absorbed instead.
- **The JWKS key is cached with `@functools.cache` and never expires**, so signing-key rotation is
  not picked up until the worker restarts.
- **`DB_CONNECTION` vs `DB_CONNECTION_SUPER`** is a privilege separation. Both `/ddl` and
  `/talkToYourData` run under the same non-elevated role, so `/ddl` is not privileged at the database
  level either — its only restriction is the regex denylist.
- Secrets are cached in class-level globals (`_key_vault_cache`) and the DB password in module
  globals.

## Credential model

Key Vault via `SecretClient` (`az_ai_search/utils/common.py:374`,
`data_ingestion/utils/common.py:425`). Several settings hold Key Vault **secret names**, not values:
`DB_CONNECTION`, `DB_CONNECTION_SUPER`, `SHAREPOINT_*`, `AUTH_*`.

`get_secret` re-raises rather than falling back to plaintext — correct, and worth preserving.

**However:** `get_azure_credential` (`az_ai_search/utils/common.py:360-367`) falls back to
`ClientSecretCredential` built from a plaintext `AZURE_CLIENT_SECRET`, and silently returns `None`
if that is absent. `DefaultAzureCredential` appears **nowhere**, and `MANAGED_IDENTITY_CLIENT_ID` is
empty in both settings files — so the documented "Managed Identity for Azure AI Search" is not what
the code does. See `DISCREPANCIES.md` B8, and `OPEN-QUESTIONS.md` Q1 for the committed-secret issue
this connects to.

## Subprocess dependency

**LibreOffice** converts `.doc`, `.docx`, and `.pptx` to PDF before OCR
(`data_ingestion/utils/libreoffice.py`). It runs `apt-get install -y libreoffice` **at invocation
time** (`:43-44`) — a runtime package install inside a Function App, which is slow, network-dependent,
and unusual.

The conversion call passes a user-derived filename into `subprocess.run` **argv** (no `shell=True`
anywhere in the repo), so this is an argument-injection surface rather than a command-injection one.

## Python packages

Both apps: `azure-functions`, `azure-identity`, `azure-keyvault-secrets`, `azure-storage-blob`,
`azure-storage-queue`, `azure-search-documents`, `azure-ai-documentintelligence`, `cryptography`,
`openai`, `psycopg2-binary`, `msgraph-sdk`, `pandas`, `pyarrow`, `openpyxl`, `pypdf`, `requests`.

`az_ai_search` only: `Flask`, `PyJWT`, `pillow`.

`data_ingestion` only: `azure-ai-textanalytics`, `langchain`, `langchain-openai`,
`langchain-text-splitters`, `llama-index`, `llama-index-embeddings-azure-openai`, `tiktoken`,
`pydantic`, `pyyaml`, `soda-core-postgres`, `python-pptx`, `python-docx`, `xlrd`, `polars`,
`polars[excel]`, `scikit-learn`.

**Not present, despite being named in design documents:** `msal` (SharePoint auth is `msgraph-sdk` +
`ClientSecretCredential`; MSAL is used by the *Angular frontend*, a different tier) and `PyMuPDF`
(PDF work uses `pypdf` + `pillow`).

**Neither app pins a version.** There is no lockfile, so a rebuild can pick up new majors silently.
**Do not "fix" this** — `requirements.txt` is out of bounds for story work (guardrails).

## Upstream contracts this backend must honour

Not implemented here, but binding:

- **APIM / App Gateway** impose the `/<env>/data-analyzer` base path. `host.json` sets
  `routePrefix: ""`, so the app contributes no prefix. Changing a route name changes the Action
  contract for four custom GPTs.
- **Four GPT OpenAPI schemas** in `Supercharged_Scripts/GPTs/{Data_Analyzer, Discover_AI,
  Insight_Bridge, Table_Wiz}` declare the request and response shapes callers expect. A response
  shape change on a native route is a breaking change to those schemas.
- **The Angular client** consumes the 13 Flask routes. Its route base is configured in
  `SCA.WebClients/ClientApp/src/environments/environment.ts`.
- **APIM is the only rate limiter and payload-size cap.** The application enforces neither, so an
  endpoint that accepts an unbounded input has no application-level defence.
