# Data flows

End to end, naming the actual containers, indexes, tables, and env vars **found in code**. Verified
at `05d92e21`.

**Read this first:** no container name, index name, model name, or cron schedule is a literal in
Python. Every one is read from an environment variable through a `Config` class. The values shown in
parentheses below come from `az_ai_search/local.settings.json` and are **this developer machine's
local values only** — deployed environments differ, and that is the whole point of the naming
scheme. Never hardcode one.

---

## Flow 1 — Ingestion (unstructured documents)

```
SharePoint  →  queue  →  blob  →  LibreOffice  →  OCR  →  PII redaction
     →  summary  →  semantic chunk  →  embeddings  →  JSONL  →  AI Search index
```

| # | Stage | Where | Storage / config |
|---|---|---|---|
| 1 | Timer fires, or `/TriggerIngestion` enqueues | `data_ingestion/function_app.py:16`, `:65`; API at `az_ai_search/endpoints/sca_api.py:188` | schedule from `Schedule_Ingestion_Sync`; queue from `Schedule_Ingestion_Queue` |
| 2 | Queue trigger runs `processes.sharepoint()` | `function_app.py:108` | `AzureWebJobsStorage` |
| 3 | Discover files over Microsoft Graph | `processes/ingestion_sharepoint_sync.py:535,538` | `SHAREPOINT_URL`, `SHAREPOINT_SITE_PATH`, `SHAREPOINT_FOLDER_PATH`, `SHAREPOINT_ClientId/ClientSecret/TenantId` (Key Vault secret **names**) |
| 4 | Download to tempfile; reject empty/encrypted | `ingestion_sharepoint_sync.py:45,62-203` | local temp |
| 5 | Upload to blob, enqueue `structured` or `unstructured` | `ingestion_sharepoint_sync.py:382-390` | `AZURE_CONTAINER_INPUT` (`2-raw-input`), `FILE_PROCESSING_QUEUE_NAME` |
| 6 | Dispatch by `type` | `function_app.py:191-198` | — |
| 7 | Convert doc/docx/pptx → PDF | `processes/ingestion_unstructured.py:889-905`, `utils/libreoffice.py` | subprocess; installs LibreOffice at invocation time |
| 8 | OCR with `prebuilt-layout` | `ingestion_unstructured.py:921-922` | `AZURE_FORM_RECOGNIZER_ENDPOINT`. **No timeout, no retry.** |
| 9 | **PII redaction of OCR output** | tables `:961`, text `:990`; engine `:120` | `AZURE_TEXT_ANALYTICS_ENDPOINT`, gated by `IS_PII_TEXT_REDACTION` |
| 10 | Summarise, chunk, embed | `:807`, `:813`, `:754`, `:781` | `GPT_MODEL`, `EMBEDDINGS_MODEL_Name`, `AZURE_OPENAI_*` |
| 11 | Append JSONL to blob | `:1000`, impl `:683` | `AZURE_CONTAINER_OUTPUT` (`2-json-output`) |
| 12 | Create index if absent, upload documents | `:1177` → `:1066`, `:1126` | `INDEX_NAME` (`2-dev-index`) |

### PII redaction — precisely

Azure Language Service `recognize_pii_entities` (`ingestion_unstructured.py:120`). Matched spans for
**only** `Person`, `USPhoneNumber`, and `Email` are overwritten with **equal-length spaces**
(`:136-138`, `:155-157`), with a regex fallback for phone and email (`:160-161`).

It runs **on OCR output** — after `poller.result()`, before chunking. It cannot run before OCR;
there is no text yet. The **raw un-redacted document remains in `AZURE_CONTAINER_INPUT`**; only
downstream artefacts are redacted.

### Chunking

Primary: LlamaIndex `SemanticSplitterNodeParser`, breakpoint percentile 95 stepping down to 60 on
retry (`:341-353`). Fallback after retries: LangChain `RecursiveCharacterTextSplitter` wrapped in
`LangchainNodeParser`, `chunk_size=2000` tokens, `chunk_overlap=250` (`:372`).

### Indexing

Index built at `ingestion_unstructured.py:262-295`: HNSW with cosine similarity, and a semantic
configuration literally named `"my-semantic-config"`. **`create_search_index` early-returns when the
index already exists** (`:203-206`), so a per-file call can never add a field to a live index — only
the explicit delete-and-recreate path in `/ApplyMetadata` can.

## Flow 2 — Ingestion (structured / tabular)

Diverges at step 6. Chunked stream → per-file PostgreSQL table → `EXCEPT`-based dedupe → Soda
validation dispatch (`processes/ingestion_structured.py:462`, `:291`, `:645`, `:669`). Source
workbooks land in `DB_CONTAINER_INPUT` (`1-excel-input` — note the mismatched environment prefix,
`OPEN-QUESTIONS.md` Q3). Table creation is gated on `DB_IS_CREATE_TABLE`.

## Flow 3 — Query and response (retrieval)

```
ChatGPT Action → APIM → handle_request (auth) → validate body
   → embed query → SearchClient → [semantic → hybrid → plain] → JSON chunks back
```

| # | Stage | Where |
|---|---|---|
| 1 | Auth gate | `az_ai_search/function_app.py:78-80`, `:43-52` |
| 2 | Body allow-list validation | `endpoints/index_search_multi_doc.py:18` |
| 3 | Embed the query | `:26` → `utils/common.py:577-580` |
| 4 | Build `SearchClient`, fetch live index schema | `:36-48` |
| 5 | Discover vector fields by EDM type; one `VectorizedQuery` each | `:54-57`, `:72` |
| 6 | Validate `refine` field **names** only, then concatenate verbatim | `:84-87`, `:99` |
| 7 | `search()` — hybrid if the caller asked, semantic rerank, `top=10` | `:94-103` |
| 8 | Degrade semantic → hybrid → plain on 429 or any error | `:107-144` |
| 9 | `json.dumps` results to the caller | `:147-158` |

**The flow ends here.** No LLM is called. Generation happens in the ChatGPT Action, outside this
repo. The only `chat.completions.create` in the codebase is the ingestion-time wrapper at
`data_ingestion/utils/common.py:451`.

`INDEX_NAME` is resolved server-side at module scope (`index_search_multi_doc.py:10`) and is never
read from the request body.

## Flow 4 — Metadata apply and view

**Apply** (user-triggered only, never on ingest):

```
/ApplyMetadata → validate workbook → enqueue {"type":"metadata"} → worker merge
   → persist snapshot → delete + recreate index → reindex
```

`sca_api.py:347` → validation `utils/metadata_validation.py` → enqueue `sca_api.py:396-401` →
dispatch `data_ingestion/function_app.py:195-196` → merge `processes/metadata_processing.py:296-341`
→ persist `:386-407` → index delete/recreate `:461-467`.

Merge order: folder metadata resolves **deepest ancestor wins** (`:311-316`); the File sheet then
replaces the **entire** row (`:337-341`), so blank cells become `None` and erase folder-inherited
values. The result is written to `private.metadata.data` with `isrowactive` versioning — flip the
old row false, insert a new active row.

**View** (`/GetMetadataView`, `sca_api.py:458-476` → `utils/metadata_view.py`):

Takes **no request parameters**. Returns:

```
{ status, kpis: { ingested_files, with_metadata, without_metadata, last_updated },
  columns: ["Name", "Metadata", ...dynamic attribute names],
  data: [ { ...attribute keys always present, value null when unset } ] }
```

Both readers consume the **persisted** snapshot and never re-derive inheritance
(`metadata_view.py:32-38`, `ingestion_unstructured.py:1026-1054`). `Applied` / `Not Added` is derived
at read time (`metadata_view.py:55-56`, `:77-79`). KPIs are computed over the **unfiltered** set;
`last_updated` is the snapshot's global `createdon`, not per-file. No filter, search, sort, or
pagination parameter exists. No tenant predicate exists.

The snapshot is keyed by **bare file name**, so same-named files in different folders collide.

## Storage inventory

**Blob containers** (all env-driven): `AZURE_CONTAINER_INPUT`, `AZURE_CONTAINER_OUTPUT`,
`DB_CONTAINER_INPUT`, `MDE_AZURE_CONTAINER_INPUT`, `MDE_AZURE_CONTAINER_OUTPUT`,
`TAXONOMY_CONTAINER_INPUT/OUTPUT`, `CLASSIFICATION_CONTAINER_INPUT/OUTPUT`,
`CLASSIFICATION_EVALUATION_CONTAINER_INPUT/OUTPUT`.

**Queues:** `FILE_PROCESSING_QUEUE_NAME` (+ its `-poison` companion), `SODA_VALIDATION_QUEUE_NAME`,
plus the ingestion scheduling queue.

**Search indexes:** `INDEX_NAME`, `TAXONOMY_INDEX_NAME`.

**PostgreSQL tables** (schema `private` unless noted): `di_file_status_tracking`,
`mde_file_status_tracking`, `audit_trail`, `soda_llm_summary_results`, `data_validation_results`,
`deletion_status`, `file_enqueue_tracking`, `taxonomy_status`, `classification_status`,
`classification_evaluation_status`, `metadata`, `llm_audit_logs` (+ partitions), and per-file
`public.*` tables created by the structured path.

**No migration mechanism exists.** Tables are created by application code gated on
`DB_IS_CREATE_TABLE`. `audit_trail` has **no creation statement anywhere in the repo**.

## Status vocabulary

The ingestion `Status` enum (`data_ingestion/utils/db_manager.py:13-21`) has eight members:
`Success, Failed, In Progress, Pending, Completed, Partially Succeeded, Skipped, Delete`.

Other subsystems use **different, non-interchangeable** vocabularies — classification
`In Progress | Completed | Failed | Skipped`; MDE `In Progress | Completed | Failed`; Soda pipeline
lowercase `pending | running | completed | failed` with per-check `PASS | FAIL | WARN |
NOT_EVALUATED`; deletion uses raw strings rather than the enum.

**Metadata has no status vocabulary at all** — `Applied` / `Not Added` is derived, not stored.
