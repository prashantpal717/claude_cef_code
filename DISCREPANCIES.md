# Code vs. supplied documentation

Reconciliation of the supplied design-document summary against the code at commit `05d92e21`
(branch `Dev_August_Claude`). **The code is the source of truth.** Where they disagree, the code
wins and the conflict is recorded here.

Evidence paths are relative to `Supercharged_Code/SCA.Functions/` unless prefixed otherwise.

Verdicts: **REFUTED** (code contradicts the claim) · **CONFIRMED** · **PARTLY** (true with a
material qualification) · **UNVERIFIABLE** (not decidable from source — env-driven or enforced
outside this repo).

---

## Part A — the eight flagged contradictions, resolved

| # | Claim in supplied docs | What the code actually does | Evidence | Impact |
|---|---|---|---|---|
| A1 | **Runtime:** Function Apps (Python + Node.js) *vs* "the API is Python + Flask" | **Both, in one app.** `az_ai_search` is an Azure Functions v2 app that serves 8 native HTTP routes **and** bridges a wildcard route into a real embedded Flask app via `WsgiMiddleware`. `data_ingestion` is triggers only, no HTTP. Both Python. | `az_ai_search/function_app.py:15` (`func.FunctionApp()`), `:54-83` (native routes), `:104` (`sca-api/{*route}`), `:118-120` (WSGI wiring), `endpoints/sca_api.py:15` (`Flask(__name__)`), `data_ingestion/function_app.py:14` | **High.** The docs describe only the native layer, so half the HTTP surface is undocumented. Any session trusting the docs will not know the Flask layer exists. |
| A2 | **Models:** GPT-4o *vs* GPT-5o *vs* GPT-5.1 | **Not decidable from source.** No model identifier is a literal anywhere. All read from env: `GPT_MODEL`, `EMBEDDINGS_MODEL`, `EMBEDDINGS_MODEL_Name`, `AZURE_OPENAI_API_VERSION`. GPT-4o **REFUTED as a literal**. One in-code comment references GPT-5 token limits. | `az_ai_search/utils/common.py:307,308`, `data_ingestion/utils/common.py:307,309`, comment at `data_ingestion/utils/common.py:399` | **Medium.** Must be read from deployed app settings, never from code or docs. Record the env var name, never a guessed model. |
| A3 | **Chunking:** LlamaIndex semantic + recursive with a LangChain splitter *vs* LangChain alone *vs* a manual script on a jump host | **The first claim is correct**, as a primary/fallback pair. Primary: LlamaIndex `SemanticSplitterNodeParser`, breakpoint percentile 95 stepping down to 60 on retry. Fallback: LangChain `RecursiveCharacterTextSplitter` wrapped in LlamaIndex `LangchainNodeParser`, `chunk_size=2000` tokens, `chunk_overlap=250`. No manual script. | `data_ingestion/processes/ingestion_unstructured.py:337-378`, primary `:341-353`, fallback `:372` | **Low.** Docs were right; the other two claims are stale. |
| A4 | **Containers:** `1-raw-input` / `1-json-output` / `1-excel-input` *vs* `generic-input` / `generic-output` / `generic-excel-input` | **Neither.** No container name is a literal in Python — all env-driven. The local settings file reveals the actual convention is `<N>-<purpose>`, where `N` is an **environment discriminator**: `AZURE_CONTAINER_INPUT=2-raw-input`, `AZURE_CONTAINER_OUTPUT=2-json-output`, `INDEX_NAME=2-dev-index`, `MDE_*=2-mde-input`/`2-mde-output`. Only `DB_CONTAINER_INPUT=1-excel-input` matches the claim. | `az_ai_search/utils/common.py:341-344`; values in `az_ai_search/local.settings.json` (container/index names, not secrets) | **High**, and larger than a naming quibble — see B1. The `N-` prefix is how environment separation is actually achieved. |
| A5 | **PII mechanism:** Language Service blanks entities *vs* "the GPT itself" replaces them with `[Hidden]`/`[Blank]`/`XXX` | **Language Service.** `recognize_pii_entities` detects; matched spans for `{Person, USPhoneNumber, Email}` are overwritten with **equal-length spaces**. A regex fallback also handles phone/email. **No `[Hidden]`, `[Blank]`, or `XXX` literal exists anywhere in non-vendor code.** The GPT-inserts claim is **REFUTED**. | `data_ingestion/processes/ingestion_unstructured.py:120`, `:136-138`, `:155-157`, regex fallback `:160-161` | **Medium.** Only three entity categories are redacted — narrower than "PII redaction" implies. Anyone relying on the anonymisation guarantee should know its actual scope. |
| A6 | **PII ordering:** redaction before OCR and indexing *vs* applied to OCR output | **Applied to OCR output.** Runs after `poller.result()` returns, before chunking/embedding/indexing. "Before OCR" is **REFUTED** — it is not physically possible here, since redaction operates on extracted text. | `data_ingestion/processes/ingestion_unstructured.py:921-922` (OCR), tables `:961`, text `:990` | **Low-medium.** The raw un-redacted document persists in the input container; only downstream artefacts are redacted. |
| A7 | **Function count:** four function apps (`func01`–`func04`), one of them Node.js | **REFUTED. Two apps, both Python.** `FUNCTIONS_WORKER_RUNTIME=python` in both. No Node.js function app, no `func01`–`func04` naming anywhere in the repo. | `az_ai_search/`, `data_ingestion/`; `func01` returns zero matches repo-wide | **Medium.** Docs describe an architecture that no longer exists. |
| A8 | **`/ddl`** executes DDL, while GPT instructions forbid delete/drop/alter — where is that enforced server-side? | **Partly enforced, and defeatable.** `/ddl` runs raw `cursor.execute` + `commit`. Its only server-side guard is a substring test plus a regex list blocking `DROP`/`DELETE`/`UPDATE`/`ALTER`. **`TRUNCATE` and `GRANT` are absent from that list.** Critically, **no authorization distinguishes who may call `/ddl` from who may call `/talkToYourData`** — see B4. | `endpoints/ddl.py:86-90` (execute+commit), `:56` (substring test), `:6`, `:9-16` (regex list), `function_app.py:17,27,32` (auth without authz) | **Critical.** The prohibition is a client-side convention in GPT instructions with only partial server-side backing. |

---

## Part B — new discrepancies found

### B1 — Multi-tenant isolation is a deployment convention, not an application control `[CRITICAL]`

The docs claim per-client index and database isolation with cross-client access "explicitly
prohibited". **No application code enforces any client or tenant scoping.**

- `/GetMetadataView` has no tenant/client/environment predicate in either query, and
  `private.metadata` has no such column — `utils/metadata_view.py:32-38`,
  `data_ingestion/processes/metadata_processing.py:394`.
- No route inspects the caller's identity to scope a read. `user_details['Roles']` is populated at
  `function_app.py:32` and never read anywhere.
- Isolation is achieved by giving each environment differently **named** containers and indexes
  (`2-raw-input`, `2-dev-index`) supplied via app settings — see A4.

**Impact:** the isolation guarantee holds only so long as each client gets a separate deployment
with separate settings. There is no in-application defence if that assumption breaks, and no code
change is required to violate it. Any new endpoint inherits this exposure by default.

### B2 — The entire web-client API surface is undocumented `[HIGH]`

13 Flask routes exist that appear in no supplied document: `/config`, `/GetIngestionStatus`,
`/GetStatusCount`, `/TriggerIngestion`, `/DeleteFile`, `/GetSodaValidationResults`,
`/GetSodaFailedSummary`, `/ApplyMetadata`, `/DownloadMetadataTemplate`, `/GetMetadataView`,
`/mde_run`, `/mde_list`, `/mde_delete` — `endpoints/sca_api.py:18-498`.

Three whole subsystems reachable through them are likewise undocumented: MDE, classification /
taxonomy, and Soda validation (~5,000 lines).

**Impact:** the docs' HTTP table looks complete and is roughly half the surface. This is the single
most likely source of a wrong scoping decision on a future story.

### B3 — The metadata status vocabulary does not exist `[HIGH]`

Claimed: metadata status tracked as `IN_PROGRESS | COMPLETED | FAILED | SKIPPED`, surfaced in a
`Stats_msg` column of `Ingestion-Status.xlsx`.

**REFUTED on every element.** There is no metadata status at all — `data_ingestion/utils/db_manager.py:713`
comments "metadata — no status update needed". `Stats_msg` returns **zero matches repo-wide**. No
file named `Ingestion-Status.xlsx` exists. The only metadata state is `"Applied"` / `"Not Added"`,
**derived at read time** from whether any attribute is non-null — `utils/metadata_view.py:55-56,77-79`.

The four claimed values are the unrelated **file-ingestion** `Status` enum, which actually has eight
members: `Success, Failed, In Progress, Pending, Completed, Partially Succeeded, Skipped, Delete`
— `data_ingestion/utils/db_manager.py:13-21`. Note `STARTED`, also claimed, does not exist.

**Impact:** high for any metadata story. A session trusting this would build a status column that
has no backing store.

### B4 — Authorization does not exist `[CRITICAL]`

Docs claim OAuth 2.0 + Azure AD + MFA and per-client isolation, implying an access-control model.

Authentication is real and sound: signature (JWKS, RS256, `kid`-matched), issuer, and audience are
all verified and mandatory, and every failure path fails closed — `utils/auth.py:29-60`, `:96-99`,
`function_app.py:39-51`. **There is no auth bypass.**

But **authorization is absent**. `function_app.py:27` checks only that a `roles` claim *exists*;
its value is never compared to anything. Any token valid for the audience reaches every endpoint,
including `/ddl`, `/DeleteFile`, `/mde_delete`, and `/ApplyMetadata` (which deletes and recreates
the search index — `data_ingestion/processes/metadata_processing.py:461-467`).

Two further gaps: `require` is empty, so **a token with no `exp` claim is accepted**; and `get_jwk`
is `@functools.cache`d with no expiry, so **signing-key rotation is never picked up** —
`utils/auth.py:39`.

### B5 — SELECT-only enforcement is regex-based and bypassable `[CRITICAL]`

Claimed: `/talkToYourData*` are "SELECT only; returns 403 otherwise".

The gate is three checks — length ≤ 5000, `.strip().upper().startswith("SELECT")`, and a 17-pattern
regex denylist — `utils/common.py:651-672`, denylist `:536-556`. There is no SQL parser in the repo.

`INSERT`, `CREATE`, `ALTER`, `GRANT`, `TRUNCATE`, `COPY`, `INTO`, `;`, and `/* */` are **all absent
from the denylist**, and no semicolon check exists. `cursor.execute(query)` is called with no
parameters, so psycopg2 uses the simple-query protocol and PostgreSQL executes every statement in
the string — `data_ingestion/utils/db_manager.py:95`.

Consequently `SELECT 1; CREATE TABLE …; COMMIT` passes validation and executes in full; the
trailing `COMMIT` defeats the implicit rollback. Two regex defects compound it: `\b--\s*` requires a
word character before the `-`, so `SELECT 1 -- x` (with a space) is **not** caught; and `\bDROP\s+`
requires whitespace, so `DROP/**/TABLE` evades it. A stricter validator exists at
`az_ai_search/utils/db_manager.py:82` with **zero callers**.

**Impact:** a write path through a nominally read-only endpoint. Verified by direct reading, not
inferred.

### B6 — OData `refine` validates field names only `[HIGH]`

Claimed: "Backend validates fields and operators and rejects invalid combinations with a clear
message." Also claimed: field types drive allowed operators (strings `eq`/`ne`; numerics all six;
booleans `eq`/`ne`).

**Fields: CONFIRMED.** `validate_filters` masks quoted literals, tokenizes bare words, and rejects
any word that is neither a schema field nor an OData keyword — `utils/common.py:613-649`.

**Operators and types: REFUTED.** `and/or/not/eq/ne/gt/ge/lt/le/true/false` are blanket-allowed as a
flat keyword set for **any** field regardless of type — `:635-636`. Filter structure is not
validated and **no value is ever escaped**; the string is concatenated into `search(filter=...)`
verbatim — `endpoints/index_search_multi_doc.py:87,99`, `endpoints/index_search_faceted.py:81,85`.

A caller can therefore append boolean logic such as `or true` that passes validation. Type-driven
operator restriction is Azure AI Search **platform** behaviour, not application behaviour.

**Impact:** if the frontend uses `refine` for per-user document scoping, that scoping is
client-widenable. Any new metadata-filter surface inherits this.

### B7 — The audit trail guarantee is hollow `[HIGH]`

Claimed: PostgreSQL audit trail for every query and response.

`audit_trail` is a real write target, but: **no `CREATE TABLE` for it exists anywhere in the repo**,
so on a fresh database every insert fails into a `logging.warning` while queries succeed normally —
`az_ai_search/utils/db_manager.py:288`. It covers only the 4 SQL endpoints, **not** every query —
`get_data_from_db` (`:115`), the path behind every dashboard query, logs nothing. Responses are not
stored. An empty-query 400 is skipped by an `if query:` guard —
`endpoints/talk_to_your_data.py:65`.

Separately, `private.llm_audit_logs` **does** persist full prompts and responses —
`data_ingestion/utils/common.py:483-496` — which is the opposite failure mode: an audit store
holding sensitive payloads.

### B8 — "Managed Identity for Azure AI Search only" `[MEDIUM]`

**PARTLY REFUTED.** `DefaultAzureCredential` appears **nowhere**. `MANAGED_IDENTITY_CLIENT_ID` is
empty in both settings files. Key Vault is genuinely used via `SecretClient` —
`az_ai_search/utils/common.py:374`, `data_ingestion/utils/common.py:425` — and `get_secret`
re-raises rather than falling back to plaintext, which is correct.

However `get_azure_credential` falls back to `ClientSecretCredential` built from a **plaintext
`AZURE_CLIENT_SECRET`**, and silently returns `None` if that is absent —
`az_ai_search/utils/common.py:360-367`. That variable is populated in the git-tracked
`local.settings.json` (see `OPEN-QUESTIONS.md` Q1), so a committed secret has a live consumer.

Secrets are cached in class-level globals (`_key_vault_cache`) and the DB password in module
globals — `az_ai_search/utils/db_manager.py:6-7`.

### B9 — Env var and schedule names are wrong in the docs `[MEDIUM]`

| Claimed name | Reality |
|---|---|
| `CLIENT_ID` | **REFUTED** — no such variable. Actual: `AUTH_CLIENT_ID`, `AZURE_CLIENT_ID`. |
| `CONN_STR` | **REFUTED** — no such variable. Actual: `DB_CONNECTION`, `DB_CONNECTION_SUPER` (which hold Key Vault secret *names*). |
| `TENANT_ID` | **REFUTED** — actual: `AUTH_TENANT_ID`, `AZURE_TENANT_ID`. |
| `SHAREPOINT_CLIENT_ID` | **REFUTED** — actual casing is `SHAREPOINT_ClientId`, and it holds a Key Vault secret name, not the ID. |
| `SHAREPOINT_URL` | **CONFIRMED.** |
| `SHAREPOINT_SYNC_SCHEDULE = 0 */30 * * * *` | **REFUTED** — code reads `Schedule_Ingestion_Sync`. |
| `Status_Timer = 0 */5 * * * *` | **REFUTED** — no such setting and no such function in either app. |
| `IS_PII_TEXT_REDACTION` | **CONFIRMED** — but see B11, it cannot be switched off by setting it to `"false"`. |

No cron expression is a literal in code; every schedule comes from `Config.*`. Actual schedule
settings: `Schedule_Ingestion_Sync`, `Schedule_Ingestion_Queue`, `Schedule_Classification_Sync`,
`Schedule_Classification_Status_Sync`, `Cleanup_Timer`.

### B10 — Claimed dependencies that are not used `[LOW]`

- **`msal`: REFUTED as a backend dependency.** Absent from both `requirements.txt`. SharePoint auth
  is `msgraph-sdk` + `ClientSecretCredential`. MSAL *is* used — but in the **Angular frontend**
  (`SCA.WebClients/ClientApp/`), which is a different tier.
- **`PyMuPDF`: REFUTED.** Absent; neither `PyMuPDF` nor `fitz` appears repo-wide. PDF work uses
  `pypdf` + `pillow`.
- `azure-functions`, `azure-storage-blob`, `requests`: **CONFIRMED.**

### B11 — Feature flags cannot be switched off `[MEDIUM — defect]`

`IS_PII_TEXT_REDACTION` and `DB_IS_CREATE_TABLE` are read as `bool(os.getenv(...))` —
`data_ingestion/utils/common.py:345-346`. Any non-empty string is truthy, so setting either to
`"false"` **enables** it. For PII this fails safe; for `DB_IS_CREATE_TABLE` it does not.

### B12 — Four custom GPTs, not three `[LOW]`

Docs claim three ChatGPT Enterprise custom GPTs. Four exist:
`Supercharged_Scripts/GPTs/{Data_Analyzer, Discover_AI, Insight_Bridge, Table_Wiz}`, plus
`GPT_Template.json`.

### B13 — The retrieval path has no LLM hop `[MEDIUM]`

Claimed retrieval flow ends "→ semantic reranker → context to LLM". The backend **returns search
results as JSON to the caller** and stops — `endpoints/index_search_multi_doc.py:147-158`. The
generation step happens in the ChatGPT Action, outside this repo. The only
`chat.completions.create` repo-wide is an **ingestion-time** wrapper —
`data_ingestion/utils/common.py:451`.

Two further qualifications on that flow:
- **Hybrid search is caller-controlled**, defaulting to pure vector — `use_hybrid_query` from the
  request body, `endpoints/index_search_multi_doc.py:21,81`.
- The **semantic reranker is real but best-effort**: built on the index with literal semantic config
  `"my-semantic-config"` (`utils/common.py:303`,
  `data_ingestion/processes/ingestion_unstructured.py:262-274`), yet **silently dropped on any
  error** (`:121-142`) and **absent from the faceted endpoint** entirely.

### B14 — Only JSONL is written, never plain JSON `[LOW]`

Docs say "JSON/JSONL". The intermediate artefact is JSONL exclusively, appended to blob —
`data_ingestion/processes/ingestion_unstructured.py:1000`, implementation `:683`.

### B15 — Search request shapes are wrong, in a reassuring direction `[LOW]`

Claimed `multi_doc_index_search` = `{index_name, query, k_nearest_neighbors, use_hybrid_query,
refine}` and `faceted_search` = `{index_name, query, facets[], refine}`.

**`index_name` is not read from the request body** in either endpoint. It is resolved server-side
from `Config.unstructured_index` at module scope — `endpoints/index_search_multi_doc.py:10`,
`endpoints/index_search_faceted.py:6`, `utils/common.py:342`.

**Impact:** the P0 "caller-controlled index name" concern **does not apply**. Note that
`faceted_search:24-29` still *tells* the caller to provide `index_name` in the body while ignoring
it. `highlight_document`'s claimed shape and the SQL endpoints' `{query}` are **CONFIRMED**.

### B16 — A mismatched environment prefix in the local configuration `[LOW — observation]`

Every container and index in `az_ai_search/local.settings.json` carries the `2-` environment prefix
except `DB_CONTAINER_INPUT`, which is `1-excel-input`. If the prefix is an environment
discriminator (A4, B1), the structured-data path in this configuration reads from a different
environment's container. May be intentional; worth confirming.

---

## Part C — claims not decidable from this repository

Recorded so nobody mistakes silence for refutation.

| Claim | Why undecidable |
|---|---|
| Base path `https://<host>/<env>/data-analyzer` | `host.json:5` sets `routePrefix: ""`, so the app imposes no prefix. The string does appear in the four GPT OpenAPI schemas and the frontend config (`SCA.WebClients/ClientApp/src/environments/environment.ts`, `appsettings.Development.json`), confirming it is real but **imposed by the gateway/APIM**, not the backend. |
| ESO OAuth 2.0 + Azure AD + MFA at the edge | Edge behaviour. The app validates a bearer token; it cannot observe MFA or gateway policy. |
| APIM rate limiting, payload validation, header sanitisation | Not in this repo. Note the app itself has **no request-size cap and no rate limiting**, so these are single points of failure rather than defence in depth. |
| TLS 1.2 everywhere; AES-256 at rest | Platform/infrastructure configuration. |
| Azure PostgreSQL specifically | PostgreSQL is confirmed (`psycopg2`); the "Azure" part is not visible — the host arrives from Key Vault. |
| SAST / OSS / API pen-test gates before promotion | **No pipeline definition exists in this repo.** The only tracked YAML is a GPT Action schema. Any gate runs outside this repository. |
| Actual model deployments, container names, index names, cron schedules in each environment | All env-driven. Must be read from deployed app settings. |
| One Azure resource group per client (`sca-client-<name>`) | Infrastructure. See B1 — nothing in code depends on or enforces it. |

---

## Part D — what the docs omit entirely

Not contradictions, but the larger gap. Each of these is real, in production, and undocumented:

1. **The Flask web-client API** — 13 routes (B2).
2. **MDE** (mass data extraction) — ~1,560 lines across two files, 3 routes, 1 blob trigger.
3. **Classification / taxonomy** — ~2,250 lines, 5 triggers, 25 LLM prompts.
4. **Soda data validation** — ~1,270 lines, 1 queue trigger, 2 routes.
5. **Content Issues** — an `ISSUE_STATE_MAP` (`utils/common.py:561`) and issue state
   `Active`/`Dismissed` handling that no document mentions.
6. **The absence of tests and CI** — no supplied document acknowledges that there is no backend test
   suite and no pipeline in this repo.
7. **The absence of pagination** — no list endpoint paginates; `total_records` is a payload length.

---

## Summary tally

| Verdict | Count |
|---|---|
| REFUTED | 14 |
| PARTLY (true with material qualification) | 6 |
| CONFIRMED | 8 |
| UNVERIFIABLE from code | 9 |

Of the eight contradictions the brief flagged, **all eight are now resolved**: A1 both-and-precise,
A2 undecidable-by-design, A3 first claim correct, A4 neither claim correct, A5 and A6 resolved
against the newer claim, A7 refuted, A8 resolved as partial-and-defeatable.

The most consequential findings are **not** among the eight. They are B4 (no authorization),
B5 (bypassable SELECT-only), and B1 (isolation is a deployment convention with no code enforcement).
