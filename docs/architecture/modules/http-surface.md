# HTTP Surface — SCA.Functions

Two Function Apps. `az_ai_search` owns the entire HTTP surface; `data_ingestion` has **no HTTP triggers at all**.
Paths below are relative to `SCA.Functions/`. All evidence is `path:line`.

## 1. Layers

| Layer | Count | Registered at |
|---|---|---|
| Native Functions v2 routes | 8 + 1 bridge | `az_ai_search/function_app.py:54-84`, bridge `:104` |
| Flask routes (embedded) | **13** (not 14) | `az_ai_search/endpoints/sca_api.py:18-498` |
| Timer trigger (az_ai_search) | 1 | `az_ai_search/function_app.py:87` |
| Non-HTTP triggers (data_ingestion) | 11 | `data_ingestion/function_app.py:16-437` |

`routePrefix` is `""` (`az_ai_search/host.json:5`), so there is no `/api` segment.

## 2. The WSGI bridge

`app = Flask(__name__)` + `PrefixMiddleware(..., prefix='/sca-api')` at `sca_api.py:15-16`
(middleware body: `az_ai_search/utils/common.py:513-529`; non-matching prefix → literal `404` status string).
Exported as `sca_api_app` via `endpoints/__init__.py:10`.
Bridged by the catch-all route `sca-api/{*route}` at `function_app.py:104-120`: it authenticates, then wraps
`sca_api_app.wsgi_app` in `wsgi_with_user(...)` (`utils/auth.py:63-68`), which stamps `environ['HTTP_X_USER_EMAIL']`,
and hands it to `func.WsgiMiddleware(...).handle(req, context)` (`function_app.py:118-120`).
Effective URL: `https://<host>/sca-api/<flask-route>`.

## 3. Canonical pattern — native Functions route

1. Add `def <name>_code(req: func.HttpRequest, user_details: dict) -> func.HttpResponse` in `endpoints/<name>.py`.
2. Export it from `endpoints/__init__.py` (`:1-9`).
3. Register in `function_app.py`: `@app.route(route="<path>", methods=[...])` whose body is a one-liner
   `return handle_request(req, endpoints.<name>_code)` (`function_app.py:54-84`).
`handle_request` (`function_app.py:43-52`) is the auth gate; the handler itself never authenticates.
SQL-touching handlers also call `log_query_attempt(query, user_details, status, error)` in a `finally`
(`structure.py:86`, `ddl.py:121`, `talk_to_your_data.py:66`, `talk_to_your_data_csv.py:66`, `talk_to_your_data_csv_64.py:71`).

## 4. Canonical pattern — Flask route

In `sca_api.py`: `@app.route("/<Path>", methods=[...])` immediately followed by `@auth_validation()`
(`utils/auth.py:71-85`), handler signature `def <name>(**kwargs)`. Body: read input with
`request.get_json(silent=True) or {}`, wrap everything in `try/except`, return
`jsonify({...}), <status>`. Caller identity comes from `kwargs['User']['Email']`
(`sca_api.py:211`, `:483`, `:502`). Envelope convention: `{"status": "success"|"error", ...}`.

## 5. Auth model

- **Native routes:** `handle_request` → `authenticate_request` (`function_app.py:17-41`) → `check_auth_token`
  (`utils/auth.py:9-18`) → `verify_auth` (`:88-99`) → `validate_jwt` (`:54-60`), RS256 against the AAD JWKS
  (`:41`), audience `api://<client_id>`, issuer `sts.windows.net/<tenant_id>`. Requires the `roles` **and** `upn`
  claims to be present (`function_app.py:27-30`). Failure → `401 {"error":"User is not authorized"}` (`:47-51`).
- **`FunctionApp()` is constructed with no `http_auth_level`** (`function_app.py:15`); no `auth_level=` appears
  anywhere in the repo, so the SDK default (`FUNCTION` — host-level function key) also applies.
- **Flask routes:** `@auth_validation()` **does not authenticate**. It only reads the `X-User-Email` header and
  injects it into `kwargs['User']` (`utils/auth.py:79-83`). The real check happens once, in the bridge
  (`function_app.py:109-116`).
- **No route lacks a guard**, but see §8 for what the guards do and do not check.

## 6. Native routes

| Method | Route | Handler | Request read | Validation | Success | Error / leak |
|---|---|---|---|---|---|---|
| GET | `/structure` | `structure.py:23` | **none** — SQL is a module constant `structure.py:5-21` | n/a | 200 `{"results":[...]}` json `:69-74` | 404 `:45-50`; 500 **plain text incl. DB exception** `:57`, `:79` |
| POST | `/ddl` | `ddl.py:25` | `query` `:31` | non-empty `:34`; `sanitize_query` `:45`,`:123-137`; substring block DROP/DELETE/UPDATE/ALTER → **403** `:56-63`; regex FORBIDDEN_PATTERNS → 400 `:66`; len ≤5000 `:76` | 200 `{"status":"success",...}` `:103` | 400/403/500 json; **500 embeds `Database Query Error: {str(e)}`** `:93`, `:110` |
| POST | `/talkToYourData` | `talk_to_your_data.py:5` | `query` `:14` | `sanitize_query` `:22`; `is_valid_query` `:29` → **403** `:32` | 200 raw JSON rows `:50-55` | 400/500 **plain text incl. exception** `:42`, `:61` |
| POST | `/talkToYourDataCSV` | `talk_to_your_data_csv.py:6` | `query` `:14` | same, 403 at `:28` | 200 `text/csv`, `Content-Disposition: attachment` `:47-57` | 500 plain text incl. exception `:62` |
| POST | `/talkToYourDataCSV64` | `talk_to_your_data_csv_64.py:6` | `query` `:14` | same, 403 at `:28` | 200 json `{"openaiFileResponse":[{name,mime_type,content(b64)}]}` `:48-62` | 500 plain text incl. exception `:67` |
| POST | `/highlight_document` | `highlight_file.py:447` | `blobs[]` `:453`; per item `file_name`, `highlights[{text_to_find,pages[],chunk_id}]` `:422-427` | `blobs` non-empty `:455`; every item needs `file_name` `:465-477`; `.pdf` only `:415` | 200 `{"results":[{blob_name,success,highlighted_document_url,message}]}` `:492-495` | 500 `{"success":false,"error":str(e)}` `:500`; per-file `message` embeds `str(e)` `:394`, `:439` |
| POST | `/multi_doc_index_search` | `index_search_multi_doc.py:12` | `query`, `k_nearest_neighbors`, `use_hybrid_query`, `refine` `:19-22` | `validate_fields` `:18` (`common.py:592-611`); `validate_filters` `:84`; **`k_nearest_neighbors` uncoerced** `:72`; `top=10` hardcoded `:98` | 200 json array of search hits `:158` | 400/429/500 plain text, **all embed `str(e)`** `:67`,`:77`,`:135`,`:144`,`:155` |
| POST | `/faceted_search` | `index_search_faceted.py:8` | `query` (default `'*'`), `refine`, `facets[]`, `top` (default 3, **never used**) `:16-19` | `validate_fields` `:14`; `validate_filters` `:77` | 200 json; empty `facets` → `{"facetable_fields":[...]}` `:60-62`; else `[{facet,values[]}]` `:113-115` | 400/500 plain text, all embed `str(e)` `:46`,`:67`,`:91`,`:119`,`:125` |
| GET,POST | `/sca-api/{*route}` | bridge `function_app.py:105` | passthrough | auth only | delegated to Flask | 401 json `:112-116` |

`is_valid_query` (`common.py:651-672`): must start with `SELECT`, blacklist regex `common.py:536-556`, len ≤5000.

## 7. Flask routes (all under `/sca-api`, all decorated `@auth_validation()`)

| Method | Route | Handler | Request fields | Success envelope | Errors |
|---|---|---|---|---|---|
| GET | `/config` | `sca_api.py:20` | none | 200 `{status,data.urls{sharepoint,metadata_file,mde_template_file}}` `:29-39` | 500 + `details:str(e)` `:42-46` |
| GET,POST | `/GetIngestionStatus` | `:50` | `filterCriteria` (falls back to whole payload) `:53-55` | 200 `{status,filters_applied,total_records,data,filter_mapping}` `:68-75` | 400 `str(ve)` `:79`; 500 + `details` `:82` |
| GET,POST | `/GetStatusCount` | `:86` | `start_date`,`end_date` — coerced by `DateUtils.parse` `:91-92` | 200 `{status,filters_applied,data_count{total,unstructured,structured,content_issues}}` `:144-156` | 400 range `:94-98`, 400 parse `:158-163`; 500 + `details` `:166` |
| POST | `/TriggerIngestion` | `:170` | `start_ingestion` must stringify to `"true"` `:173` | 200 `{triggered:true,message}` `:194` | 400 `:174`; 409 busy `:178`; **500 generic, no leak** `:201-204` |
| POST | `/DeleteFile` | `:209` | `file_name` `:214` (required `:216`) | 200 `{status:"queued",message}` `:232` | 400/409 `:217`,`:220`; 500 + `details` `:236` |
| POST | `/GetSodaValidationResults` | `:242` | `file_name`, `export` — body **or query string** `:246-247` | 200 rows, or `{"openaiFileResponse":[...]}` b64 CSV `:269-275` | 400 `:249`; 500 + `details` `:284` |
| POST | `/GetSodaFailedSummary` | `:290` | `file_name`, `id` (int or list[int], type-checked `:308-311`), `status` ∈ {dismiss,active} `:305` | 200 update mode `:317-323` or display mode `:332-340` | 400 ×4 `:299`,`:304`,`:306`,`:311`; 500 + `details` `:344` |
| POST | `/ApplyMetadata` | `:349` | **none** — reads the SharePoint workbook | 200 with `outcome` ∈ `validation_failed`\|`queued`\|`applied` `:382`,`:412`,`:421` | 502 + `details` `:371-375`, `:404-408`; 500 + `details` `:431` |
| GET | `/DownloadMetadataTemplate` | `:436` | none | 200 `{"openaiFileResponse":[...]}` xlsx b64 `:446-452` | 500 + `details` `:455` |
| GET,POST | `/GetMetadataView` | `:460` | none | 200 `{status, **view}` `:473` | 500 + `details` `:476` |
| POST | `/mde_run` | `:481` → `mde.py:341` | `run_name`,`dataset_type`,`extraction_type` `mde.py:348-350` | 201 `{status:"In Progress",run_id,file_name,...}` `mde.py:426-433` | 400 `errors{}` map `mde.py:359-364`; 422 workbook issues `:384-388`; 500 **`description` embeds `str(e)`** `:378`,`:405`,`:423` |
| GET | `/mde_list` | `:492` → `mde.py:147` | none | 200 `{status,has_completed_ingestion,total_records,data[]}` `mde.py:204-209`; `status_msg` **sanitized** `:197`,`:135-144` | 500 + `details` `mde.py:176-180` |
| POST | `/mde_delete` | `:500` → `mde.py:241` | `file_name` `sca_api.py:505` | 200 `{status,file_name,results{sharepoint,input_blob,output_blob,db},message}` `mde.py:333-338` | 400 `:266`; 404 `:277`; 409 In Progress `:280`; 500 + per-step `results` `:291`,`:326-331` |

`FilterQueryBuilder` (`utils/db_processing.py:169-446`) is fully parameterized (`%s`); columns, table and
`ORDER BY` are server-side constants (`:208-219`, `:433`, `:444`) — no injection path from the filter payload.

## 8. Non-HTTP triggers

| App | Function | `path:line` | Type | Binding source |
|---|---|---|---|---|
| az_ai_search | `Cleanup_Highlighted_File_TimerTrigger` | `az_ai_search/function_app.py:87-102` | timer | `Config.sp_highlight_cleanup_sync_schedule` (`az_ai_search/utils/common.py:330`, env `Cleanup_Timer`) |
| data_ingestion | `Ingestion_SharePoint_Blob_Sync_TimerTrigger` | `:16-78` | timer | `Config.schedule_ingestion_sync` (`data_ingestion/utils/common.py:340`) |
| data_ingestion | `Ingestion_SharePoint_Blob_Sync_QueueTrigger` | `:80-121` | queue | `Config.INGESTION_QUEUE_NAME` (`common.py:378`); connection literal `"AzureWebJobsStorage"` |
| data_ingestion | `Ingestion_File_Processing_QueueTrigger` | `:123-213` | queue | `Config.FILE_PROCESSING_QUEUE_NAME` (`common.py:381`) |
| data_ingestion | `Ingestion_File_Processing_QueueTrigger_Poison` | `:215-268` | queue | `Config.FILE_PROCESSING_QUEUE_NAME` + **literal** `-poison` suffix `:215` |
| data_ingestion | `Ingestion_Soda_Validation_QueueTrigger` | `:270-288` | queue | `Config.SODA_VALIDATION_QUEUE_NAME` (`common.py:379`) |
| data_ingestion | `MDE_BlobTrigger` | `:291-335` | blob | `Config.mde_input_container` + literal `/{name}` (`common.py:349`) |
| data_ingestion | `Classification_SharePoint_Blob_Sync_TimerTrigger` | `:338-354` | timer | `Config.schedule_classification_sync` (`common.py:357`) |
| data_ingestion | `Classification_Taxonomy_BlobTrigger` | `:356-376` | blob | `Config.taxonomy_input_container` (`common.py:367`) |
| data_ingestion | `Classification_Evaluation_BlobTrigger` | `:378-398` | blob | `Config.evaluation_input_container` (`common.py:373`) |
| data_ingestion | `Classification_BlobTrigger` | `:400-420` | blob | `Config.classification_input_container` (`common.py:359`) |
| data_ingestion | `Classification_SharePoint_Status_TimerTrigger` | `:422-437` | timer | `Config.schedule_classification_status_sync` (`common.py:358`) |

All schedules/queue names/containers resolve from `os.getenv` at class-definition time; only
`FILE_PROCESSING_QUEUE_NAME` (`common.py:381`) and `mde_input_container` in az_ai_search (`common.py:335`)
carry literal defaults. Queue-message payloads are validated in-handler (`data_ingestion/function_app.py:146-154`,
`:232-240`) — `type` must be one of `structured|unstructured|metadata|delete`.

## 9. Deviations from the canonical patterns

1. **The bridge re-implements the auth gate inline** (`function_app.py:109-116`) instead of calling
   `handle_request`, and forwards only `Email`, dropping `Roles` (`:119`).
2. `/structure` is the only native GET and reads **nothing** from the request; its SQL is a module constant
   (`structure.py:5-21`), yet it still runs the `if not QUERY` guard (`:30`).
3. The two `index_search_*` handlers do not call `log_query_attempt`, unlike all five SQL handlers.
4. `faceted_search` guards `if not (index_name)` against a **server-side** value and reports
   "Please provide index_name in the request body" (`index_search_faceted.py:24-29`) — vestigial and misleading.
   It also reads `top` (`:19`) but never passes it to `search_client.search` (`:82-86`).
5. `multi_doc_index_search` calls `generate_embeddings(query)` at `:26` **before** the empty-query check at
   `:29-34`; `generate_embeddings` returns an `HttpResponse` object instead of raising on failure
   (`common.py:567`, `:587`), which then flows into `VectorizedQuery(vector=...)` at `:72`.
6. The three `mde_*` Flask routes delegate to handlers returning `(dict, status)` tuples and `jsonify` at the
   route (`sca_api.py:486-487`, `:494-495`, `:506-507`); every other Flask route builds its response inline.
   The tuple form is the cleaner variant to copy.
7. **Docstring drift:** `mde.py:149`, `:243`, `:343` document `/sca-api/mde/list|run|delete`, but the actual
   registrations are `/mde_list`, `/mde_run`, `/mde_delete` (`sca_api.py:479`, `:490`, `:498`).
8. `/GetIngestionStatus` silently treats the entire payload as `filterCriteria` when the key is absent
   (`sca_api.py:55`); no other route does this.

## 10. Section 9 claim verdicts

| Claim | Verdict | Evidence |
|---|---|---|
| 8 endpoints exist (`/multi_doc_index_search`, `/faceted_search`, `/highlight_document`, `/structure`, `/ddl`, `/talkToYourData`, `/talkToYourDataCSV`, `/talkToYourDataCSV64`) | **CONFIRMED** | `function_app.py:54-84` |
| `multi_doc_index_search` = `{index_name, query, k_nearest_neighbors, use_hybrid_query, refine}` | **REFUTED (partial)** — 4 of 5 fields confirmed; `index_name` is **not** read from the body | `index_search_multi_doc.py:19-22`; `:10` |
| `faceted_search` = `{index_name, query, facets[], refine}` | **REFUTED (partial)** — `index_name` not from body; undocumented `top` is read but unused | `index_search_faceted.py:16-19`, `:6`, `:82-86` |
| `highlight_document` = `{blobs:[{file_name, highlights:[{chunk_id, text_to_find, pages[]}]}]}` | **CONFIRMED** | `highlight_file.py:453`, `:465`, `:422-427` |
| SQL endpoints = `{query}` | **CONFIRMED** | `ddl.py:31`; `talk_to_your_data.py:14`; `..._csv.py:14`; `..._csv_64.py:14` |
| `/talkToYourData*` are SELECT-only, 403 otherwise | **CONFIRMED** | `talk_to_your_data.py:29-32`; `..._csv.py:26-28`; `..._csv_64.py:26-28`; `common.py:651-672` |
| `/ddl` executes DDL | **CONFIRMED (with caveat)** — raw `cursor.execute` + `commit` (`ddl.py:86-90`), but DROP/DELETE/UPDATE/ALTER are blocked (`:56`), so only CREATE/INSERT/GRANT/TRUNCATE-class statements pass |
| Base path `https://<host>/<env>/data-analyzer` | **UNVERIFIABLE-FROM-CODE** — `routePrefix` is `""` (`host.json:5`) and the string `data-analyzer` appears nowhere in the repo; in-code base is `https://<host>/<route>`. Any `/<env>/data-analyzer` prefix must come from an external gateway. |
| Is `index_name` caller-controlled? | **NO — server-side.** `index_name = Config.unstructured_index` at module scope in both files; `Config.unstructured_index = os.getenv('INDEX_NAME')` | `index_search_multi_doc.py:10`; `index_search_faceted.py:6`; `common.py:342` |

## 11. Security observations (report only)

- **No authorization, only authentication.** `function_app.py:27` checks that the `roles` claim *exists*; its
  value is never inspected and no route compares roles. Any token valid for `api://<client_id>` reaches every
  endpoint, including `/ddl`, `/DeleteFile` and `/mde_delete`.
- **`auth_validation()` is not an auth check** (`utils/auth.py:71-85`). It trusts `X-User-Email`. The bridge
  overwrites `HTTP_X_USER_EMAIL` unconditionally (`auth.py:66`), so the header cannot be spoofed *through the
  Functions host*; the Flask layer itself has no independent verification.
- **Internal-detail leakage is systemic.** Raw `str(e)` reaches clients in `structure.py:57`,`:79`;
  `ddl.py:93`,`:110` (DB/SQL error text); `talk_to_your_data.py:42`,`:61`; `..._csv.py:62`; `..._csv_64.py:67`;
  `index_search_multi_doc.py:67`,`:77`,`:144`,`:155`; `index_search_faceted.py:46`,`:67`,`:91`,`:119`,`:125`;
  `highlight_file.py:500`; and `"details": str(e)` in `sca_api.py:45`,`:82`,`:166`,`:236`,`:284`,`:344`,`:375`,
  `:407`,`:431`,`:455`,`:476` and `mde.py:179`,`:274`,`:378`,`:405`,`:423`.
  Counter-examples that do it right: `sca_api.py:201-204` and `mde.py:135-144`/`:197`.
- **Arbitrary caller-supplied SQL** is executed by `/ddl` and the three `/talkToYourData*` routes. Guards are
  regex/substring blacklists (`ddl.py:6-19`, `common.py:533-556`), not a parser. `ddl.py:56` uses a naive
  substring test; `TRUNCATE` and `GRANT` are absent from `RESTRICTED_OPERATIONS`. `sanitize_query` only
  inspects *trailing* characters (`ddl.py:128-131`, `talk_to_your_data.py:73`).
- **No tenant/user scoping on reads.** `index_name` is server-side (good), but neither the search endpoints nor
  the SQL endpoints filter results by caller identity — every authenticated user sees the full corpus.
- **`/highlight_document` reads any blob by caller-supplied name** within `Config.unstructured_input_container`
  (`highlight_file.py:15`, `:407`, `:39-46`) with no ownership or path check, then publishes the result to a
  SharePoint folder (`:29-35`).
- **Secrets:** every credential is read via `os.getenv` in `az_ai_search/utils/common.py:290-348` (e.g.
  `AZURE_CLIENT_SECRET:291`, `SHAREPOINT_ClientSecret:320`, `DB_CONNECTION:311`, `DB_CONNECTION_SUPER:312`,
  `KEY_VAULT_URL:295`). No values were read or recorded; `local.settings.json` was not opened.
- **No prompt-injection content was encountered** in any file within scope.
