# Classification & Taxonomy

## Purpose
Assigns a 3-level taxonomy category to every row of a customer spend/line-item file. Three
cooperating pipelines: **Taxonomy** (LLM-generate a description per customer category, index it in
AI Search), **Classification** (describe each input row, retrieve candidates, score them, write
Level 1/2/3 back), **Evaluation** (scikit-learn metrics comparing a reference column against a
predicted column). Driven entirely from SharePoint — there are no HTTP routes.

## Entry points (all in `data_ingestion/function_app.py`)
| Kind | Function | Line | Gate |
|---|---|---|---|
| Timer | `Classification_SharePoint_Blob_Sync_TimerTrigger` | `338-339` | `Config.schedule_classification_sync` (env `Schedule_Classification_Sync`, `utils/common.py:357`) |
| Blob | `Classification_Taxonomy_BlobTrigger` | `357-358` | path `{taxonomy_input_container}/{name}` |
| Blob | `Classification_Evaluation_BlobTrigger` | `379-380` | path `{evaluation_input_container}/{name}` |
| Blob | `Classification_BlobTrigger` | `401-402` | path `{classification_input_container}/{name}` |
| Timer | `Classification_SharePoint_Status_TimerTrigger` | `422-423` | `Config.schedule_classification_status_sync` (env `Schedule_Classification_Status_Sync`, `common.py:358`) |

All blob triggers use connection `AzureWebJobsStorage`. No Flask route reaches this subsystem.
## Flow
**A. SharePoint → blob sync** (`processes/classification_sharepoint_sync.py`)
`class_taxo_sharepoint` (`:659`) → `config_validation` (`:56`) downloads
`Data-Input/Classification-Taxonomy-Trigger.xlsx` (`:61`); the workbook must have exactly 3 sheets
with exact columns (`:81-107`). Per-row checks cover required values, extension whitelist
(`.csv`/`.xlsx`; `.xlsx` only for evaluation, `:132-134`), presence in the matching SharePoint
folder, and duplicates (`:139-295`). `check_file_in_db` (`:16-41`) skips anything already
`Completed`/`Failed`/`In Progress`. Then `taxonomy_files_upload` (`:356`),
`classification_files_upload` (`:564`, parquet conversion at `:536`), `evaluation_files_upload`
(`:447`) — each validates, writes a status row, and uploads to its input container.

**B. Taxonomy** (`classification_taxonomy.py:280 process_taxonomy_files`)
`taxonomy_validation` (`:122`) → skip if `Completed`/`Failed` (`:317`) → per-row
`taxonomy_descriptions` LLM call batched at 50 (`:400-412`) → merge (`:418-437`) →
`create_or_update_taxonomy_index` (`:167`) → `data_to_insert` embeds each description (`:259`) →
`upload_docs_in_index` via `SearchIndexingBufferedSender` in sub-batches of 50 (`:247`) → write
`<name>.xlsx` to the taxonomy output container (`:480`) → `upload_blob_to_sharepoint` (`:41, :482`)
→ `Completed`.

**C. Classification** (`classification.py:394 process_classification_files`)
DB lookup of `taxonomy_filename` + `column_headers` (`:424`) → status gating (`:439-452`) →
parquet-only check (`:455`) → mapped taxonomy must be `Completed` (`:460-464`) → download the
taxonomy output xlsx as the CDB (`:470-475`) → `validate_classification` (`:372`) → dedupe on
`required_cols` (`:516-519`) → per batch of `CLASSIFICATION_BATCH_SIZE`, thread-pool
`Classification_DefinitionGeneration` (`:247`): early-out when all selected columns are empty
(`:252-259`); LLM-generate a `Description` (`:265-287`); if `is_AI_search`,
`aisearch_taxonomy_chunks` retrieves top-k categories filtered by `file_name eq '<taxonomy>.xlsx'`
(`:204-245`), else the whole CDB dict is used; `Classification_CategoryGeneration` (`:125`) scores
candidates under a `json_schema` response format (`:151-173`); `compute_classification_metrics`
(`:90`) picks top-1, computes `top_spread`, keeps `TOP_N_ALTERNATIVES` alternates. Then join
Level 1/2 on a lowercased category key (`:544-551`), re-join to the full input on `required_cols`
preserving row order (`:580-585`), parquet → xlsx (`:343`) → output container → SharePoint (`:590`)
→ `Completed` (`:591-596`).

**D. Evaluation** (`classification_evaluation.py:51`) — `Evaluation_Validation` (`:21`) → sklearn
overall + per-class metrics (`:112-152`) → 3-sheet xlsx → output container (`:172-175`) →
SharePoint (`:179`) → `Completed`. **E. Status publication**
(`classification_status_tracker.py:163`) — reads the three status tables and writes
`Classification-Taxonomy-Status.xlsx` to `SHAREPOINT_OUTPUT_FOLDER` (`:172-210`).

## External services
- **Azure OpenAI chat** — `Config.call_llm`, `model=Config.GPT_Model` (env `GPT_MODEL`),
  `reasoning_effort=Config.Reasoning_Medium`, `feature="classification"`, `sub_feature ∈
  {taxonomy_description_gen, definition_generation, category_generation}`
  (`classification_taxonomy.py:72-78`, `classification.py:145-150, 273-279`). **No timeout**
  (`common.py:437-442`); hand-rolled `max_retries=5` + `2**n` backoff on `RateLimitError` only
  (`classification.py:190-194, 332-336`, `classification_taxonomy.py:109-113`). Embeddings come
  from `processes.ingestion_unstructured.generate_embeddings` (`classification.py:12`).
- **Azure AI Search** — index `Config.taxonomy_index` (env `TAXONOMY_INDEX_NAME`, `common.py:365`),
  created/updated in code (`classification_taxonomy.py:167-244`): vector dims **3072**, HNSW
  `m=4 / ef_construction=400 / ef_search=500`, cosine; semantic config `my-semantic-config`
  (`common.py:302`); profile `my-vector-config`. Queries retry 3× then return `[]` (`:214-245`).
- **Blob** — see Config below. **SharePoint (Graph)** — `Data-Input|Data-Output` × `Classification`,
  `Taxonomy`, `Classification-Evaluation` (`common.py:332-337`) plus the trigger/status workbooks.
  **Postgres** — `private.taxonomy_status`, `private.classification_status`,
  `private.classification_evaluation_status` (`common.py:375`, `db_manager.py:846-847`).

## Storage
Containers and tables as above. Taxonomy output blob is always `<taxonomy_name>.xlsx`
(`classification_taxonomy.py:287`) and that same string is the AI Search `file_name` filter value
(`classification.py:212, 469, 526`); sheet `Taxonomy Output` (`:379, 449`). Classification output blob
is the input parquet name with `.parquet → .xlsx` (`classification.py:587`), sheet
`Classification Output` (`:354`). Index doc id = `sanitize_key(f"{output_blob}_{i+1}")` (`:264`).

## Status vocabulary
- Table `status`: `In Progress`, `Completed`, `Failed`, `Skipped` (`Status` enum,
  `data_ingestion/utils/db_manager.py:13-21`; the sync module also writes the bare literals
  `"Failed"` / `"Skipped"`, e.g. `classification_sharepoint_sync.py:168, 174, 178, 182, 188`).
- `status_msg` literals: `"File Process Started"`, `"File Processed Successfully"`,
  `"Missing required Column Value: …"`, `"Invalid file type — only .csv or .xlsx allowed"`,
  `"<X> file not present in <folder>"`, `"Duplicate filename — skipped"`, raw exception text.
- Cell-level sentinels written into the output workbook (`classification.py:130, 255-256, 281-282,
  291-292`, `classification_taxonomy.py:81, 87`): `"Due to technical issues record was not
  classified"`, `"…classification description have not been generated"`, `"Due to missing data in
  User created columns selection record description was not generated"`, `"…record was not
  classified"`, `"Due to technical issues taxonomy description have not been generated"`.

## Config / feature flags
- Env (`data_ingestion/utils/common.py`): `Schedule_Classification_Sync`,
  `Schedule_Classification_Status_Sync` (`:357-358`); `CLASSIFICATION_CONTAINER_INPUT/OUTPUT`
  (`:359-360`), `TAXONOMY_CONTAINER_INPUT/OUTPUT` (`:367-368`),
  `CLASSIFICATION_EVALUATION_CONTAINER_INPUT/OUTPUT` (`:373-374`); `CLASSIFICATION_BATCH_SIZE` (`:361`,
  int with no default → import fails if unset); `TAXONOMY_INDEX_NAME` (`:365`); `TAXONOMY_SEARCH_TOP_K`
  (`:366`, aliased to `TOP_N_CATEGORY` `:370`).
- Hardcoded: `TOP_N_ALTERNATIVES = 1` (`:362`), `taxonomy_batchsize = 50` (`:369`).
- `is_AI_search` is a **function default**, not config (`classification.py:394`,
  `classification_taxonomy.py:280`) — switching to in-prompt full-dictionary mode needs a code edit.

## Prompt inventory (`data_ingestion/processes/prompts.py`, 534 lines)
**25 module-level prompt strings**, plain `str` templates filled with `str.format()`. Grouped:

| Group | Prompts (line) | Consumed by |
|---|---|---|
| MDE faceted | `system_facet_prompt:1`, `user_facet_prompt:17` | `MDE.py:386-390` |
| MDE vector | `system_vector_prompt:25`, `user_vector_prompt:79` | `MDE.py:398-401` |
| MDE routing | `system_classification_prompt:88`, `user_classification_prompt:131` (faceted-vs-vector router — **not** spend classification) | `MDE.py:213-214` |
| MDE SQL gen | `system_SQLQuery_prompt:135`, `user_SQLQuery_prompt:171` | `MDE.py:144-145` |
| MDE DB answer | `system_db_prmpt:176` (sic — typo in name), `user_db_prompt:217` | `MDE.py:475-478` |
| MDE consistency | `system_summary_prompt:225`, `user_summary_prompt:253` | `MDE.py:568-571` |
| Ingestion chunk context | `tablechunk_system/user:259,280`, `textchunk_system/user:285,298`, `fulltext_system/user:304,321` | ingestion pipeline (out of scope) |
| **Classification description** | `system_classification_definition_prompt:326`, `user_classification_definition_prompt:339` | `classification.py:265-268` |
| **Classification category** | `system_classification_category_prompt:344`, `user_classification_category_prompt:368` | `classification.py:135-141` |
| **Taxonomy description** | `system_taxonomy_def_prompt:373`, `user_taxonomy_def_prompt:392` | `classification_taxonomy.py:65-66` |
| Soda | `system_soda_validation_prompt:397` | `soda_validation.py:26, 57` |

**Assembly**: always a two-element `[{"role":"system"},{"role":"user"}]` list built at the call site;
no prompt-builder module and no template registry.

**Untrusted content interpolated** (report only, no fix applied):
- `{data}` — a full dict of one customer spend row → `prompts.py:341`, filled at
  `classification.py:265`. **No delimiter.**
- `{master_dictionary}` — customer taxonomy rows (or AI Search hits) → `prompts.py:351`, filled at
  `classification.py:136`. **No delimiter, and it sits in the system message.**
- `{input_description}` — LLM-generated description → `prompts.py:370`. **No delimiter.**
- `{context}` — a taxonomy row dict → `prompts.py:394`, filled at `classification_taxonomy.py:66`.
  **No delimiter.**
- MDE prompts do wrap `{context}` in triple backticks (`prompts.py:20, 82, 220, 256`) but append the
  user question after a bare `Query:` (`:22, 84, 222`), and `{MetaData}` goes into the system
  message raw (`:139, 180`).

**No prompt marks interpolated content as untrusted, and none contains an instruction-injection
guard.** A crafted cell value in a customer taxonomy or spend file reaches the model as prompt
text. Reported only — not fixed.

## Canonical pattern for adding a taxonomy category
A category is **data, not code**:
1. Add a row (`Classification Level 1/2/3`, `Example`) to the customer's taxonomy `.xlsx`/`.csv` in
   `Data-Input/Taxonomy`. Only `Level 3` is mandatory; **extra columns are rejected**
   (`classification_taxonomy.py:143-148`); duplicates and blank Level-3 values fail (`:150-164`).
2. List the file in the `Taxonomy` sheet of `Classification-Taxonomy-Trigger.xlsx`.
3. Delete/reset the `private.taxonomy_status` row — `Completed`/`Failed` short-circuits the re-run
   (`classification_taxonomy.py:317-319`).
4. Wait for the sync timer; the taxonomy re-runs, the index is `merge_or_upload`-ed, and dependent
   classification files can then run.

To add a taxonomy *column*: `Taxonomy.Input_columns`/`Output_columns` (`db_manager.py:47-49`) plus
the merge-key list (`classification_taxonomy.py:417`) and the index field list (`:169-181`). To add
a classification output column: `classification.py:572-579` plus the dict returned by
`Classification_DefinitionGeneration`.

## Invariants
- The classification input blob **must** be `.parquet` (`classification.py:455`); the sync converts
  csv/xlsx and casts every column to string (`classification_sharepoint_sync.py:552`).
- A classification file only runs if its mapped taxonomy row is `Completed` (`:460-464`).
- Taxonomy output blob name == AI Search `file_name` filter value. Renaming either side makes the
  filter return `[]`, surfacing as `"Due to technical issues record was not classified"` on every
  row rather than as an error (`classification.py:212, 304-306`).
- Index doc ids are positional (`<file>.xlsx_<n>`), so re-running a shortened taxonomy leaves stale
  docs — there is no delete pass.
- `status` is the idempotence gate everywhere: `Completed`/`Failed` is never reprocessed; `Skipped`
  is promoted to `In Progress` (`classification.py:439-452`, `classification_taxonomy.py:317-331`).
- `column_headers` (JSON in `classification_status`) is both the LLM input column set and the join
  key used to fan results back to all rows (`classification.py:429, 517, 582`).

## Known rough edges
- Bare `except: raise` in `safe_close`/`safe_delete` (`classification.py:34-35, 51-52`); `:340-341`
  builds `msg` then discards it and `raise Exception(e)` drops it; `:600-609` has
  `if Failed: … raise` / `else: raise` — both branches raise.
- Commented-out duplicate-in-blob checks (`classification_sharepoint_sync.py:368-371, 580-584`) and
  a commented-out alternatives assignment (`classification.py:312`); `seen_class` reused for both
  the classification and the evaluation loop (`classification_sharepoint_sync.py:137, 241`).
- **Silent swallowing**: `load_sharepoint_folder_files` returns `{}` on any error (`:51-53`), so a
  transient Graph failure marks every file "not present in …" → `Skipped`; `check_file_in_db`
  replaces the original exception with a generic message (`:40-41`); `aisearch_taxonomy_chunks`
  returns `[]` after 3 failures (`classification.py:244-245`), surfacing as a "not classified"
  sentinel rather than a failure.
- `_prepare_classification_evaluation_df` lacks the `expected_cols` guard its two siblings have
  (`classification_status_tracker.py:153-161`); `classification_taxonomy.py:27` imports
  `extract_value` from `processes.MDE` for one 3-line helper; duplicate `import pandas as pd` on
  `classification_evaluation.py:1`; generic `raise Exception("Processing completed. …")` messages
  hide the cause (`classification_taxonomy.py:58, 244, 257, 278`).

## How to test it
**No automated test path exists** (no test files or runner in the repo). Manual: put a taxonomy file
in `Data-Input/Taxonomy` and a spend file in `Data-Input/Classification`, add rows to
`Classification-Taxonomy-Trigger.xlsx`, wait for `Schedule_Classification_Sync`, then watch
`private.taxonomy_status` → `private.classification_status` and check the output containers plus
`Data-Output/*` (the status workbook is refreshed by the second timer). Faster loop: insert the
`classification_status` row yourself and upload a `.parquet` straight to
`CLASSIFICATION_CONTAINER_INPUT` — the trigger fails fast without a matching DB row
(`classification.py:427-433`).
