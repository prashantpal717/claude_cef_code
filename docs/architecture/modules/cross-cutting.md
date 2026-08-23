# Cross-Cutting Concerns — SCA.Functions

Two independent Function Apps: `az_ai_search/` (HTTP API) and `data_ingestion/` (triggers only). `Supercharged_BE_Demo/` excluded. Paths relative to `SCA.Functions/`; shorthand `az:` = `az_ai_search/utils/common.py`, `di:` = `data_ingestion/utils/common.py`. No secret values recorded anywhere in this document.

## A. Configuration

Two separate `Config` classes, no shared module: `az:282` and `di:285`. Both are plain classes whose attributes are `os.getenv(...)` calls in the **class body** — evaluated once at **import time**, never re-read. No pydantic/dotenv, no schema validation, no startup check. Trigger bindings consume `Config` at import time (`az_ai_search/function_app.py:87`; `data_ingestion/function_app.py:16,80,123,215,270,292,338,357,379,401,422`), so a missing schedule/queue name breaks function registration rather than a request.

### Env var names read from Python (names only)

**Both apps:** `MANAGED_IDENTITY_CLIENT_ID` (`az:289`/`di:288`); `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `AZURE_TENANT_ID` (`az:290-292`/`di:289-291`); `KEY_VAULT_URL` (`az:295`/`di:294`); `AZURE_FORM_RECOGNIZER_ENDPOINT` (`az:299`/`di:298`); `AZURE_SEARCH_SERVICE_ENDPOINT` (`az:302`/`di:301`); `AZURE_OPENAI_ENDPOINT`, `AZURE_OPENAI_API_VERSION` (`az:306,307`/`di:305,306`); `EMBEDDINGS_MODEL` (`az:308`/`di:308`); `DB_CONNECTION`, `DB_CONNECTION_SUPER` (`az:311,312`/`di:315,316`); `SHAREPOINT_TenantId`, `SHAREPOINT_ClientId`, `SHAREPOINT_ClientSecret` (`az:318-320`/`di:323-325`); `SHAREPOINT_URL`, `SHAREPOINT_SITE_PATH`, `SHAREPOINT_FOLDER_PATH` (`az:321-323`/`di:326-328`); `MDE_AZURE_CONTAINER_INPUT`, `MDE_AZURE_CONTAINER_OUTPUT` (`az:335,336` defaulted / `di:349,350` no default); `DB_CONTAINER_INPUT`, `AZURE_CONTAINER_INPUT`, `AZURE_CONTAINER_OUTPUT`, `INDEX_NAME` (`az:339-342`/`di:341-344`); `Schedule_Ingestion_Queue` (`az:345`/`di:378`); `FILE_PROCESSING_QUEUE_NAME` (default `file-processing-queue`, `az:348`/`di:381`).

**az_ai_search only:** `AUTH_TENANT_ID`, `AUTH_CLIENT_ID` (`az:284,285`); `Cleanup_Timer` (`az:330`).

**data_ingestion only:** `GPT_MODEL`, `EMBEDDINGS_MODEL_Name` (`di:307,309`); `AZURE_TEXT_ANALYTICS_ENDPOINT` (`di:312`); `Schedule_Ingestion_Sync` (`di:340`); `DB_IS_CREATE_TABLE`, `IS_PII_TEXT_REDACTION` (`di:345,346`); `Schedule_Classification_Sync`, `Schedule_Classification_Status_Sync` (`di:357,358`); `CLASSIFICATION_CONTAINER_INPUT`/`_OUTPUT`, `CLASSIFICATION_BATCH_SIZE` (`di:359-361`); `TAXONOMY_INDEX_NAME`, `TAXONOMY_SEARCH_TOP_K`, `TAXONOMY_CONTAINER_INPUT`/`_OUTPUT` (`di:365-368`); `CLASSIFICATION_EVALUATION_CONTAINER_INPUT`/`_OUTPUT` (`di:373,374`); `SODA_VALIDATION_QUEUE_NAME` (`di:379`); `MAX_PARALLEL_FILES` (default `3`, `di:382`); `STRUCTURED_CHUNK_SIZE` (default `50000`, `data_ingestion/processes/ingestion_structured.py:12`). `AzureWebJobsStorage` appears only as a binding `connection=` string, never via `os.getenv`.

### Missing-env-var behaviour (mixed; several silent hazards)

- **Silent `None`** for the majority — no guard; failure surfaces later as an opaque SDK error.
- **Silent literal `"None"` in derived paths** — f-strings over possibly-`None` vars yield `"None/Data-Input"`: `az:325-329`, `di:329-337,355`.
- **Hard failure at import** (`TypeError: int(None)`, whole app fails to load): `di:361` (`CLASSIFICATION_BATCH_SIZE`), `di:366` (`TAXONOMY_SEARCH_TOP_K`).
- **Truthiness hazard**: `bool(os.getenv(...))` at `di:345,346` — any non-empty string is `True`, so `DB_IS_CREATE_TABLE="false"` *enables* the flag.
- Explicit defaults exist only at `az:335,336,348` and `di:381,382`. The only guarded group is SharePoint, which raises `RuntimeError` (`az:428-434`, `di:589-595`).

### Drift between the two Config implementations

`AUTH_*` and `Cleanup_Timer` exist only in az_ai_search; MDE containers are defaulted there but not in data_ingestion; `STRUCTURED_EXTENSIONS`/`UNSTRUCTURED_EXTENSIONS` are duplicated with different ordering (`az:351,352` vs `di:394,395`); `SEMANTIC_CONFIG` duplicated (`az:303`/`di:302`); `CustomException.__str__` differs (`az:510` prefixes `"CustomException: "`, `di:703` does not); `SharePointGraphClient` is a ~270-line verbatim copy in both files. `Config.call_llm` + LLM audit logging exist only in data_ingestion (`di:445,471`); AI Search client factories exist only in data_ingestion (`di:643,655`).

## B. Secret retrieval

- Key Vault **is** used at runtime: `azure.keyvault.secrets.SecretClient`, constructed per cache-miss inside `Config.get_secret` (`az:374`, `di:425`).
- **Secrets cached in a class-level global dict** `_key_vault_cache` (`az:296`, `di:295`) for the process lifetime — no TTL, no invalidation. Also in **module-level globals**: DB user/password/host unpacked at import in `az_ai_search/utils/db_manager.py:6-7` and `data_ingestion/utils/db_manager.py:10-11`; KV-resolved `client_id, tenant_id` at `az_ai_search/utils/auth.py:7`.
- Env vars holding **KV secret names**, not values: `AUTH_CLIENT_ID`, `AUTH_TENANT_ID`, `DB_CONNECTION`, `DB_CONNECTION_SUPER`, `SHAREPOINT_ClientId`, `SHAREPOINT_ClientSecret`, `SHAREPOINT_TenantId`. Hardcoded KV secret names: `AZURE-OPENAI-API-KEY` (`az:389`/`di:440`), `AZURE-FORM-RECOGNIZER-KEY` (`az:397`/`di:558`), `AZURE-TEXT-ANALYTICS-KEY` (`di:672`), `Storage-Connection` (`az:418`/`di:579`).
- `DefaultAzureCredential` is **not used anywhere**. `Config.get_azure_credential` (`az:360`, `di:411`) returns `ManagedIdentityCredential` when `MANAGED_IDENTITY_CLIENT_ID` is set, **else falls back to `ClientSecretCredential` built from plaintext env vars** `AZURE_TENANT_ID`/`AZURE_CLIENT_ID`/`AZURE_CLIENT_SECRET` (`az:365-366`, `di:416-417`); if neither is configured it silently returns `None`.
- Services using that credential: **Key Vault** (`az:374`, `di:425`) and **Azure AI Search** (`di:650,662`; `az_ai_search/endpoints/index_search_multi_doc.py:39,46`, `endpoints/index_search_faceted.py:35,40`). Every other service uses a KV-sourced key or connection string.
- **Plaintext fallback when Key Vault is unavailable: none.** `get_secret` logs the secret *name* and re-raises (`az:381-383`, `di:432-434`). The only plaintext credential path is the `AZURE_CLIENT_SECRET` branch above — a credential-acquisition fallback, not a KV-outage fallback. **Report only.**

## C. Auth / authz  ← most important section

All auth lives in `az_ai_search/utils/auth.py`; `data_ingestion` has **no auth layer at all** (no HTTP routes). `validate_jwt` (`auth.py:54-60`) calls `jwt.decode(token, public_key, verify=True, algorithms=['RS256'], audience=[f"api://{client_id}"], issuer=f"https://sts.windows.net/{tenant_id}/")`. Library: **PyJWT** (`az_ai_search/requirements.txt:22`; installed 2.12.1). The signing key comes from **JWKS**, fetched live from `https://login.microsoftonline.com/{tenant_id}/discovery/v2.0/keys` (`auth.py:41`), matched by `kid` (`auth.py:29-47`) and converted to PEM (`auth.py:20-26`) — not statically configured.

| Check | Present? | Evidence |
|---|---|---|
| Signature | **Yes** | `auth.py:57,58` — real public key + `algorithms=['RS256']`; PyJWT default `verify_signature=True`. The `verify=True` kwarg is a deprecated **no-op** in PyJWT 2.x, not what enables it. |
| Issuer | **Yes** | `auth.py:56,59` — v1.0 `sts.windows.net` issuer; mandatory (a missing `iss` raises) |
| Audience | **Yes** | `auth.py:55,58` — `api://{client_id}`; mandatory (a missing `aud` raises) |
| Expiry | **Partial** | `verify_exp` defaults True, but `require` is empty and `exp` is only checked *if present* → **a token with no `exp` claim is accepted**. `auth.py:58-59` passes no `options`/`require`. |

**Absent:** no `require=["exp",...]`; no `azp`/`appid` check; no `tid` check beyond the issuer string; no leeway/clock-skew setting; no key-rotation handling — `get_jwk` is `@functools.cache`d (`auth.py:39`) and never expires for the process lifetime.

**Wiring.** `auth_validation()` (`auth.py:71-85`) decorates every `sca_api.py` route (`:19,49,85,...`) but performs **no validation** — it only reads the `X-User-Email` header into `kwargs['User']`. The real gate is `authenticate_request` (`az_ai_search/function_app.py:17-41`), called by `handle_request` (`:44`) for the native routes and directly at `:109` for the Flask route. Identity reaches Flask by **WSGI environ injection**: `wsgi_with_user` (`auth.py:63-68`) sets `environ['HTTP_X_USER_EMAIL']`, wrapped around the app at `function_app.py:118-120`. Because the wrapper runs *after* `WsgiMiddleware` builds the environ, it **overwrites** any client-supplied `X-User-Email`, so header spoofing is blocked on this path. Latent risk: the Flask layer trusts that header unconditionally, so any future mount that bypasses `function_app.py` would be unauthenticated.

**Bypass: none found.** No debug flag, local-dev short-circuit, or auth-disabling env var (searched `SKIP_AUTH`/`DISABLE_AUTH`/`AUTH_ENABLED`/`LOCAL_DEV`/`bypass`/`verify_signature` — no hits). Every failure path fails **closed**: `auth.py:96-99` returns `(False, {})` on any exception; `function_app.py:39-41` catches and returns `None`; `None` → HTTP 401 at `:47-51` and `:112-116`.

**Authorization: effectively none.** `function_app.py:27` checks only that a `roles` claim *exists*; `:29` requires `upn`. No role value is ever compared against anything — `user_details['Roles']` (`:32`) is read nowhere in the codebase, and the Flask path receives only `Email` (`:119`). **Any valid token carrying any non-empty `roles` claim plus a `upn` grants full access to every endpoint.**

## D. Logging

Stdlib `logging` used directly; no `basicConfig`/`dictConfig`/OpenTelemetry — the Functions host owns the sinks. The only setup mutes third-party loggers to WARNING: `az_ai_search/function_app.py:7-12`, `data_ingestion/function_app.py:6-11` (`azure`, `httpx`, `openai`). Conventional call shape is `logging.<level>(f"<Feature> [<phase>]: <message>")`. Levels used: `debug`, `info`, `warning`, `error` (no `critical`); `logging.exception` appears once, at `az_ai_search/utils/db_manager.py:133`.

Stack traces are logged at **DEBUG only**, so normally suppressed: `az_ai_search/function_app.py:101`; `data_ingestion/function_app.py:77,120,157,212,243,268,287,334,353,375,397,419,436`; also `data_ingestion/utils/db_manager.py:553`, `utils/status_tracker.py:85`, `processes/ingestion_unstructured.py:1183` (and once at ERROR, `:1149`).

Sensitive-data findings (**report only**):

- **Full SQL + bound params logged**: `az_ai_search/endpoints/sca_api.py:60` (DEBUG).
- **Full SQL persisted** to `private.audit_trail` as `operation`, alongside the caller's e-mail: `az_ai_search/utils/db_manager.py:148,154-161`; `data_ingestion/utils/db_manager.py:255-272`.
- **Full LLM prompt and response persisted** to `private.llm_audit_logs`: `di:475-477,483-496`.
- **User question / row data echoed to logs**: `data_ingestion/processes/MDE.py:326,439,513`; `processes/classification.py:326`; `processes/classification_taxonomy.py:103`.
- **File names (PII-adjacent) logged pervasively**: `data_ingestion/function_app.py:162,208,299,303,363,368,385,390,407,412`; `az_ai_search/endpoints/highlight_file.py:52`.
- **No secret values logged.** `get_secret` logs only the secret *name* (`az:382`, `di:433`); `auth.py:91,97-98` log failure text, not the token.

## E. Error handling

Two boundaries, three envelope shapes.

1. **Native Functions HTTP** (`az_ai_search/function_app.py:54-84`) — per-endpoint `try/except` returning `func.HttpResponse` with a **plain-text body**: `endpoints/index_search_faceted.py:44-48,88-93,116-121,122-127`; `endpoints/talk_to_your_data.py:18,26,32,42,61`. Codes 400/403/500.
2. **Flask** (`endpoints/sca_api.py`) — every route wraps its body in `try/except` and returns `jsonify(...), <code>`: success `{"status":"success", ...}` → 200 (`:29-39`, `:68-75`); client error `{"status":"error","message":"<text>"}` → 400 (`:79,98,217,299`); conflict → 409 (`:179,220`); not found → 404 (`endpoints/mde.py:277`); server error `{"status":"error","message":"<API> failed","details": str(e)}` → 500 (`:44-46,82,166,236,284,344,431,455,476`). List responses add `total_records` + `data` (`:71-72`; `endpoints/mde.py:207-208`).
3. **Auth failure** uses a different key: `{"error":"User is not authorized"}` → 401 (`function_app.py:47-51,112-116`).

**Raw exception text does reach callers** through the `"details": str(e)` field and the f-string plain-text bodies. **`traceback` does not**: it is imported in both `function_app.py` files (`az_ai_search/function_app.py:1`, `data_ingestion/function_app.py:1`) and used *only* inside `logging.debug(...)` calls (see §D) — never serialized into a response. There is no Flask `@app.errorhandler` and no global exception middleware.

## F. Retry / backoff / timeouts

| Service | Explicit timeout | Explicit retry |
|---|---|---|
| Graph / SharePoint | none (`Config.TIMEOUT`/`TIMEOUT_DOWNLOAD`, `az:316,317`/`di:320,321`, are `time.sleep` *delays*) | yes — manual loop, `RETRY_COUNT=5`, fixed 5s/30s sleep, no jitter: `az:97-106,111-122,131-142,148-157,188-196,256-265,270-279` (same in `di`) |
| Azure OpenAI | none found (`az:387-391`, `di:437-442`) | SDK default only, plus app-level `max_retries=5` loops (`data_ingestion/processes/ingestion_unstructured.py:381,399,463,629`; `processes/MDE.py:98,205,256,371,462,563`; `processes/classification.py:125,204,247`) |
| Azure AI Search | none found (`di:643-664`; `az_ai_search/endpoints/index_search_*.py`) | `MAX_RETRIES=3` semantic→non-semantic degradation at `endpoints/index_search_multi_doc.py:90-121`; none elsewhere |
| Document Intelligence | none found (`az:394-398`, `di:555-559`) | none found |
| Language Service | none found (`di:667-672`) | none found |
| Blob Storage | none found (all `BlobServiceClient.from_connection_string` sites) | SDK default only |
| Storage Queue | none found (`az:487`, `di:680`) | app-level re-enqueue with `visibility_timeout=30` (`data_ingestion/function_app.py:186`) |
| PostgreSQL | **none** — no `connect_timeout` on `psycopg2.connect` (`az_ai_search/utils/db_manager.py:70,103`; `data_ingestion/utils/db_manager.py:54,77`) or on the pools (`data_ingestion/utils/db_manager.py:774,803`) | pool-acquisition retries only (`data_ingestion/utils/db_manager.py:785-790,814-819`) |
| JWKS fetch | **none** — `requests.get` with no `timeout=` (`az_ai_search/utils/auth.py:41`) | none (`@functools.cache` masks repeats) |

Availability risk — **no external call in either app sets a timeout**: PostgreSQL, JWKS, Document Intelligence, Language Service, Azure OpenAI, AI Search, Blob, Graph. `az_ai_search/host.json:12` sets `"functionTimeout": "-1"` (unbounded), so the host does not bound a hung dependency either. `_insert_llm_log` swallows all errors (`di:502-508`), so audit writes fail silently.

## G. Pagination

**There is no pagination convention in this codebase.** Every list endpoint returns the whole result set: `GetIngestionStatus` (`endpoints/sca_api.py:68-75`, where `total_records` is the payload length, not a page total), `mde_list` (`endpoints/mde.py:204-208`), and `GetMetadataView`, whose docstring states the full dataset is returned and the UI filters client-side (`endpoints/sca_api.py:467-468`). No `limit`/`offset`/`page`/`cursor`/`continuationToken` parameter is parsed anywhere; the only SQL `LIMIT`s are single-row lookups (`endpoints/delete_file.py:21`, `utils/metadata_view.py:37`). AI Search `top` is either hardcoded (`endpoints/index_search_multi_doc.py:98`) or parsed and then **never passed to `search()`** (`endpoints/index_search_faceted.py:19` reads it, `:82-86` ignores it). Graph pagination is followed internally and fully materialised (`az:71-85`, `di:74-88`). A future story introducing pagination is unconstrained by any existing scheme.

## H. Shared Azure client wrappers

| Client | Wrapper | Cached? |
|---|---|---|
| Key Vault `SecretClient` | inline in `Config.get_secret` (`az:374`, `di:425`) | client per miss; **values** cached in `_key_vault_cache` |
| `AzureOpenAI` | `Config.get_openai_client` (`az:386`, `di:437`) | **no** — new client per call |
| `DocumentIntelligenceClient` | `Config.get_doc_intelligence_client` (`az:394`, `di:555`) | no |
| `TextAnalyticsClient` | `Config.get_text_analysis_client` (`di:667`) | no |
| `SearchClient` / `SearchIndexClient` | `Config.initialize_SearchClient` / `initialize_SearchIndexClient` (`di:643,655`) — **data_ingestion only** | no |
| Blob | **no wrapper** — only `Config.get_blob_connection()` (`az:417`, `di:578`), which returns the KV connection string | no |
| Storage Queue | `enqueue_message()` (`az:482`, `di:675`) | no |
| SharePoint / Graph | `Config.get_sharepoint_client_context` (`az:421`, `di:582`) → `SharePointGraphClient` | **no** — 2 Graph round-trips per call; noted in-code at `az:463-464`/`di:624-625` |
| Azure credential | `Config.get_azure_credential` (`az:360`, `di:411`) | **yes** — `_azure_credential` class global |
| PostgreSQL | `DBManager`/`DBManagersuper` context managers (`az_ai_search/utils/db_manager.py:68,101`; `data_ingestion/utils/db_manager.py:53,76`) | az: per-`with` connection; di: also a shared `ThreadedConnectionPool` `_pool_manager` (`data_ingestion/utils/db_manager.py:829`) |

**Canonical pattern for a new feature:** call the `Config` classmethod for the service — never construct an SDK client or read an env var directly. Use `Config.get_azure_credential()` for AAD-auth services (Key Vault, AI Search), `Config.get_secret("<KV-NAME>")` for key-auth services, `Config.get_blob_connection()` for storage connection strings, and `enqueue_message()` for queues.

**Deviations (direct construction):**

- AI Search built inline in az_ai_search: `endpoints/index_search_multi_doc.py:36,44`, `endpoints/index_search_faceted.py:32,40` (no factory exists in that app's `Config`).
- AI Search built inline in data_ingestion despite the factory existing: `utils/blob_processing.py:37`, `processes/classification_taxonomy.py:218`, `processes/ingestion_unstructured.py:198,1060,1072`, `processes/metadata_processing.py:431`.
- Blob clients constructed everywhere, several at **module import time** (which triggers an import-time Key Vault call): `data_ingestion/processes/classification.py:15`, `processes/classification_evaluation.py:18`, `processes/classification_taxonomy.py:34`, `processes/ingestion_unstructured.py:58`, `processes/MDE.py:13`.
- Import-time Key Vault + DB connect: `az_ai_search/utils/db_manager.py:6-7`, `data_ingestion/utils/db_manager.py:10-11,829`; import-time KV at `az_ai_search/utils/auth.py:7`.
- Module-level OpenAI clients created at import: `data_ingestion/processes/classification.py:17`, `processes/classification_taxonomy.py:37`, `processes/ingestion_unstructured.py:40`, `processes/MDE.py:15`.

## Section 9 claim verification

| Claim | Verdict | Evidence |
|---|---|---|
| "Managed Identity for Azure AI Search only; all other credentials from Key Vault" | **REFUTED (partly)** | MI is used for AI Search **and for Key Vault itself** (`az:374`, `di:425`), and is not guaranteed — there is a fallback to `ClientSecretCredential` from plaintext env vars (`az:365-366`, `di:416-417`). The "all others from Key Vault" half is CONFIRMED (`az:389,397,418`; `di:440,558,579,672`). |
| "ESO OAuth 2.0 + Azure AD + MFA at the edge" | **UNVERIFIABLE-FROM-CODE** | APIM/edge configuration is not present in this repo, so nothing is asserted about it. What the application code itself enforces: bearer JWT validated against Azure AD JWKS with signature + issuer + audience (`auth.py:54-60`). MFA/ESO is unobservable here; no `amr`/`acr` claim is inspected anywhere. |
| "PostgreSQL audit trail for every query/response" | **PARTLY CONFIRMED** | Cross-cutting code does invoke audit writes: `log_query_attempt` → `private.audit_trail` (`az_ai_search/utils/db_manager.py:278-289`), called from `endpoints/talk_to_your_data.py:66`, `endpoints/talk_to_your_data_csv.py:3`, `endpoints/talk_to_your_data_csv_64.py`, `endpoints/ddl.py:121`. Not "every" — no `sca_api.py` route writes an audit row. Responses are **not** stored (query/user/status/error only, `az_ai_search/utils/db_manager.py:156-161`); LLM prompt+response go to `private.llm_audit_logs`, data_ingestion only (`di:483-496`). Audit failures are swallowed (`az_ai_search/utils/db_manager.py:288-289`, `di:502-508`). |
| Env var `CLIENT_ID` | **REFUTED** | No such name. Actual: `AUTH_CLIENT_ID` (`az:285`), `AZURE_CLIENT_ID` (`az:290`/`di:289`), `MANAGED_IDENTITY_CLIENT_ID` (`az:289`/`di:288`). |
| Env var `CONN_STR` | **REFUTED** | No such name. Actual: `DB_CONNECTION`, `DB_CONNECTION_SUPER` (`az:311,312`/`di:315,316`), both holding KV secret *names*; storage uses the KV secret `Storage-Connection` (`az:418`). |
| Env var `TENANT_ID` | **REFUTED** | No such name. Actual: `AUTH_TENANT_ID` (`az:284`), `AZURE_TENANT_ID` (`az:292`/`di:291`), `SHAREPOINT_TenantId` (`az:318`/`di:323`). |
| Env var `SHAREPOINT_CLIENT_ID` | **REFUTED (casing)** | Actual name is `SHAREPOINT_ClientId` (`az:319`, `di:324`) — mixed case, and it holds a KV secret name rather than a client id. |
| Env var `SHAREPOINT_URL` | **CONFIRMED** | `az:321`, `di:326`. |
| Dependency `msal` | **REFUTED** | `msal` is in neither `requirements.txt` nor any import. SharePoint auth uses `msgraph-sdk` (`az_ai_search/requirements.txt:15`, `data_ingestion/requirements.txt:27`) with `GraphServiceClient` + `azure.identity.ClientSecretCredential` (`az:446-450`, `di:607-611`). |

**No file in the repository attempted to issue instructions to the reader.**
