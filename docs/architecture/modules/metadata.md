# Metadata subsystem

Repo root: `C:\Users\prashant.kumar.pal\SuperChargedAnalytics\Supercharged_Code\SCA.Functions`
Paths below are relative to that root. Two Function Apps: `az_ai_search` (HTTP API) and `data_ingestion` (queue workers).

## A. Workbook parsing and validation

**Source of truth:** SharePoint workbook `Ingestion-Metadata.xlsx`, in the `Data-Input` folder.
- API side path: `Config.SHAREPOINT_METADATA_FILE_PATH` = `{SHAREPOINT_INPUT_FOLDER}/Ingestion-Metadata.xlsx` — `az_ai_search/utils/common.py:329`; consumed at `az_ai_search/endpoints/sca_api.py:367-368`.
- Worker side rebuilds the same path inline (does NOT reuse the constant) — `data_ingestion/processes/metadata_processing.py:67` and `:273`.
- Env vars involved (names only): `SHAREPOINT_FOLDER_PATH` (`az_ai_search/utils/common.py:323`), `INDEX_NAME` (`:342`). Folders derived at `:326`, `:328`. No blob container holds the workbook.
- Folder universe scanned from `Config.SHAREPOINT_INGESTION_FOLDER` — `metadata_processing.py:524`.

**There are TWO validators.** The API one gates the user; the worker one is a second, weaker, divergent pass.

### A1. API-time validator — `az_ai_search/utils/metadata_validation.py` (raw headers)
Sheet names: `"Folder metadata"` / `"File metadata"`, constants at `:32-33`; enforced as an exact set, case-insensitive, at `:214-223`.
Key columns: `"Folder name"` / `"File name"`, constants at `:34-35`; enforced at `:101-110` (called `:236-237`).

| Rule | Enforced? | Evidence |
|---|---|---|
| Workbook unreadable → Invalid Structure | yes | `:203-211` |
| Sheets must be exactly the two names | yes | `:214-223` |
| No blank/`Unnamed:` headers | yes | `:83-98`, called `:234-235` |
| Mandatory key column present | yes | `:101-110` |
| Attribute headers identical across sheets (same names, order, case) | yes | `:134-149`, gated `:242-243` |
| No duplicate key values (case-insensitive, blanks skipped) | yes | `:152-173`, called `:248-251` |
| Every `File name` matches an ingested file exactly (DB `private.di_file_status_tracking`) | yes | `:176-191`, called `:254-255` |
| Both sheets empty of attribute values → reject | yes | `:113-131`, called `:245` |
| Empty attribute cells allowed (metadata optional per file) | documented only, no rule | `:21-22` |
| Type checks | NOT done here | — |

Failure response: HTTP 200 with `{"status":"success","ingestion_running":null,"outcome":"validation_failed","validation":{"passed":false,"issues":[...]},"message":...}` — `sca_api.py:381-388`. Each issue is `{type, sheet, description}` plus optional `values` (`metadata_validation.py:168-173`, `:186-191`). Issue types: `"Invalid Structure"`, `"Column Mismatch"`, `"File Name Mismatch"`, `"Duplicate Records"` (`:39-42`). SharePoint download failure returns 502 (`sca_api.py:371-375`).

### A2. Apply-time validator — `data_ingestion/processes/metadata_processing.py:63-206` (normalized headers)
Headers are normalized first (`normalize_column_name` `:29-35`, `normalize_columns` `:38-60`, applied `:85-89`).
- Sheet-set check `:74-80`; mandatory normalized key columns `:94-103`.
- **Column mismatch is NOT rejected here** — the union of attribute columns is taken and the other sheet back-filled with `pd.NA` (`:108-116`). Directly contradicts rule A1's parity check.
- Duplicate folder names `:122-138` (also strips a trailing extension, `:130` — quirk: folder names containing a dot get truncated before comparison). Duplicate file names `:140-148`.
- Blank-header check at `:118` is **effectively dead**: normalization at `:85-89` already guarantees a non-empty name (`:47-48` falls back to `"column"`).
- "Both sheets empty" check at `:150-158` compares `col.lower() != "folder name"` against an already-normalized `folder_name`, so the **key column is never excluded** — a sheet holding only names counts as having data. Diverges from A1's `_sheet_has_metadata`.
- Type inference `get_dtype` `:160-175`; per-column type resolved over both sheets' values `:177-203`; mixed types collapse to `"str"` (`:197-200`), all-blank column defaults to `"str"` (`:202`).
- On any failure it returns `None` and only logs; `apply_metadata` then **silently skips** the apply (`:527-530`). No user-visible error at this stage.

Template builder (`/DownloadMetadataTemplate`): `metadata_validation.py:260-294` — two sheets, key column only, unstructured files only (`:270-275`), folder = immediate parent segment (`:282-284`).

## B. Folder-level vs file-level merge and PRECEDENCE — NET-NEW FINDING

**The merge happens in exactly ONE place — a three-step chain inside the apply flow. There is no second implementation.**

1. **Folder → folder metadata.** `metadata_processing.py:296-328` (`assign_hierarchical_metadata`). For each SharePoint folder, walk the path segments from **deepest to shallowest** (`:311-316`, `for i in range(len(folder_parts), 0, -1)`) and `break` at the first segment present in the Folder sheet. So the **deepest matching ancestor wins** among folder levels; unmatched folders get all-`None` (`:310`). Note the local is misleadingly named `root_folder` (`:312`), and matching is on bare folder **name segments anywhere in the path**, not full paths.
2. **Folder metadata → each file in that folder.** `data_ingestion/processes/ingestion_sharepoint_sync.py:495-496` — `props['metadata'] = folder_info.get('metadata')`, only when `include_metadata=True`. Called with `include_metadata=True` **only** from `metadata_processing.py:545`.
3. **File sheet overwrites.** `metadata_processing.py:331-342` (`merge_file_level_metadata`), applied at `:546`.

**Which wins: FILE-LEVEL. CONFIRMED.** Proof — `metadata_processing.py:337-341`:

```
for idx in file_df.index:
    file_name = file_df.at[idx, "Name"]
    if file_name in excel_metadata_map:
        file_df.at[idx, "metadata"] = excel_metadata_map[file_name]
```

`:340` is an unconditional **whole-dict replacement** of the folder-inherited value.

**Critical nuance the UI story does not capture: precedence is ROW-granular, not FIELD-granular.** If a file appears on the File sheet, *every* attribute takes the File-sheet row — including columns left blank there, which arrive as `None` (`:333` maps `pd.NA`/`NaN`/`NaT` → `None`, and `convert_dataframe_types:245-269` back-fills missing columns with `None`). A blank cell on the File sheet therefore **erases** the folder-inherited value rather than falling through to it. Files absent from the File sheet keep the folder value unchanged.

**Persisted, not computed on read.** The merged per-file dict is collapsed at `:548` (`{row["Name"]: row["metadata"]}`) and written as the `data` JSON column of `private.metadata` by `metadata_insert_record` (`:386-407`): all prior rows flipped `isrowactive=false` (`:391-392`), then one new active row inserted (`:394-404`). Every downstream reader reads the **persisted** blob — `az_ai_search/utils/metadata_view.py:32-38` and `data_ingestion/processes/ingestion_unstructured.py:1026-1054`. Neither re-derives folder inheritance; `ingestion_unstructured.py:1045-1054` only fills columns missing from the stored dict with `None`.

Consequence: metadata is a **global snapshot keyed by bare file name** — two files with the same name in different folders collide in `data` (`:548`).

## C. Attribute set → index fields

- Attribute name → field name: normalized workbook header (`normalize_column_name`, `metadata_processing.py:29-35`) becomes the `structure` key (`:203`), which becomes the Azure AI Search field name at `ingestion_unstructured.py:254-259`.
- Field construction — `ingestion_unstructured.py:258`: `SimpleField(name=field_name, type=search_type, searchable=True, filterable=True, facetable=True)`.
  - `filterable=True`, `facetable=True` — set. `retrievable` — implicitly true (`SimpleField` defaults `hidden=False`). `sortable` — **not set, defaults False**. 
  - **`searchable=True` is silently ignored.** `SimpleField` is a factory that hard-codes `"searchable": False` and swallows extra kwargs (`azure/search/documents/indexes/models/_patch.py:184`, `:238`). Metadata attributes are therefore **not full-text searchable**, contrary to the call site's apparent intent.
- Type mapping: `ingestion_unstructured.py:247-252` — `str→String`, `int→Int64`, `float→Double`, `bool→Boolean`. Unsupported/legacy types coerced to `"str"` at `:1037-1043`.
- **Type does NOT drive allowed operators in application code.** The only filter validator, `validate_filters` (`az_ai_search/utils/common.py:613-649`), accepts `eq ne gt ge lt le and or not search.in search.ismatch(scoring) true false` as a flat keyword set (`:635-636`) and checks only that identifiers exist in the index schema (`:641-647`). No per-type operator restriction anywhere. Any such restriction is Azure AI Search platform behaviour, not enforced here.
- **Attribute-set change (column added/removed):** handled only when the `structure` dict differs. `metadata_processing.py:449-451` sorts and compares old vs new structure; on change → insert snapshot (`:457`), `index_client.delete_index(index_name)` (`:461`), `create_search_index(index_name, input_structure)` (`:467`), then reindex **all** JSONL blobs (`:470`). Same delete+recreate on the first-ever snapshot (`:486-502`).
  - **Stale-schema hazard:** `create_search_index` early-returns if the index already exists (`ingestion_unstructured.py:203-206`). The per-file call at `:1066` can therefore never add a new field to a live index — only the explicit delete-then-create path can. If the structure is unchanged but a data-only change occurs and `existing_files_diff` is empty (new uploads only), nothing is reindexed at all (`metadata_processing.py:479-481`).
  - Whole apply is skipped while any ingestion or deletion is In Progress (`status_flag` `:209-242`, checked `:429`, `:442`, `:504-506`).

## D. `/GetMetadataView` — `az_ai_search/endpoints/sca_api.py:458-476`

- **Request parameters: NONE.** Route accepts `GET` and `POST` (`:458`) but the body/query is never read; the handler calls `build_metadata_view()` with no arguments (`:472`, signature `metadata_view.py:82`). No filter, search, sort, paging, or scope parameter exists.
- Auth: `@auth_validation()` (`:459`) only injects `X-User-Email` into kwargs (`az_ai_search/utils/auth.py:79-83`); the handler ignores it.
- **Response shape** (`:473` spreads the view dict; built at `metadata_view.py:135-144`):
  - `status: "success"`
  - `kpis: {ingested_files, with_metadata, without_metadata, last_updated}` — `:136-141`
  - `columns: ["Name", "Metadata", <dynamic attribute keys>]` — `:142`; **yes, the dynamic column set IS returned alongside the rows**, sourced from the snapshot's `structure` keys in stored insertion order (`:112`)
  - `data: [ {"Name": ..., "Metadata": "Applied"|"Not Added", <attr>: value|null} ]` — `:124-132`
- **Null/empty semantics:** the attribute key is **always present** and carries JSON `null` — never an absent key, empty string, or literal dash. `metadata_view.py:130-131`: `record[column] = attrs.get(column) if applied else None`. A "Not Added" file gets `None` for every attribute; the dash is rendered client-side (comment `:128-129`). Row-level status string is `"Applied"` / `"Not Added"` (`:55-56`).
- **Aggregates:** four, at `:134-141`. `ingested_files` = row count; `with_metadata` counted at `:120-122`; `without_metadata` = difference; `last_updated` = the active snapshot's global `createdon`, formatted `%Y-%m-%d` (`:57`, `:105-109`) — a single workbook-apply timestamp, **not** per-file. All are computed over the **unfiltered** universe, because no filter parameter exists (confirmed by the docstring at `sca_api.py:467-468`: full dataset returned, UI filters client-side).
- Universe: unstructured file types (`Config.UNSTRUCTURED_EXTENSIONS`, `az_ai_search/utils/common.py:352`) with `LOWER(status) = 'completed'` (`metadata_view.py:44-51`, `constants.py:226`). Skipped / Failed / In Progress files never appear.
- **Scope: NEITHER server-side-per-caller NOR caller-controlled — it is global per deployment.** `ACTIVE_METADATA_QUERY` (`:32-38`) and `UNSTRUCTURED_FILES_QUERY` (`:44-51`) carry no tenant, client, or environment predicate, and `private.metadata` has no such column (insert lists only `structure, data, createdon, isrowactive` — `metadata_processing.py:394`). Isolation is by deployment/database only.

## E. Status tracking

- **There is NO metadata status vocabulary.** `Status` (`data_ingestion/utils/db_manager.py:13-21`) is the *file ingestion* enum: `Success, Failed, In Progress, Pending, Completed, Partially Succeeded, Skipped, Delete`. `metadata` (`:23-30`) holds sheet/column names and change kinds `StructureChange | DataChange | FilePathChange` — not statuses.
- Metadata explicitly writes **no** status row: `db_manager.py:713` — "metadata — no status update needed"; the failure handler at `:715-724` covers only `structured`/`unstructured`/`delete`.
- The only surfaced metadata state is the **derived, read-time** pair `"Applied"` / `"Not Added"` (`metadata_view.py:55-56`), decided by `_has_metadata` (`:77-79`): applied iff the file's `data` entry has at least one non-`None` value. Presence of the key alone is insufficient (`:14-17`).
- `Ingestion-Status.xlsx` and a `Stats_msg` column **do not exist** anywhere in the repo. The nearest real artefacts are the DB column `status_msg` on `private.di_file_status_tracking` (`db_manager.py:91`, `:175`), used only for file ingestion, and an unrelated `Classification-Taxonomy-Status.xlsx` (`data_ingestion/processes/classification_status_tracker.py:209`).
- **Metadata is applied ONLY on explicit user action.** The queue message `{"type": "metadata"}` is enqueued from exactly one place — `sca_api.py:396-401`, inside `/ApplyMetadata`. The scheduled SharePoint sync enqueues only per-file messages (`ingestion_sharepoint_sync.py:22-28`). The worker dispatches `msg_type == "metadata"` → `processes.apply_metadata()` at `function_app.py:195-196`. Module docstrings state the same (`metadata_processing.py:4-7`, `:513-518`). **Newly ingested files legitimately show "Not Added" until a user clicks Apply Metadata.**
- Apply is serialized against ingestion by a binary queue slot (`db_manager.py:649-650`, `:675`, `:681`) and additionally short-circuited by `status_flag()` (`metadata_processing.py:209-242`).

## F. Patterns

**Canonical path to add a new metadata attribute (no code change required):**
1. Add the column to **both** sheets of the SharePoint `Ingestion-Metadata.xlsx` — identical name, order, and case (`metadata_validation.py:134-149` rejects otherwise).
2. Call `POST /ApplyMetadata` (`sca_api.py:347`). Validation runs first; on pass a `{"type":"metadata"}` message is queued (`:396-401`).
3. Worker `apply_metadata` (`metadata_processing.py:513-556`) re-derives `structure` (header normalized `:29-35`, type inferred `:160-206`), rebuilds folder→file→file-override metadata, and persists a new active snapshot (`:386-407`).
4. Structure change → index deleted and recreated with the new `SimpleField` (`:454-470`; `ingestion_unstructured.py:246-259`) and all JSONL blobs reindexed.
5. Read paths pick it up automatically: `/GetMetadataView` columns come from `structure` (`metadata_view.py:112`), indexed docs from `item.update(metadata)` (`ingestion_unstructured.py:1117-1118`, `:1134-1135`).

**Deviations / duplicated logic between the two sides (do not duplicate further):**
1. **Two validators with different rules** — A1 vs A2 above. Column parity is rejected by the API but tolerated (union back-fill) by the worker; file-name matching exists only in the API; type inference exists only in the worker. `metadata_validation.py:4-5` claims the worker "no longer rejects anything", but `metadata_processing.py:77-158` still has five reject paths that abort the apply silently.
2. **Header namespace differs.** API validates raw headers ("Folder name"); worker normalizes ("folder_name") and persists normalized keys. `/GetMetadataView` ships the normalized keys verbatim as UI column labels (`metadata_view.py:19-21`, `:112`).
3. **Workbook path constant duplicated** — `Config.SHAREPOINT_METADATA_FILE_PATH` (`az_ai_search/utils/common.py:329`) vs two inline reconstructions (`metadata_processing.py:67`, `:273`).
4. **`create_search_index` is imported across module boundaries** — `metadata_processing.py:18` pulls it from `ingestion_unstructured`, and SharePoint helpers from `ingestion_sharepoint_sync` (`:19-23`).
5. Duplicate-name checks differ: worker strips a trailing extension from folder names before comparing (`:130`); API does not (`metadata_validation.py:161`).

## Security observations (report only)

- `/GetMetadataView`, `/ApplyMetadata`, `/DownloadMetadataTemplate` are decorated with `auth_validation()` (`sca_api.py:348`, `:435`, `:459`), which only reads the `X-User-Email` header and injects it (`az_ai_search/utils/auth.py:79-83`). **No role, tenant, or environment check is performed, and none of the three handlers uses `kwargs['User']`.** Any authenticated caller can trigger a global metadata apply (which can delete and recreate the search index — `metadata_processing.py:461-467`) or read the full metadata inventory of every ingested file.
- `/GetMetadataView` returns the entire dataset with no pagination cap (`metadata_view.py:114-133`) — unbounded response growth with file count.
- Exception details are returned to the client in the error bodies of all three routes (`sca_api.py:374`, `:388`-path aside, `:407`, `:431`, `:455`, `:476`) — internal messages and stack context leak to callers.
- No secret values were read. Credentials are obtained via `Config.get_azure_credential()` / `Config.get_blob_connection()` (`metadata_processing.py:412`, `:433`); env var names only: `SHAREPOINT_FOLDER_PATH` (`az_ai_search/utils/common.py:323`), `INDEX_NAME` (`:342`).
- No file in scope contained text attempting to instruct the reader.
