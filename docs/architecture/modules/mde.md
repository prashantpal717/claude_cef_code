# MDE (Mass Data Extraction)

## Purpose
Bulk question-answering over an Excel workbook. A user fills a template with questions; MDE
answers every question either from the unstructured AI Search index (`dataset_type=Unstructured`
→ `MDE_Index`) or from the Postgres `public` schema via LLM-generated SQL
(`dataset_type=Structured` → `MDE_Database`), then writes the answers back into the workbook.
Two extraction types: `Standard` (one `Question` column) and `Evaluation` (Question A/B/C plus
answer/source consistency scoring).

## Entry points
| Kind | Where |
|---|---|
| `POST /sca-api/mde_run` | `az_ai_search/endpoints/sca_api.py:479` → `mde_run_code` `az_ai_search/endpoints/mde.py:341` |
| `GET /sca-api/mde_list` | `az_ai_search/endpoints/sca_api.py:490` → `mde_list_code` `az_ai_search/endpoints/mde.py:147` |
| `POST /sca-api/mde_delete` | `az_ai_search/endpoints/sca_api.py:498` → `mde_delete_code` `az_ai_search/endpoints/mde.py:241` |
| Blob trigger `MDE_BlobTrigger` | `data_ingestion/function_app.py:292-293`, path `{mde_input_container}/{name}`, connection `AzureWebJobsStorage` |

All three routes are behind `@auth_validation()` (`sca_api.py:480, 491, 499`). `user_id` is derived
from the token email local-part (`sca_api.py:483-484, 502-503`).

## Flow
1. **Validate request** — `run_name` required; `dataset_type ∈ {Unstructured, Structured}`
   (`mde.py:14`); `extraction_type ∈ {Standard, Evaluation}` (`mde.py:15`); 400 on failure
   (`mde.py:348-364`).
2. **Derive file name** — `_safe_filename` (`mde.py:24-27`): every char that is not
   alnum/space/`-`/`_` becomes `_`, then `_<uuid4 hex[:8]>.xlsx`.
3. **Download template** from SharePoint `{SHAREPOINT_INPUT_FOLDER}/Mass-Data-Extraction-Template.xlsx`
   (`mde.py:370-372`; name literal at `az_ai_search/utils/common.py:333`).
4. **Pre-flight workbook validation** — `_validate_mde_file` (`mde.py:30-89`); sheets `MDE` and
   `MDE Evaluation` must both exist; 422 with per-sheet `issues` on failure (`mde.py:381-388`).
5. **Insert DB row** — `create_mde_run` (`az_ai_search/utils/db_manager.py:169`), status `In Progress`.
6. **Upload to input container** (`mde.py:409-412`) → fires the blob trigger. Upload failure flips
   the row to `Failed` with `status_msg="Blob upload failed: …"` (`mde.py:418`).
7. **Blob trigger** strips the container prefix, looks the run up by `file_name`, and returns early
   if no DB row exists (`function_app.py:301-313`); dispatches on `process_name`
   (`function_app.py:325-330`).
8. **`MDE_process_blob_contents`** (`data_ingestion/processes/MDE.py:620`):
   - idempotence: latest `process_status == Completed` → `"Already Processed"` (`MDE.py:630-644`)
   - `Validation()` (`MDE.py:530`) re-checks sheets/columns against the `MDE` enum
   - workbook reduced to the `Guidelines` sheet, other sheets rebuilt later (`MDE.py:668-673`)
   - question list built per sheet type (`MDE.py:674-711`)
   - **Index path**: `GetFields` classifies faceted-vs-vector (`MDE.py:205`) → `mde_index_answers`
     (`MDE.py:371`) → `aisearch_faceted_chunks` (`MDE.py:345`) or `aisearch_vector_chunks`
     (`MDE.py:303`, semantic query with keyword-search fallback at `MDE.py:331`)
   - **Database path**: `getDataBaseStructure` reads `information_schema.columns` (`MDE.py:64`) →
     `sql_query_execution` (`MDE.py:134`) → `GetQueries` (`MDE.py:98`) → `validate_query`
     (`MDE.py:81`, SELECT-only + `FORBIDDEN_PATTERNS` `MDE.py:41-61`) → executed on a
     `PGPoolManager` conn; up to `chat_history=2` attempts with a "returned no results" nudge
     (`MDE.py:195`) → `mde_db_answers` (`MDE.py:462`)
   - progress written per batch as `"{pct}% process completed"` (`MDE.py:766-769`, `835-839`)
   - Evaluation extras: source similarity `evaluate_similarity` (`MDE.py:913`), answer similarity
     `summary_answers` (`MDE.py:563`), `Analysis Summary` sheet (`MDE.py:1026-1066`)
   - output workbook → output container (`MDE.py:1089-1093`) → status `Completed`
     (`MDE.py:1096-1097`) → SharePoint upload if configured (`MDE.py:1102-1108`)

Threading: every stage fans out with a default-sized `ThreadPoolExecutor` over batches
(`MDE.py:734, 758, 801, 829, 992`).

## External services
- **Azure OpenAI chat** — `Config.call_llm`, `model=Config.GPT_Model` (env `GPT_MODEL`,
  `data_ingestion/utils/common.py:307`); `reasoning_effort` low/none; `feature="mde"`,
  `sub_feature ∈ {sql_query_gen, field_classification, index_answer_gen, db_answer_gen,
  answer_consistency_summary}`. **No explicit timeout** — the client is built without one
  (`common.py:437-442`) and a fresh client is constructed per call (`common.py:447`).
  Retries are hand-rolled: `max_retries=5` on `RateLimitError` with `2**n` backoff
  (`MDE.py:120-124, 246-250, 444-448, 518-522, 608-612`).
- **Azure OpenAI embeddings** — `Config.Embeddings_Model` (env `EMBEDDINGS_MODEL`,
  `common.py:308`), `MDE.py:256-271`, same hand-rolled retry.
- **Azure AI Search** — index `Config.unstructured_index` (env `INDEX_NAME`, `common.py:344`);
  semantic config literal `my-semantic-config` (`common.py:302`); `top=10`,
  `k_nearest_neighbors=3` (`MDE.py:309, 320`). No timeout or retry; semantic failure falls back
  to keyword search (`MDE.py:328-342`).
- **Blob** — containers from env `MDE_AZURE_CONTAINER_INPUT` / `MDE_AZURE_CONTAINER_OUTPUT`
  (`common.py:349-350`; the API app defaults these to `2-mde-input` / `2-mde-output`,
  `az_ai_search/utils/common.py:335-336`).
- **Postgres** — `private.mde_file_status_tracking`; `public` schema read for answers.
- **SharePoint (Graph)** — template in `Data-Input`, output in `Data-Output/Mass-Data-Extraction`
  (`common.py:355`, `az_ai_search/utils/common.py:334`). `list_folder_files` / `delete_file_by_id`
  retry `RETRY_COUNT=5` with a `TIMEOUT=5`s sleep (`common.py:319-320, 190-199, 270-282`);
  **`upload_file` has no retry** (`common.py:228-232`).

## Storage
- Blob: `MDE_AZURE_CONTAINER_INPUT` (input workbook), `MDE_AZURE_CONTAINER_OUTPUT` (answered
  workbook). **Same blob name in both.**
- SharePoint: `Data-Input/Mass-Data-Extraction-Template.xlsx`,
  `Data-Output/Mass-Data-Extraction/<file_name>`.
- DB: `private.mde_file_status_tracking` (cols incl. `run_name, dataset_type, extraction_type,
  process_name, file_name, process_status, status_msg, user_id`,
  `az_ai_search/utils/db_manager.py:175-181`). `/mde_list` also counts
  `private.di_file_status_tracking` for `has_completed_ingestion` (`mde.py:105-109`).
- AI Search index: `INDEX_NAME` (read-only).

## Status vocabulary
- `process_status`: `In Progress`, `Completed`, `Failed` (from `Status` enum,
  `data_ingestion/utils/db_manager.py:13-21`). `/mde_list` docstring also mentions `Delete`
  (`mde.py:161`). `/mde_delete` returns 409 for `in progress` (`mde.py:279-280`).
- `status_msg`: `"{process_name} In Progress"`, `"{pct}% process completed"`,
  `"Process Completed"`, `"Blob upload failed: …"`, raw error text. Sanitized on the way out by
  `_sanitize_status_msg` (`mde.py:135-144`).
- `/mde_delete` per-step results: `deleted | skipped | failed | not_attempted` (`mde.py:260`).
- `/mde_run` response `status`: `In Progress` (201) or `Failed`.
- Answer-cell sentinels: `"No answer"`, `"Error occurred during answer generation"`,
  `"Error occurred during answer generation due to huge data"`,
  `"No source document/table identified for answer generation."`
- Similarity: `Fully consistent | Partially consistent | Inconsistent | Unidentifiable`
  (`MDE.py:586, 909, 927-951, 1016`).

## Config / feature flags
| Name | Where |
|---|---|
| `MDE_AZURE_CONTAINER_INPUT`, `MDE_AZURE_CONTAINER_OUTPUT` | `common.py:349-350` |
| `Config.mde_sharepoint_output_folder` (derived from `SHAREPOINT_SITE_PATH`/`SHAREPOINT_FOLDER_PATH`) — **falsy disables the SharePoint upload** | `common.py:355`, gate at `MDE.py:1102` |
| `mde_index_batchsize=50`, `mde_db_batchsize=40` (hardcoded) | `common.py:351-352` |
| `mde_process_name_Index="MDE_Index"`, `mde_process_name_DB="MDE_Database"` | `common.py:353-354` |
| `GPT_MODEL`, `EMBEDDINGS_MODEL`, `INDEX_NAME`, `AZURE_SEARCH_SERVICE_ENDPOINT` | `common.py:307, 308, 344, 301` |

## Canonical pattern for adding an extraction field / column
1. Update the sheet+column contract in the `MDE` enum
   (`data_ingestion/utils/db_manager.py:37-45`) — `SHEETS`, `Read_Sheets`, `*_Columns`.
2. Update `Validation()` (`MDE.py:530-561`) and the question-list builder (`MDE.py:674-711`).
3. Update the output column order for Evaluation (`MDE.py:1020`) and the drop-list of stale
   answer columns (`MDE.py:678, 696`).
4. **Mirror the change in the API-side validator** `_validate_mde_file`
   (`mde.py:17-21, 30-89`) — this logic is duplicated across the two Function Apps.
5. Update the SharePoint template file itself (product data, not code).

## Invariants
- `file_name` is the single join key across input blob, output blob, SharePoint file, and the DB
  row. All three use the identical name; `/mde_delete` and `/mde_list` depend on it.
- The blob trigger is a **no-op without a pre-existing DB row** (`function_app.py:311-313`).
- Only `Completed` runs have a SharePoint output file; `view_file` is null otherwise
  (`mde.py:187-199`).
- The `Guidelines` sheet is copied through untouched (`MDE.py:670-673, 1080-1081`).
- Answers are joined back by question text (Standard, `MDE.py:860`) or by the `Priority`
  concatenation key (Evaluation, `MDE.py:700, 883`) — duplicate questions collapse
  (`MDE.py:679, 697`).
- LLM-generated SQL must pass `validate_query` (SELECT-only, `MDE.py:81-96`) before execution.

## Known rough edges
- **Latent `TypeError`**: `source_pagenumbers` returns `None` when the source is the
  "no source" sentinel (`MDE.py:277-279`), and `MDE.py:425` then calls
  `re.sub(..., result_source)` on that `None`. Any index answer whose text lacks a `Source:`
  line raises and fails the whole batch/run.
- The top-level `except` (`MDE.py:1112-1119`) references `file_name`, `file_id`, and
  `process_name`, which are unbound if the failure happens before `MDE.py:628`/`650` → the real
  error is masked by a `NameError`.
- `MDE.py:652-657` returns `None` (no raise) when the initial status insert fails, so the blob
  trigger reports success.
- `batch_size_sql` is only used to compute `no_of_batches`; the Database path actually batches on
  `batch_size` (`MDE.py:784-787` vs `797, 825`).
- `blob_dtls["input_file_path"]` / `["output_file_path"]` are read at `MDE.py:621-622` and never
  used; `output_file_path` is also built in the trigger (`function_app.py:305`) for nothing.
- The input blob is downloaded twice (`MDE.py:531` inside `Validation`, again at `MDE.py:665`).
- `_fetch_mde_output_url_map` swallows all SharePoint errors and returns `{}` (`mde.py:130-132`),
  so `view_file` silently blanks out.
- `mde_delete_code` accepts `user_id` but never uses it (`mde.py:241`) — any authenticated caller
  can delete any run. **Report only.**
- `_MDE_STATUS_MSG_KEYWORD_MAP` has one entry; everything else falls back to "text before the
  first colon" (`mde.py:101-103, 143-144`).

## How to test it
There is **no automated test path** — the repo contains no test files or test runner (the only
`*test*` hits are inside `az_ai_search/venv`). Manual loop:
1. `POST /sca-api/mde_run` with `{run_name, dataset_type, extraction_type}`.
2. Watch `private.mde_file_status_tracking.process_status` / `status_msg` for the percentage ticks.
3. Confirm the answered workbook lands in `MDE_AZURE_CONTAINER_OUTPUT` and in
   `Data-Output/Mass-Data-Extraction`.
4. `GET /sca-api/mde_list`, then `POST /sca-api/mde_delete` to clean up.
Local-only shortcut: upload a workbook straight into the input container **after** inserting a
matching `mde_file_status_tracking` row, otherwise the trigger exits at `function_app.py:311`.

## Extra: is MDE output written back to SharePoint or blob, and is the path user-controlled?
**Both.** Blob: output container, blob name identical to the input blob name
(`MDE.py:1089-1093`). SharePoint: `Data-Output/Mass-Data-Extraction/<file_name>` via
`upload_to_sharepoint` (`MDE.py:1121-1129`).

Path-traversal assessment (report only):
- `SharePointGraphClient.upload_file` interpolates the name straight into the Graph drive path —
  `upload_path = f"{drive_path}/{file_name}"` (`common.py:230-231`) — with **no sanitization at
  that layer**.
- The name passed in is `blob_dtls["file_name"]`, which comes from the **blob trigger path**
  (`function_app.py:302`), not from the DB row.
- The effective control is `_safe_filename` (`mde.py:24-27`) on the API path: `/`, `\`, `.` and
  `..` are all replaced with `_`, so an API-initiated `run_name` cannot escape the folder.
- Residual exposure: anything that can write directly to `MDE_AZURE_CONTAINER_INPUT` under a
  nested blob name (e.g. `sub/dir/x.xlsx`) would carry that subpath into both the output blob name
  and the SharePoint upload path — but only if a `mde_file_status_tracking` row exists with that
  exact name (`function_app.py:308-313`), which the API never creates. So the risk is bounded by
  write access to the input container, not by HTTP input.
