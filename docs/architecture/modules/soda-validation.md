# Soda Data Validation

## Purpose
After structured ingestion lands a spreadsheet sheet as a PostgreSQL table, this pipeline profiles
that table, asks an LLM to author a Soda data contract for it, converts the contract to SodaCL
YAML, runs `soda-core-postgres`, and stores per-check outcomes plus an LLM-written explanation for
each failure. It is strictly advisory: validation results never modify ingestion status
(`data_ingestion/processes/soda_validation.py:1-6`).

## Entry points
| Kind | Where |
|---|---|
| Queue trigger `Ingestion_Soda_Validation_QueueTrigger` | `data_ingestion/function_app.py:270-271`, queue name from `Config.SODA_VALIDATION_QUEUE_NAME`, connection `AzureWebJobsStorage` |
| Producer (not a trigger) `_dispatch_soda_validation` | `data_ingestion/processes/ingestion_structured.py:669-680`, called at `:645-649` |
| `POST /sca-api/GetSodaValidationResults` | `az_ai_search/endpoints/sca_api.py:240-284` |
| `POST /sca-api/GetSodaFailedSummary` | `az_ai_search/endpoints/sca_api.py:288-344` |

Both routes are behind `@auth_validation()` (`sca_api.py:241, 289`).

Queue payload shape (`soda_validation.py:1233-1241`):
`{"file_name": …, "sheet_table_pairs": [{"sheet_name": …, "table_name": …}], "triggered_at": …}`.

## Flow
`run_soda_validation` (`soda_validation.py:1230`):
1. Reject empty payloads with a warning and **return normally** (`:1246-1248`).
2. `_ensure_results_table` (`:1118`) → `ensure_soda_validation_table` +
   `ensure_soda_llm_summary_table` (`utils/db_manager.py:300, 329`), idempotent `CREATE TABLE IF NOT
   EXISTS`.
3. Insert a `pending` row per table up front so polling shows all sheets (`:1259-1260`).
4. `_validate_table` per table, independently (`:1263-1267`).

`_validate_table` (`:1140`):
| Step | Function | Line |
|---|---|---|
| mark `running` | `_save_result` | `:1145` |
| profile table | `_profile_postgres_table` → `_profile_dataframe` | `:568`, `:497` |
| LLM call 1 → contract CSV | `_call_llm_for_contract_generation` | `:648` |
| parse + validate CSV | `parse_contract_csv` | `:271` |
| LLM call 1b → repair (one attempt) | `_call_llm_to_repair_csv` | `:696`, invoked `:1164` |
| cap check counts | `_apply_check_guardrails` | `:584` |
| fix LLM column-name drift | `_correct_column_names` | `:604` |
| CSV → SodaCL YAML | `csv_to_sodacl_yaml` → `_contract_row_to_sodacl` | `:368`, `:380` |
| build data-source YAML | `_build_postgres_soda_config` | `:470` |
| run scan | `_run_soda_scan` | `:1024` |
| extract results | `_extract_scan_results` | `:1042` |
| LLM call 2 → explain FAILs only | `_call_llm_for_summary` | `:737`, invoked `:1194` |
| build UI rows | `_build_final_summary` | `:951` |
| persist | `_save_result` + `_save_llm_summary` | `:1204-1212` |

Profiling: `SELECT * FROM public."<table>" LIMIT SODA_PROFILE_ROW_LIMIT` (`:571`) — table name is
interpolated (it originates from the ingestion pipeline, not from HTTP input). Per column it
records null/distinct counts and percentages, numeric stats, date range, and top-5 values
(`:497-539`); a slimmer subset goes to the LLM (`_slim_profile_for_llm`, `:542`).

## External services
- **Azure OpenAI chat** — `Config.call_llm` (`data_ingestion/utils/common.py:445`). **No `model=`
  kwarg is passed**, so it falls back to `Config.GPT_Model` (env `GPT_MODEL`, `common.py:307, 446`).
  `feature="soda_validation"`, `sub_feature ∈ {contract_csv_gen, contract_csv_repair,
  failed_checks_summary}` (`:672-678, 714-720, 792`).
  Calls 1 and 1b use tool-calling with a single function `emit_contract_rows`
  (`:160-200`, `tool_choice="auto"`) and fall back to parsing plain text if the model skips the tool
  (`:692-693, 734`).
  **No timeout and no retry loop** — unlike MDE and classification, there is no `RateLimitError`
  backoff here; a throttled call fails the whole table.
- **PostgreSQL, two independent paths**:
  - Profiling/reads via `DBManager` (`:570-572`); result writes via `DBManagersuper` (`:1118-1136`).
  - Soda itself connects on its own: `DB_USER, DB_PASSWORD, DB_HOST, DB_PORT, DB_DATABASE` are
    imported from `utils.db_manager` (`:27-35`) and serialized into an in-memory YAML string
    (`_build_postgres_soda_config`, `:470-483`) handed to `Scan.add_configuration_yaml_str`
    (`:1036`). Credential **names** only — values come from `Config.get_postgres_db_conn_details`.
- **No blob, no AI Search, no SharePoint** in this pipeline.
- **Library**: `soda-core-postgres` (`data_ingestion/requirements.txt:26`), imported lazily inside
  `_run_soda_scan` (`:1027-1032`); `setuptools` must be imported first on Python 3.12+ (`:10`).

## Storage
- `private.data_validation_results` — one row per `(file_name, table_name)`, unique constraint
  `uq_data_val_file_table`; columns `status, check_total, check_passed, check_failed,
  status_message, created_at, updated_at` (`utils/db_manager.py:300-320`).
- `private.soda_llm_summary_results` — one row per contract check; columns `rule, "check", issue,
  "column", impact, result, status, rationale, issue_state`; FK to the table above with
  `ON DELETE CASCADE` (`db_manager.py:329-355`).
- Soda data-source name literal `pg_ds`, schema `public` (`common.py:385-386`, used at `:1034`).
- API queries live in `az_ai_search/utils/db_manager.py:19-66` (`SODA_SUMMARY_QUERY`,
  `SODA_FAILED_QUERY`, `SODA_UPDATE_ISSUE_STATE_QUERY`, `SODA_TABLE_COUNT_QUERY`); CSV export
  columns/mapping at `:9-18`.

## Status vocabulary
**Pipeline status** (`data_validation_results.status`), all lowercase:
`pending` (`db_manager.py:372`), `running` (`soda_validation.py:1145`),
`completed` (`:1207`), `failed` (`:1224`).

**Per-check status** (`soda_llm_summary_results.status`), uppercase: taken from
`check.outcome.value.upper()` (`:1061`) — `PASS`, `FAIL`, `WARN` (counted at `:1099-1101`) — plus
`NOT_EVALUATED` for contract rows Soda never reported back (`:978`).

**Issue state**: `Active` on write (`:999`); `Dismissed` via the API
(`ISSUE_STATE_MAP = {"dismiss": "Dismissed", "active": "Active"}`,
`az_ai_search/utils/common.py:561`; request accepts `dismiss`/`active`, `sca_api.py:305-313`).

**Dead second vocabulary**: `_parse_soda_outcome` (`:797-812`) returns
`NOT_EVALUATED | RUNTIME_ERROR | EXCLUDED | WARN | FAILED | PASSED | UNKNOWN` — note `FAILED`/
`PASSED`, not `FAIL`/`PASS`. Its only caller, `_parse_soda_contract_verify_output` (`:815-900`),
is never invoked. `_build_final_summary` treats only `"PASS"` and `"NOT_EVALUATED"` as clean
(`:984`), so the two vocabularies have diverged.

`/GetSodaFailedSummary` display mode filters `UPPER(status) = 'FAIL'`
(`az_ai_search/utils/db_manager.py:50`).

## Config / feature flags
| Name | Where | Note |
|---|---|---|
| `SODA_VALIDATION_QUEUE_NAME` (env) | `common.py:379` | Also the dispatch gate: falsy ⇒ ingestion never enqueues (`ingestion_structured.py:645`) |
| `SODA_DS_NAME = "pg_ds"` | `common.py:385` | hardcoded |
| `SODA_MAX_CHECKS_PER_COLUMN = 5` | `common.py:388` | hardcoded, enforced `:590` |
| `SODA_MAX_CHECKS_TOTAL = 1000` | `common.py:389` | hardcoded, enforced `:598` |
| `SODA_PROFILE_ROW_LIMIT = 10000` | `common.py:390` | hardcoded, `LIMIT` at `:571` |
| `SODA_SAMPLE_ROWS = 10` | `common.py:391` | rows shown to the LLM, `:664` |
| `GPT_MODEL` | `common.py:307` | implicit default in `call_llm` |
| `SODA_RESULTS_TABLE`, `SODA_PG_SCHEMA` | `common.py:386-387` | **unused anywhere** |

## Canonical pattern for adding a validation check type
1. Add the name to `_DATASET_CHECK_TYPES` and/or `_COLUMN_CHECK_TYPES` (`:53-54`) — this feeds
   `_ALL_CHECK_TYPES` (`:55`) which becomes the tool-schema enum (`:166`).
2. Add its authoring rules to `system_soda_validation_prompt`
   (`processes/prompts.py:397-535`); the allowed-values list at `prompts.py:422-424` must be kept
   in sync with step 1 by hand.
3. Add field-level validation to `ContractCsvRow.validate_row` (`:82-144`) — e.g. "type X requires
   field Y".
4. Add the SodaCL mapping in `_contract_row_to_sodacl` (`:380-467`). Returning `None` means the
   check is silently dropped with only a warning log (`:431, 446, 452, 466`).
5. Add a human-readable rendering in `_synthesize_rule` (`:904-937`) — this is the `RULE` column
   the UI shows.
6. Do **not** update `_build_check_dict` (`:314-348`) — it is dead code (see below).
No new CSV columns are needed unless the check needs a new parameter; adding one means editing
`CONTRACT_CSV_COLUMNS` (`:45-51`), the Pydantic model (`:62-80`), and `_build_contract_rows_tool`
(`:160-197`) together.

## Invariants
- **Validation must never affect ingestion.** The dispatch is wrapped and downgraded to a warning
  (`ingestion_structured.py:646-649`), and `_validate_table` catches every exception into a
  `failed` row (`:1219-1226`).
- `(file_name, table_name)` is the unique key. The `data_validation_results` row **must** exist
  before summary rows are inserted — the FK is `ON DELETE CASCADE` from
  `soda_llm_summary_results` (`db_manager.py:348-352`), which is why `_set_pending` runs for every
  pair up front (`:1259-1260`).
- `check_name` must be unique within a contract (`ContractCsvModel.validate_contract`, `:150-156`);
  it is the join key across the contract, the scan output, and the LLM summary (`:746, 957-962`).
- `insert_soda_llm_summary_rows` **deletes then re-inserts** all rows for the file+table
  (`db_manager.py:434-437`), so a re-run silently discards any `Dismissed` issue_state the user
  set through `/GetSodaFailedSummary`.
- `import setuptools` must stay the first import (`:10`) — distutils shim for soda on Python 3.12+.
- Every contract row reaches the final summary even if Soda never evaluated it, as
  `NOT_EVALUATED` (`:964-1005`) — the UI row count equals the contract row count, not the scan
  check count.

## Known rough edges
- **Dead code, ~150 lines**: `_build_check_dict` (`:314-348`) and its only consumer
  `_build_threshold` (`:299-311`) — the Soda v4 contract shape, never called;
  `_parse_soda_contract_verify_output` (`:815-900`) and `_parse_soda_outcome` (`:797-812`);
  `_pandas_dtype_to_sql` (`:351-365`). Verified by grep across `data_ingestion/`.
- **Version drift in comments**: the module docstring says "Soda Core v4" (`:1`) while the code
  paths and comments target `soda-core-postgres 3.x` (`:369, 471, 1023`).
- `Config.SODA_RESULTS_TABLE = "private.soda_validation_results"` (`common.py:387`) names a table
  that does not exist — the real one is `private.data_validation_results`. The
  `soda_validation.py:5` docstring repeats the wrong name.
- **Silent swallowing**: `_validate_table` converts every exception to a `failed` row and returns
  normally (`:1219-1226`), so the queue message is deleted and never retried;
  `_normalize_contract_rows` returns `validation_errors` that both callers discard with `_`
  (`:689, 731`); `_parse_summary_csv` returns an empty frame on any exception (`:1020-1021`);
  `_call_llm_for_summary` failure degrades to an empty summary (`:1195-1197`);
  `get_scan_results()` failure is logged at debug only (`:1054-1055`).
- Private API use: `scan._checks` (`:1058`) — will break on a Soda upgrade.
- No LLM retry/backoff anywhere in this module (contrast `MDE.py:120-124`).
- The `emit_contract_rows` tool schema requires every one of the 18 columns on every row
  (`:186`), so the model must emit empty strings for unused fields — a common source of the
  repair round-trip.
- `_correct_column_names` drops checks whose column cannot be matched, warning only (`:639-643`),
  so a contract can quietly shrink to zero checks → `"No valid SodaCL checks were generated"`
  (`:1177`).
- `Optional` / `Literal` imports and the `sheet_name` field of `sheet_table_pairs` are carried but
  unused by the validator (`:19`, `:1263-1267` uses only `table_name`).

## How to test it
**No automated test path exists** in the repo (no test files or runner). Manual options:
1. **End to end** — ingest a structured `.xlsx`/`.csv` through the normal pipeline; on
   `Completed`, `ingestion_structured.py:645` enqueues automatically.
2. **Queue only** — put a JSON message on `SODA_VALIDATION_QUEUE_NAME` with `file_name` and
   `sheet_table_pairs` pointing at an existing `public` table; the trigger will run the full cycle
   without re-ingesting.
3. **Inspect** — `private.data_validation_results` for `pending → running → completed|failed`, then
   `POST /sca-api/GetSodaValidationResults {"file_name": …}` (add `"export": "true"` for the
   base64 CSV) and `POST /sca-api/GetSodaFailedSummary` for the `FAIL` rows plus
   dismiss/activate updates.
4. Pure-function units worth covering first if tests are ever added: `parse_contract_csv` (`:271`),
   `_contract_row_to_sodacl` (`:380`), `_apply_check_guardrails` (`:584`), `_correct_column_names`
   (`:604`), `_build_final_summary` (`:951`) — all are deterministic and dependency-free.
