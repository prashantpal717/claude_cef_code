# Module: Document Ingestion (`data_ingestion` Function App)

Repo root: `C:\Users\prashant.kumar.pal\SuperChargedAnalytics\Supercharged_Code\SCA.Functions`
All `path:line` below are relative to that root. Read-only inventory; nothing in the product repo was modified.
Chunking/embedding/indexing and metadata internals are covered by separate module docs — only stage boundaries appear here.

## 1. Triggers / entry points

| Trigger | Kind | Wiring |
|---|---|---|
| `Ingestion_SharePoint_Blob_Sync_TimerTrigger` | timer, cron from env `Schedule_Ingestion_Sync` | `data_ingestion/function_app.py:16`; env read at `data_ingestion/utils/common.py:340` |
| `Ingestion_SharePoint_Blob_Sync_QueueTrigger` | queue `Schedule_Ingestion_Queue` | `function_app.py:80`; runs `processes.sharepoint()` at `function_app.py:108` |
| `Ingestion_File_Processing_QueueTrigger` | queue `FILE_PROCESSING_QUEUE_NAME` (default literal `file-processing-queue`) | `function_app.py:123`; env default at `utils/common.py:381` |
| `Ingestion_File_Processing_QueueTrigger_Poison` | `<queue>-poison` | `function_app.py:215` |
| `Ingestion_Soda_Validation_QueueTrigger` | queue `SODA_VALIDATION_QUEUE_NAME` | `function_app.py:270` |

The timer never ingests directly: it clears stale rows, checks `ingestion_deletion_in_progress()`, then enqueues (`function_app.py:38,49,65`).
Per-file work is dispatched by `type` ∈ `structured|unstructured|metadata|delete` (`function_app.py:146,191-198`).
Alternate (non-timer) entry: API `/TriggerIngestion` enqueues the same ingestion queue (`az_ai_search/endpoints/sca_api.py:188`); `/DeleteFile` enqueues `type=delete` (`az_ai_search/endpoints/sca_api.py:229`).

## 2. Stage sequence (unstructured, the main path)

1. **Discover** — Graph API listing of SharePoint folders/files: `processes/ingestion_sharepoint_sync.py:535,538` → `collect_sharepoint_folders`/`collect_sharepoint_files` (`:41,479`).
2. **Download + validate** — `download_file_from_sharepoint` to a `NamedTemporaryFile` (`:45,52`); per-extension emptiness/encryption checks (`:62-203`).
3. **Land in blob** — upload to `struct_blob`/`unstruct_blob` (`:382-385`), then enqueue `structured`/`unstructured` (`:389-390`, helper `:20`).
4. **Per-file processing** — `process_unstructured_file` (`processes/ingestion_unstructured.py:1155`) or `process_structured_file` (`processes/ingestion_structured.py:462`).
5. **Format conversion** — `libreoffice.convert_file_to_pdf` for `doc/docx/pptx` (`ingestion_unstructured.py:889-905`; `Config.CONVERT_TO_PDF_EXTENSIONS` at `utils/common.py:396`).
6. **OCR** — Document Intelligence `prebuilt-layout` (`ingestion_unstructured.py:921-922`).
7. **PII redaction** — applied to OCR output: table cells `:961-962`, page text `:990-992`.
8. **Summary → chunk → context → embed** — `process_blob` (`:743`): `get_summary_file_text` `:807`, `split_text_with_retry` `:813`, `generate_embeddings` `:754`, `generate_context` `:781`.
9. **Write JSONL artefact** — `save_results_to_blob` (`:1000`, impl `:683`).
10. **Index** — `index_processing` (`:1177`, impl `:1009`) → `create_search_index` `:1066` → `index_json_to_search` `:1126,1143`.

SDK note: SharePoint uses **msgraph-sdk** (`GraphServiceClient`, `utils/common.py:11,608`); `msal` is not a dependency (`data_ingestion/requirements.txt:27`).
SharePoint settings are env-var driven: `SHAREPOINT_URL`, `SHAREPOINT_SITE_PATH`, `SHAREPOINT_FOLDER_PATH` (`utils/common.py:326-328`); the ingestion folder is a derived literal `"<SHAREPOINT_FOLDER_PATH>/Data-Input/Ingestion"` (`utils/common.py:329,331`). Credentials are Key Vault secret *names* held in `SHAREPOINT_TenantId`/`SHAREPOINT_ClientId`/`SHAREPOINT_ClientSecret` (`utils/common.py:323-325`, resolved `:597-599`).

## 3. Containers (landing + artefacts)

No container name is a literal in code — all are env-var driven (`utils/common.py:341-343`):

| Purpose | Config attribute | Env var |
|---|---|---|
| Structured (Excel/CSV/Parquet) input | `structured_container` | `DB_CONTAINER_INPUT` |
| Unstructured raw input | `unstructured_input_container` | `AZURE_CONTAINER_INPUT` |
| JSONL output artefacts | `unstructured_json_container` | `AZURE_CONTAINER_OUTPUT` |
| Search index name | `unstructured_index` | `INDEX_NAME` |

## 4. Format conversion and shell-out (report only)

`utils/libreoffice.py` resolves `soffice` (`:6`), **installs LibreOffice at runtime via `apt-get update` + `apt-get install -y libreoffice` on Linux** (`:43-44`, invoked at `ingestion_sharepoint_sync.py:526` and `ingestion_unstructured.py:891`), and converts to PDF with `soffice --headless --convert-to pdf --outdir <dir> <input>` (`:64-73`). A second shell-out converts legacy `.doc` → `.docx` (`ingestion_sharepoint_sync.py:130-143`).

- **User-controlled value reaching a shell command: yes, partially.** `convert_file_to_pdf` receives `os.path.join(tmpdir, os.path.basename(blob_name))` (`ingestion_unstructured.py:894`), and the blob name originates from the SharePoint file name. `basename()` blocks traversal, and every call uses argv-list form with no `shell=True` anywhere in `data_ingestion`, so there is no shell-metacharacter injection — the residual surface is *argument* injection (a file named e.g. `-foo.docx` would be parsed as a soffice option).
- The `.doc` conversion path passes only tempfile-generated paths (`ingestion_sharepoint_sync.py:132,137-138`) — not user-controlled.

## 5. OCR

- Client: `DocumentIntelligenceClient` with `AzureKeyCredential(Config.get_secret("AZURE-FORM-RECOGNIZER-KEY"))`, endpoint env `AZURE_FORM_RECOGNIZER_ENDPOINT` (`utils/common.py:298,555-559`).
- Call: `begin_analyze_document("prebuilt-layout", document_stream)` then `poller.result()` (`ingestion_unstructured.py:921-922`).
- Extracted: page text (lines, falling back to words), per-page char offsets, tables (header/data cells), key-value pairs, selection marks (`:909-988`).
- **Retry/timeout policy: none.** No explicit retry loop, no `timeout=` on the poller; only SDK defaults. This is the one external call in the pipeline with no bespoke retry.

## 6. PII redaction — mechanism and ordering

- **Service**: `azure-ai-textanalytics` `TextAnalyticsClient.recognize_pii_entities(docs, language="en")` (`ingestion_unstructured.py:120`; client factory `utils/common.py:667-672`, key `AZURE-TEXT-ANALYTICS-KEY`).
- **Mechanism**: detected entities in `TARGET_PII = {Person, USPhoneNumber, Email}` (`:69-73`) are overwritten **with spaces of equal length** (`redact_with_spaces`, `:136-138`; applied `:155-157`), preserving character offsets/layout. A regex fallback then blanks phone numbers and emails the same way (`:76-83,160-161`). **No placeholder token is inserted** — no `[Hidden]`, `[Blank]`, or `XXX` string exists anywhere in the non-vendor code, and no prompt in `processes/prompts.py` mentions PII or redaction.
- **Ordering**: redaction runs strictly **on Document Intelligence output**, after `poller.result()` — table cells at `:961-962`, page text at `:990-992` — and therefore before summarisation, chunking, embedding, and indexing (`:997-1000`, `:1177`).
- **Gate**: `is_create_pii = Config.is_PII_TextRedaction` (`:39`), from env `IS_PII_TEXT_REDACTION` (`utils/common.py:346`).
- **Retry**: `MAX_RETRIES=5`; HTTP 429 honours `Retry-After` plus jitter, other errors use exponential backoff `2**attempt` (`:87,116-134`). Input is word-safe chunked to `MAX_LEN=5120` chars, batched `MAX_DOCS_PER_REQUEST=10` (`:85-86,99-114,143`).

## 7. Intermediate artefact (JSONL)

Written as an **append blob**, one JSON object per line, batches of 100 (`ingestion_unstructured.py:683-702`), to the `AZURE_CONTAINER_OUTPUT` container, blob name `f"{basename(file_name)}.jsonl"` — the source extension is retained, e.g. `report.pdf.jsonl` (`:1158`).

- Text doc keys: `id`, `file_name`, `title`, `container`, `text`, `page_number`, `file_name_embeddings`, `title_embeddings`, `text_embeddings`, `context`, `context_embeddings` (`:763-784`).
- Table doc keys: `id`, `text`, `text_embeddings` + base doc `file_name`, `file_name_embeddings`, `container`, `page_number`, `context`, `context_embeddings` (`:530-536,616-620,794-798`) — note table docs carry **no `title`/`title_embeddings`**.
- The working `index` key is sorted on and dropped before persistence (`:837-841,855-859`).
- At index time each line gains `file_path` (from `private.di_file_status_tracking.file_url`) and the active metadata columns (`:1117-1122,1136`). Metadata origin: `private.metadata` `structure`/`data` (`:1026-1054`) — see the metadata module doc.

## 8. Status tracking

- Primary table `private.di_file_status_tracking`, via `track_file_ingestion_status` / `update_file_ingestion_status` (`utils/db_manager.py:91,175`) and deleted at `:235`.
- Decorator `utils/status_tracker.py:6` `track_status(...)` writes IN_PROGRESS before the call, COMPLETED after (only when `is_track_completed=True`), FAILED on exception then re-raises (`:59-94`). Applied to `analyze_pdf` (step `"OCR Processing"`, `ingestion_unstructured.py:864-868`) and `index_processing` (step `"File Ingestion"`, `is_track_completed=True`, `:1004-1008`).
- **Status vocabulary** — `Status` enum, `utils/db_manager.py:13-21`: `Success`, `Failed`, `In Progress`, `Pending`, `Completed`, `Partially Succeeded`, `Skipped`, `Delete`.
- Status *messages* (free text, not statuses): `"File Processing Started"` (`ingestion_sharepoint_sync.py:377`), `"<step> In Progress|Completed Successfully|Failed - <err>"` (`status_tracker.py:50-55`), `"Deletion In Progress"` (`delete_file.py:86`), `"Deletion Failed"` (`delete_file.py:207`, `db_manager.py:724`).
- Secondary tables: `private.deletion_status` per deletion step (`db_manager.py:560,575`; statuses written as raw strings `In Progress`/`Completed`/`Skipped`/`Failed`, `delete_file.py:27,36,45,49,55`) and `private.file_enqueue_tracking` for cross-instance slot claiming with values `Pending` → `In Progress` (`db_manager.py:620,643,665`).

## 9. Structured vs unstructured routing

Routing is purely by file extension, decided once at sync time (`ingestion_sharepoint_sync.py:332,389`):
`STRUCTURED_EXTENSIONS = ['csv','xlsx','parquet','xls']`, `UNSTRUCTURED_EXTENSIONS = ['pdf','docx','pptx','doc']` (`utils/common.py:394-395`); anything else is recorded `Skipped` (`ingestion_sharepoint_sync.py:295-307`).

- **Structured** (`processes/ingestion_structured.py:462`): streams the blob in `_CHUNK_SIZE` row chunks (`:12,138,150,183,214`), creates a PostgreSQL table per sheet/file (`:50,409`), coerces types (`:255`), and dedup-inserts server-side with `COPY` into a TEMP table + `EXCEPT` (`:291-350`). Terminal status is `Completed` / `Partially Succeeded` / `Failed` per sheet outcome (`:624-640`). On success it dispatches Soda validation (`:645-649,669`). **No OCR, no PII, no chunking, no embeddings, no search index.**
- **Unstructured**: OCR → PII → JSONL → chunk/embed → AI Search, as in section 2.

## 10. Deletion (`processes/delete_file.py:59`)

Per-step, each tracked in `private.deletion_status` via `_run_step` (`:13`): SharePoint file(s) under the ingestion folder (`:94`, impl `utils/blob_processing.py:56`); then for **unstructured** — raw input blob (`:101`), JSONL output blobs by stem prefix (`:107`), and AI Search documents filtered `file_name eq '<name>'` with quote-escaping (`:113`, impl `blob_processing.py:35-53`); for **structured** — derives table names from CSV/Parquet stem or Excel sheet names (`:120-136`), drops DB tables **first** and only deletes the blob afterwards so a failed drop leaves the blob for retry (`:157-186`). Finally the `di_file_status_tracking` rows are deleted when no step failed (`:191-197`), else status stays `Delete` with msg `"Deletion Failed"` (`:203-208`).

## 11. Feature flags / gates

| Gate | Env var | Evidence |
|---|---|---|
| PII redaction on/off | `IS_PII_TEXT_REDACTION` | `utils/common.py:346`; used `ingestion_unstructured.py:39,961,990` |
| Create structured tables | `DB_IS_CREATE_TABLE` | `utils/common.py:345`; used `ingestion_structured.py:9,409` |
| Concurrency cap | `MAX_PARALLEL_FILES` (default 3) | `utils/common.py:382`; used `function_app.py:174` |
| Soda dispatch (queue name truthiness) | `SODA_VALIDATION_QUEUE_NAME` | `utils/common.py:379`; gate `ingestion_structured.py:645` |
| Structured chunk rows | `STRUCTURED_CHUNK_SIZE` (default 50000) | `ingestion_structured.py:12` |
| Sync cadence | `Schedule_Ingestion_Sync` | `utils/common.py:340`; `function_app.py:16` |
| Queue names | `Schedule_Ingestion_Queue`, `FILE_PROCESSING_QUEUE_NAME` | `utils/common.py:378,381` |

Implicit skip-gates: existing JSONL output short-circuits reprocessing (`ingestion_unstructured.py:1161-1163`); a same-named blob already in the container skips re-upload (`ingestion_sharepoint_sync.py:336-346`); duplicate file names across SharePoint folders are skipped wholesale (`:310-329`).

**Flag-parsing defect:** both boolean flags use `bool(os.getenv(...))` (`utils/common.py:345-346`), so any non-empty value — including `"false"` or `"0"` — evaluates to `True`. The only way to disable PII redaction is to unset or blank the variable.

## 12. Retry / backoff / timeout policy

| Call | Policy | Evidence |
|---|---|---|
| SharePoint Graph download | 5 attempts, fixed 30 s sleep (`TIMEOUT_DOWNLOAD`) | `utils/common.py:319-321,111-125` |
| SharePoint Graph list/props/upload | 5 attempts, fixed 5 s sleep (`TIMEOUT`) | `utils/common.py:94-109,147-160,190-195` |
| Document Intelligence | **none** | `ingestion_unstructured.py:921-922` |
| Language Service PII | 5 attempts, `Retry-After` + jitter on 429, else exponential | `ingestion_unstructured.py:116-134` |
| Embeddings | 5 attempts, exponential — **only** on `RateLimitError` | `ingestion_unstructured.py:381-396` |
| LLM summary / context / title | 5 attempts, exponential on `RateLimitError` | `:430-451,478-501,629-665` |
| Semantic splitter | 5 attempts + threshold decay, then recursive-splitter fallback | `:337-378` |
| AI Search upload | none (batch of 50, results counted) | `:316-332` |
| Queue slot contention | re-enqueue with 30 s visibility delay; poison queue marks `Failed` | `function_app.py:180-187,215-264` |

## 13. Temp-file handling (report only)

- `analyze_pdf` conversion uses `tempfile.TemporaryDirectory()` as a context manager — cleaned on success *and* failure (`ingestion_unstructured.py:893`).
- `.doc` → `.docx` conversion removes the converted sibling in a `finally` (`ingestion_sharepoint_sync.py:165-167`).
- `process_file` removes the downloaded temp in a `finally` and there is a final sweep of `temp_files` (`ingestion_sharepoint_sync.py:417-425,444-450`) — so both paths are covered.
- Parquet `SpooledTemporaryFile` is closed in the generator's `finally` and on constructor failure (`ingestion_structured.py:163-178`).
- Asymmetry: inside `download_file_from_sharepoint`, the `EncryptedFileException` and generic-`Exception` handlers delete the temp file but the `CustomException` (→ `Skipped`) handler does not (`ingestion_sharepoint_sync.py:205-224`); it relies on the caller's `finally`. Those handlers also call `os.path.exists(tmp_file_path)` when the value can still be `None`, raising `TypeError` that is swallowed into a warning (`:212,221`).

## 14. Canonical patterns

- **New ingestion stage**: add a function in `data_ingestion/processes/`, decorate it with `@status_tracker.track_status(processing_step="<Name>", file_name_extractor=lambda ..., is_track_completed=<bool>)` (`utils/status_tracker.py:6`; examples `ingestion_unstructured.py:864,1004`), export it from `processes/__init__.py`, and call it in order inside `process_unstructured_file` (`ingestion_unstructured.py:1172,1177`). If it needs its own trigger, add the trigger in `function_app.py` and a new `type` branch in the dispatcher (`function_app.py:146,191-198`).
- **New status value**: add a member to `Status` in `utils/db_manager.py:13-21` and pass `Status.X.value` to `update_file_ingestion_status` / `track_file_ingestion_status` — never a bare string.

## 15. Deviations from the dominant pattern

- `process_unstructured_file` and `process_structured_file` both **swallow their top-level exception without re-raising** (`ingestion_unstructured.py:1181-1183`; `ingestion_structured.py:660-662`), so the queue trigger sees success and the poison-queue/retry path never fires for these two — the DB row is the only failure signal.
- `delete_file.py` writes raw status strings instead of the `Status` enum (`:27,36,45,49,55`).
- `process_structured_file` does its status writes inline rather than via the `track_status` decorator (`ingestion_structured.py:488,634,652`).
- `ThreadPoolExecutor(max_workers=1)` under a "Process files in parallel" comment — the sync loop is effectively serial (`ingestion_sharepoint_sync.py:427-428`).
- Metadata re-index reuses the ingestion stage: a detected file-path change re-runs `index_processing` over `<name>.jsonl` in batches of 30 (`ingestion_sharepoint_sync.py:437-440,506-521`).
- `blob_processing.delete_blobs_by_prefix` deletes only the *first* prefix match despite listing all (`utils/blob_processing.py:28-32`).

## 16. Claim verdicts

- Flow "SharePoint `Data-Input/Ingestion` → Blob → DI OCR → Language Service PII → JSON/JSONL → chunking → embeddings → AI Search": **CONFIRMED** (section 2). One correction: the artefact is JSONL only (append blob), never plain JSON, and PII redaction sits *between* OCR and chunking, not before OCR.
- Containers `1-raw-input` / `1-json-output` / `1-excel-input` vs `generic-*`: **UNVERIFIABLE-FROM-CODE.** No container literal exists in the Python source; all three come from `AZURE_CONTAINER_INPUT`, `AZURE_CONTAINER_OUTPUT`, `DB_CONTAINER_INPUT` (`utils/common.py:341-343`), so the real names are per-environment deployment settings. The only literal container defaults in code are unrelated (`FILE_PROCESSING_QUEUE_NAME` → `file-processing-queue`, `utils/common.py:381`).
- "Language Service blanks entities" vs "the GPT replaces them with `[Hidden]`/`[Blank]`/`XXX`": **first claim CONFIRMED, second REFUTED.** Azure `recognize_pii_entities` results drive an equal-length space overwrite plus a regex fallback (`ingestion_unstructured.py:136-138,155-161`); no placeholder literal and no redaction instruction exists in `processes/prompts.py` or anywhere else in the non-vendor tree.
- "Redaction before OCR" vs "applied to OCR output": **applied to OCR output — the second claim is CONFIRMED, the first REFUTED** (`ingestion_unstructured.py:921-922` then `:961-962,990-992`).
- `SHAREPOINT_SYNC_SCHEDULE = 0 */30 * * * *`: **REFUTED as a name.** The code reads `Schedule_Ingestion_Sync` (`utils/common.py:340`, consumed `function_app.py:16`); no `SHAREPOINT_SYNC_SCHEDULE` identifier exists. The cron value is deployment config, not code.
- `Status_Timer = 0 */5 * * * *`: **REFUTED.** No function or setting named `Status_Timer` exists in either Function App. The three timers in `data_ingestion/function_app.py` are at `:16` (`Schedule_Ingestion_Sync`), `:338` (`Schedule_Classification_Sync`), `:422` (`Schedule_Classification_Status_Sync`); `az_ai_search` has one at `function_app.py:87` (`sp_highlight_cleanup_sync_schedule`).

## 17. Security observations (report only, nothing changed)

- Runtime `apt-get install -y libreoffice` inside the function host on every sync/OCR invocation (`utils/libreoffice.py:43-44`).
- User-derived file name reaches `subprocess.run` argv (no `shell=True` anywhere) — argument-injection surface only (`ingestion_unstructured.py:894` → `utils/libreoffice.py:64-73`).
- Structured ingestion builds DDL/DML by f-string interpolation of table and column names (`ingestion_structured.py:64,84,319-339`); mitigated because every name passes `normalize_name` → `re.sub(r'\W+','_')` (`:18`).
- OData filter injection in search deletion is mitigated by single-quote doubling (`utils/blob_processing.py:42-43`).
- Secrets are referenced only by Key Vault secret name in code (`AZURE-FORM-RECOGNIZER-KEY`, `AZURE-TEXT-ANALYTICS-KEY`, `AZURE-OPENAI-API-KEY`, `Storage-Connection`) at `utils/common.py:558,672,579` and `ingestion_unstructured.py:48`. No secret values were read or recorded.
- No file content in this repo attempted to instruct me; `processes/prompts.py` is product data and was searched, not followed.
