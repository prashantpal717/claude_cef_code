# Data Layer

Backend root: `C:\Users\prashant.kumar.pal\SuperChargedAnalytics\Supercharged_Code\SCA.Functions`.
All `path:line` below are relative to that root. `Supercharged_BE_Demo/` excluded.
Read-only inventory; no product code was modified.

## A. Connection handling

- **Driver:** psycopg2 (`psycopg2-binary` in `az_ai_search/requirements.txt` and `data_ingestion/requirements.txt`). No SQLAlchemy, no ORM.
- **Open/close:** two context-manager classes per app, one connection per `with` block, no reuse.
  - `az_ai_search/utils/db_manager.py:69` `DBManager.__enter__` → `:79` `__exit__` closes.
  - `az_ai_search/utils/db_manager.py:102` `DBManagersuper.__enter__` → `:112` `__exit__` closes.
  - `data_ingestion/utils/db_manager.py:53` and `:76` are the mirror pair.
- **Pooling:** only in `data_ingestion`. `PGPoolManager` (`data_ingestion/utils/db_manager.py:770`) and `PGPoolSuper` (`:799`), both `ThreadedConnectionPool`. Module-level singleton `_pool_manager = PGPoolSuper(...)` at `:829`. `PGPoolManager` is instantiated once at `data_ingestion/processes/MDE.py:793`. **`az_ai_search` has no pooling at all** — every HTTP request opens a fresh TCP connection.
- **Credentials:** env var holds a *Key Vault secret name*, not a value.
  - `KEY_VAULT_URL` → `az_ai_search/utils/common.py:295`
  - `DB_CONNECTION` → `az_ai_search/utils/common.py:311`; `DB_CONNECTION_SUPER` → `:312`
  - `Config.get_secret` → `az_ai_search/utils/common.py:370`; `get_postgres_db_conn_details` parses `hostname/dbname/password/username/port` out of the secret at `:401`.
  - Resolved **at module import**: `az_ai_search/utils/db_manager.py:6-7`, `data_ingestion/utils/db_manager.py:10-11`. Consequence: Key Vault unavailability at cold start breaks the whole app, and the parsed password sits in module globals for the process lifetime.
- **Privilege separation (`DB_CONNECTION` vs `DB_CONNECTION_SUPER`):**
  - `DBManager` (`DB_CONNECTION`) is the account used for **all caller-supplied SQL**: `/talkToYourData` (`az_ai_search/endpoints/talk_to_your_data.py:35`), `/talkToYourDataCSV` (`talk_to_your_data_csv.py:31`), `/talkToYourDataCSV64` (`talk_to_your_data_csv_64.py:30`), `/ddl` (`ddl.py:86`), `/structure` (`structure.py:37`), plus table profiling at `data_ingestion/processes/soda_validation.py:570`.
  - `DBManagersuper` (`DB_CONNECTION_SUPER`) is used for **internal, fixed SQL only**: audit writes (`az_ai_search/utils/db_manager.py:144`), MDE run CRUD (`:169-261`), ingestion status tracking (`data_ingestion/utils/db_manager.py:91-249`), `CREATE TABLE` bootstrap (`:300`, `:329`), `DROP TABLE` of ingested tables (`:590`), queue tracking (`:620-754`).
  - So the elevated account is never reachable from a user-supplied query string. **The separation is real, but it does not distinguish `/ddl` from `/talkToYourData`** — both run as the same non-super role, so whatever `/ddl` may do, a `/talkToYourData` caller may also do.
- **Closure on failure paths — gaps:**
  - `az_ai_search/endpoints/talk_to_your_data_csv.py:31-32` and `talk_to_your_data_csv_64.py:30-31` call `db.__enter__()` manually and **never call `__exit__`**. The `finally` blocks (`csv.py:64`, `csv_64.py:69`) only write the audit row. **Every request to these two endpoints leaks a PostgreSQL connection**, success or failure. The comment at `csv.py:30` states the intent ("to access it in finally") that the code does not carry out.
  - `az_ai_search/utils/db_manager.py:136` `execute_update` commits at `:141` but has no `rollback` on failure; recovery depends on `__exit__` closing the connection.
  - `data_ingestion/utils/db_manager.py:590` `delete_structured_file_tables` — no rollback on failure mid-DROP-loop.
  - `data_ingestion/utils/db_manager.py:509` opens a **nested** `DBManagersuper()` from inside a `DBManagersuper` method (second connection); on exception it logs and returns `None` with no rollback (`:551-554`).

## B. Schema

No `.sql` files exist anywhere in the repo; no Alembic/Flyway/SQLAlchemy dependency. **There is no migration mechanism.**

Tables are created by application code, in three places:

| Table | Created at | Condition |
|---|---|---|
| `private.data_validation_results` | `data_ingestion/utils/db_manager.py:305` | `CREATE TABLE IF NOT EXISTS`, called on demand |
| `private.soda_llm_summary_results` | `data_ingestion/utils/db_manager.py:334` | `CREATE TABLE IF NOT EXISTS`, called on demand |
| `private."llm_audit_logs_<YYYYMM>"` | `data_ingestion/utils/common.py:527` | monthly partition; old partitions dropped at `:548` |
| `public.<table_name>` (one per ingested file) | `data_ingestion/processes/ingestion_structured.py:64` | **gated on `DB_IS_CREATE_TABLE`** → `data_ingestion/utils/common.py:345` (`is_structured_createtable = bool(os.getenv("DB_IS_CREATE_TABLE"))`) → consumed at `ingestion_structured.py:9` and branched at `:409`. Note `bool()` of any non-empty string is `True`, so `DB_IS_CREATE_TABLE="false"` still enables creation. |

Everything else (`di_file_status_tracking`, `mde_file_status_tracking`, `audit_trail`, `deletion_status`, `file_enqueue_tracking`, `taxonomy_status`, `classification_status`, `classification_evaluation_status`, `metadata`, `llm_audit_logs` parent) is assumed to pre-exist. **No `CREATE TABLE` for `private.audit_trail` exists anywhere in the repo.**

Tables touched and operations:

- `private.di_file_status_tracking` — SELECT/UPDATE/INSERT `data_ingestion/utils/db_manager.py:100,106,134,169,191,201,218`; DELETE `:240`; SELECT `az_ai_search/utils/db_processing.py:98,433,679`; also read in `az_ai_search/utils/metadata_view.py`, `metadata_validation.py`, `endpoints/sca_api.py`, `endpoints/mde.py`, `endpoints/delete_file.py`.
- `private.mde_file_status_tracking` — INSERT `az_ai_search/utils/db_manager.py:175`; UPDATE `:192`; SELECT `:209,221,236`; DELETE `:254`; SELECT/UPDATE/INSERT `data_ingestion/utils/db_manager.py:480,514,526,539`.
- `private.audit_trail` — INSERT only, `az_ai_search/utils/db_manager.py:156` and `data_ingestion/utils/db_manager.py:272`.
- `private.soda_llm_summary_results` — SELECT `az_ai_search/utils/db_manager.py:32,48`; UPDATE `:55`; COUNT `:63`; CREATE `data_ingestion/utils/db_manager.py:334`; DELETE+INSERT `:435,441`; correlated SELECT `az_ai_search/utils/db_processing.py:412,583,683`.
- `private.data_validation_results` — CREATE `data_ingestion/utils/db_manager.py:305`; INSERT `:370`; UPDATE `:400`.
- `private.deletion_status` — INSERT `data_ingestion/utils/db_manager.py:565`; UPDATE `:580`.
- `private.file_enqueue_tracking` — INSERT `data_ingestion/utils/db_manager.py:627`; UPDATE `:664,684`; DELETE `:702,736`; SELECT `:630,668,688`.
- `private.taxonomy_status` / `private.classification_status` / `private.classification_evaluation_status` — SELECT/UPDATE/INSERT `data_ingestion/utils/db_manager.py:863,901,971,989,1046,1108,1125,1157,1170,1182`.
- `private.metadata` — read/write in `az_ai_search/utils/metadata_view.py`, `data_ingestion/processes/metadata_processing.py`.
- `public.<per-file tables>` — CREATE `ingestion_structured.py:64`; COPY `:84,330`; INSERT…EXCEPT `:336`; DROP `data_ingestion/utils/db_manager.py:611`; SELECT `soda_validation.py:571`.
- `pg_catalog.pg_tables` — SELECT `data_ingestion/utils/db_manager.py:594`; `pg_tables` `data_ingestion/utils/common.py:521,532`.
- `information_schema.columns` — SELECT `az_ai_search/endpoints/structure.py:17`.

**Transactions.** `commit` at `az_ai_search/utils/db_manager.py:141,162,184,198,260`; `data_ingestion/utils/db_manager.py:160,227,244,278,321,356,377,419,460,533,546,572,586,615,640,695,705,743,998,1134,1187`; `ddl.py:90`; `ingestion_structured.py:344,413`. `rollback` at `data_ingestion/utils/db_manager.py:163,229,323,358,379,421,462,658,1001,1138,1190`, `ingestion_structured.py:353`, `data_ingestion/utils/common.py:506`.

Multi-statement work **not** atomic:
- `cleanup_stale_file_enqueue_tracking` commits the DELETE at `data_ingestion/utils/db_manager.py:743`, then updates file statuses in separate transactions in the loop at `:745-752`. A crash between the two leaves files unmarked.
- `MDE_insert_file_status` (`:498`) does SELECT-then-write across a nested second connection with no rollback.
- `handle_failed_file_status` (`:707`) issues a read and a write with no shared transaction.
- The `talkToYourData*` endpoints **never commit** — `DBManager.__exit__` (`az_ai_search/utils/db_manager.py:80`) only closes, so psycopg2 implicitly rolls back. `/ddl` **does** commit (`ddl.py:90`), so anything it executes persists.

## C. SQL construction

**PARAMETERIZED** — `cur.execute(sql, params)` with real bind parameters. This is the dominant pattern: roughly 55 call sites. Representative: `az_ai_search/utils/db_manager.py:125,139,154,173,190,204,234,252`; `data_ingestion/utils/db_manager.py:99,106,134,168,191,209,222,239,270,368,398,434,439,518,532,544,563,578,594,625,662,682,701,734`. Two variants also count as safe:
- `psycopg2.sql.Identifier` composition (correct identifier quoting): `data_ingestion/utils/db_manager.py:611,901,971,1046,1108`, `data_ingestion/processes/classification_sharepoint_sync.py:27`.
- Int-valued binds into an identifier position at `data_ingestion/utils/common.py:527,548` — safe only because the bound value is an `int`; fragile by construction.

**INTERPOLATED** — 19 sites. Value-derived interpolation is limited to placeholder counts (safe); the risky ones interpolate **identifiers**.

Worst first:
1. `data_ingestion/utils/db_manager.py:1170` — `UPDATE private."{table_name}"` with `SET {set_clause}` built from caller dict keys at `:1166`. Table name *and* column names concatenated. Same function: `:1157` (SELECT), `:1182` (`INSERT INTO private."{table_name}" ({columns})`). Callers currently pass a module constant (`data_ingestion/utils/common.py:375`), so it is not reachable from HTTP today — but the function accepts arbitrary strings.
2. `data_ingestion/processes/ingestion_structured.py:64` — `CREATE TABLE IF NOT EXISTS public.{table_name} (...)`, column names and types concatenated. `table_name` comes from a spreadsheet sheet name via `normalize_name` (`:19`, `re.sub(r'\W+','_',...)`), which collapses non-word chars, so injection is blocked in practice — the table name is nonetheless unquoted and attacker-influenced in length/content.
3. `data_ingestion/processes/ingestion_structured.py:336-339` — `INSERT INTO public.{table_name} ... EXCEPT SELECT ... FROM public.{table_name}`; also `:321` `CREATE TEMP TABLE ... (LIKE public.{table_name} ...)`, `:84` and `:330` `COPY ... ` via `copy_expert`.
4. `data_ingestion/processes/soda_validation.py:571` — `f'SELECT * FROM {schema}."{table_name}" LIMIT {PROFILE_ROW_LIMIT}'`; three interpolations in one statement.
5. `data_ingestion/utils/db_manager.py:863` — `f"SELECT 1 FROM {table} WHERE file_name = %s"` (table from class constant).
6. `data_ingestion/utils/db_manager.py:989,1125` — `INSERT INTO {self.TAXONOMY_TABLE}` / `{self.CLASSIFICATION_TABLE}` f-strings (class constants).
7. `az_ai_search/utils/db_processing.py:98,105,107,314,336,362,407,412,413,433,583,679,683` — the filter builder. Table names come from class constants and the interpolated fragments are `%s` placeholder strings; **all user values are bound** (`_add(clause, params)` at `:231`). Structurally interpolated, but not user-controlled.

**MODEL_GENERATED** — SQL arrives in the request body and is executed verbatim. Five sites:
- `az_ai_search/endpoints/talk_to_your_data.py:37` → `db.get_data_as_json(query)` → `cursor.execute(query)` at `az_ai_search/utils/db_manager.py:95`.
- `az_ai_search/endpoints/talk_to_your_data_csv.py:35` → `cursor.execute(query)`.
- `az_ai_search/endpoints/talk_to_your_data_csv_64.py:34` → `cursor.execute(query)`.
- `az_ai_search/endpoints/ddl.py:89` → `cursor.execute(query)` then `commit()` at `:90`.
- (`az_ai_search/endpoints/structure.py:40` executes a static module constant — not caller-controlled.)

## D. The text-to-SQL endpoints

**Mechanism.** All three call `is_valid_query` from `az_ai_search/utils/common.py:651`, after a per-endpoint `sanitize_query` (`talk_to_your_data.py:68`, `talk_to_your_data_csv.py:71`, `talk_to_your_data_csv_64.py:75`). Failing `is_valid_query` returns 403 (`talk_to_your_data.py:29-32`, `csv.py:26-28`, `csv_64.py:26-28`).

`is_valid_query` is three checks and nothing more:
- length ≤ 5000 (`common.py:661`, constant at `:559`)
- `query.strip().upper().startswith("SELECT")` (`common.py:658,665`, constant `ALLOWED_OPERATION = "SELECT"` at `:533`)
- `re.search` against `FORBIDDEN_PATTERNS` (`common.py:669`, list at `:536-556`): blocks `pg_*`, `current_user`, `session_user`, `USER`, `information_schema`, `version(`, `current_database(`, and the literals `\bDROP\s+`, `\bDELETE\s+`, `\bUPDATE\s+`, `\bUNION\b`, `\b--\s*`.

**This is string/regex matching, not statement parsing.** No `sqlparse`/`sqlglot` is present in either `requirements.txt`; the only imports are `re`. The check is a first-token prefix test plus a keyword denylist. Note also that a stricter, substring-based validator exists at `az_ai_search/utils/db_manager.py:82` (`is_not_valid_query`, blocks `insert`/`update`/`delete`/`drop`/`alter` anywhere) but **it has no callers** — it is dead code, and `INSERT` is therefore not blocked on any live path.

`sanitize_query` only rejects queries whose stripped text *ends* with one of `" > < , : - _ $ % & # ! * / \ { } + ? . ^` or space (`talk_to_your_data.py:73`). `;` is deliberately absent — the semicolon rule is commented out at `ddl.py:130`.

**Bypass table (on paper):**

| Payload shape | Verdict | Why |
|---|---|---|
| `SELECT 1; DROP TABLE x` | **caught** — but incidentally | `\bDROP\s+` (`common.py:551`) matches. The `;` itself is never checked, so the *technique* survives. |
| `SELECT 1; INSERT INTO t VALUES(1); COMMIT` | **slips through** | `INSERT` is in no denylist; starts with `SELECT`. `cursor.execute(query)` is called with no params (`db_manager.py:95`), so psycopg2 uses the simple-query protocol and executes all statements. The explicit `COMMIT` defeats the implicit rollback at `__exit__` (`:80`). Same for `CREATE`, `ALTER`, `GRANT`, `TRUNCATE` — none are in `FORBIDDEN_PATTERNS`. |
| `SELECT 1 -- x` | **slips through** | `\b--\s*` needs a word boundary immediately before the first `-`. After a space, both sides are non-word → no boundary → no match. Only `1--x` (comment glued to a word char) matches. |
| `/* */` block comments | **slips through** | No pattern mentions them. Also defeats the keyword rules: `DROP/**/TABLE x` is valid PostgreSQL but `\bDROP\s+` requires whitespace after `DROP`, which `/*` is not. |
| `WITH x AS (INSERT ...) SELECT ...` | **caught** | Fails `startswith("SELECT")` at `common.py:665`. Blocked for the wrong reason (first token, not the write), and reachable anyway by prefixing `SELECT 1; ` — see row 2. |
| `SELECT * INTO new_table FROM t` | **slips through** | Starts with `SELECT`; `INTO` is not in any denylist. Creates a table. On `/talkToYourData` the row read then fails at `db_manager.py:96` (`cursor.description` is `None` for `SELECT INTO`) → 500, but the DDL already ran; append `; COMMIT` to persist it. |
| leading whitespace / newlines | **caught (normalized)** | `.strip()` at `common.py:658` and in each `sanitize_query`, so padding neither bypasses nor breaks a legitimate query. |
| mixed case | **caught (normalized)** | `.upper()` at `:658` plus `re.IGNORECASE` at `:669`. |
| leading `(` — `(SELECT 1)` | **rejected 403** | `startswith("SELECT")` fails. Safe direction, but a false negative for valid SQL. |

Net: the SELECT-only guarantee holds for a single well-formed statement and collapses as soon as the payload contains `;`, `/* */`, `INTO`, or any write verb outside the four-item denylist.

**`/ddl`.** Executes whatever `query` the body carries and commits it: `az_ai_search/endpoints/ddl.py:89-90`. Restrictions are entirely in-process and regex-based: `sanitize_query` (`:45`, defined `:123`), a substring test `any(op in query.upper() for op in RESTRICTED_OPERATIONS)` for `DROP|DELETE|UPDATE|ALTER` (`:56`, list at `:6`, → 403), a second regex denylist (`:66`, list at `:9-16`, → 400), and a 5000-char cap (`:76`). The substring test at `:56` is not token-aware — a table named `update_log` trips it, while `DROP/**/TABLE` evades the `\bDROP\s+` regex at `:14`. `CREATE`, `INSERT`, `GRANT`, `TRUNCATE` are permitted by design.

**Authorization on `/ddl` vs `/talkToYourData`: there is none that distinguishes them.** Both are registered through the same wrapper — `/ddl` at `az_ai_search/function_app.py:58-60`, `/talkToYourData` at `:62-64` — and both call `handle_request` (`:43`). `handle_request` calls `authenticate_request` (`:17`), which validates the bearer token and requires only that a `roles` claim and a `upn` claim exist (`:27-34`); the roles are copied into `user_details` (`:32`) and **never compared against anything**. Any authenticated user who can call `/talkToYourData` can call `/ddl`, and both run under the same non-super DB role. The GPT-side instruction that forbids delete/drop/alter is prompt-level only; server-side, the sole enforcement is the regex denylist at `ddl.py:6` and `:9`.

**`/structure`.** Yes, it over-shares. It returns every table name, every column name, every column data type, and the table/column COMMENT text for the entire `public` schema to any authenticated caller (`az_ai_search/endpoints/structure.py:5-21`, executed at `:40`, returned at `:69-74`), with no filtering by user, dataset, or ownership. Note the asymmetry: `information_schema` is explicitly denied to `/talkToYourData` callers (`common.py:550`), yet `/structure` hands them the same catalog contents pre-digested.

## E. Error handling and leakage

Raw exception text is returned in the HTTP body on every SQL failure path:
- `az_ai_search/endpoints/talk_to_your_data.py:42` — body is `f"Database error occurred: {error_message}"` where `error_message = str(e)`; also `:61` for the outer handler.
- `az_ai_search/endpoints/talk_to_your_data_csv.py:62` and `talk_to_your_data_csv_64.py:67` — `f"Unexpected error: {error}"`.
- `az_ai_search/endpoints/ddl.py:93` — `f"Database Query Error: {str(e)}"` returned at `:96-100`; `:110` returns `f"Unexpected Server Error: {str(e)}"`.
- `az_ai_search/endpoints/structure.py:57` — `f"Error executing the query: {error_message}"`.

Practical impact: psycopg2 `OperationalError` text embeds the server host, port, database name, and role name, so a forced connection failure discloses those to the caller. The password itself is not in exception text, and `Config.get_secret` logs only the **secret name** on failure (`az_ai_search/utils/common.py:382`) — no connection-string value is written to logs or responses anywhere I found.

The SQL text does reach durable storage by design: the full statement is stored in `private.audit_trail.operation` (`az_ai_search/utils/db_manager.py:148`) along with the error message (`:160`).

## F. Audit trail

**The claim of a trail recording every query is not accurate.** An `audit_trail` table is used, but it is best-effort and partial.

- Writer: `log_query_to_audit_trail` → `INSERT INTO private.audit_trail` (`az_ai_search/utils/db_manager.py:144-165`; duplicate at `data_ingestion/utils/db_manager.py:255-281`). Fields: `operation` (full SQL), `table_name` (regex-guessed at `:265`/`:283`), `performed_by` (`user_details['Email']`), `status`, `error_message`.
- Called from `finally` blocks: `ddl.py:121`, `talk_to_your_data.py:63-66`, `talk_to_your_data_csv.py:64-68`, `talk_to_your_data_csv_64.py:69-73`, `structure.py:84-86`, and ingestion paths (`ingestion_structured.py:71,95,345,354`).

Ways it is skipped:
1. **Guarded by a truthiness check.** `talk_to_your_data.py:65` logs only `if query:` — the missing/empty-query 400 at `:15-18`, and any malformed-JSON failure where `req.get_json()` throws before `:14`, produce **no** audit row.
2. **All failures swallowed.** `log_query_attempt` catches every exception and downgrades it to `logging.warning` (`az_ai_search/utils/db_manager.py:288-289`); `log_query_to_audit_trail` does the same internally (`:164-165`). An unavailable or absent audit table is invisible to callers and does not block the query.
3. **The table has no creator.** No `CREATE TABLE ... audit_trail` exists in the repo, so on a fresh database every insert fails silently per (2) while queries continue to run normally.
4. **`/ddl`'s own logger can throw first.** `ddl.py:121` calls unconditionally; when `query` is `None`, `query.strip()` at `db_manager.py:148` raises `AttributeError`, caught by (2) — so the missing-query rejection is also unlogged.
5. **Most reads never reach it.** `DBManagersuper.get_data_from_db` (`az_ai_search/utils/db_manager.py:115`) — the path used by every dashboard/filter query in `db_processing.py` — performs no audit logging at all. The trail covers the four text-to-SQL/DDL endpoints and the ingestion writers, not "every query".

Each audit write is also its own connection when `db=None` (`az_ai_search/utils/db_manager.py:284`), doubling connection count on those endpoints.

## G. Patterns

**Canonical pattern for a new DB read:**

1. Add a method to `DBManagersuper` in `az_ai_search/utils/db_manager.py` (or a builder class in `az_ai_search/utils/db_processing.py` when the WHERE clause is dynamic).
2. Hold the SQL as a module-level constant or a triple-quoted literal with `%s` placeholders — e.g. `SODA_SUMMARY_QUERY` at `az_ai_search/utils/db_manager.py:19`.
3. Execute through `get_data_from_db(query, params)` (`:115`), which uses `RealDictCursor` and passes `params or ()` to `cursor.execute` at `:125`.
4. Build any dynamic fragment as **placeholders only**, appending values to a parallel params list — `FilterQueryBuilder._add` (`az_ai_search/utils/db_processing.py:231`) and `build()` (`:425`) are the reference implementation.
5. Enter via `with DBManagersuper() as db:` so the connection closes on every path.

**Deviations from it:**

- Manual `__enter__()` without `__exit__()` — `talk_to_your_data_csv.py:31-32`, `talk_to_your_data_csv_64.py:30-31` (connection leak).
- Raw `cursor.execute(query)` on caller-supplied text — `az_ai_search/utils/db_manager.py:95`, `ddl.py:89`.
- Identifier concatenation instead of `psycopg2.sql.Identifier` — `data_ingestion/utils/db_manager.py:1157,1170,1182`; `ingestion_structured.py:64,84,321,336`; `soda_validation.py:571`. The same file uses `sql.Identifier` correctly at `:611,901,971` — the pattern is known and unevenly applied.
- Two independent copies of `DBManager`/`DBManagersuper`/`log_query_attempt`/`extract_table_name` (`az_ai_search/utils/db_manager.py` and `data_ingestion/utils/db_manager.py`) that have already diverged: the `az_ai_search` copy carries `is_not_valid_query` (dead) and MDE run CRUD; the `data_ingestion` copy carries pooling and the `Status` enum.
- Pooling exists (`data_ingestion/utils/db_manager.py:770,799`) but the HTTP-facing app does not use it.

## Section 9 claim verdicts

| Claim | Verdict | Evidence |
|---|---|---|
| Azure PostgreSQL is the database | **UNVERIFIABLE-FROM-CODE** (PostgreSQL confirmed, "Azure" not) | psycopg2 + PG-specific SQL (`pg_try_advisory_xact_lock`, `data_ingestion/utils/db_manager.py:656`; `PARTITION OF`, `data_ingestion/utils/common.py:528`). The host is read from a Key Vault secret at `az_ai_search/utils/common.py:401-414`; no Azure hostname or `sslmode` appears in any `.py`. |
| `di_file_status_tracking` exists | **CONFIRMED** | `data_ingestion/utils/db_manager.py:100,136,201,218,240`; `az_ai_search/utils/db_processing.py:71,208`. |
| `mde_file_status_tracking` exists | **CONFIRMED** | `az_ai_search/utils/db_manager.py:175,192,209,254`; `data_ingestion/utils/db_manager.py:480,514,539`. |
| An audit-trail table exists | **CONFIRMED (as a target), with a caveat** | Written at `az_ai_search/utils/db_manager.py:156` and `data_ingestion/utils/db_manager.py:272`; never created by any code in the repo, and never read back. |
| Status vocabulary is `STARTED \| IN_PROGRESS \| SUCCESS \| FAILED` | **REFUTED** | The actual enum is `Success, Failed, In Progress, Pending, Completed, Partially Succeeded, Skipped, Delete` (`data_ingestion/utils/db_manager.py:13-21`). No `STARTED` value exists anywhere. Stored values are mixed-case strings (`'In Progress'` literal at `az_ai_search/utils/db_manager.py:178`), and consumers compare case-insensitively (`db_processing.py:511`), so the column is free text, not a constrained vocabulary. |
| `/talkToYourData*` are "SELECT only; returns 403 otherwise" | **REFUTED as stated** | The 403 is real (`talk_to_your_data.py:32`, `csv.py:28`, `csv_64.py:28`) but enforces only "first token is SELECT" + a 16-entry regex denylist (`common.py:651-672`). Stacked statements, `SELECT … INTO`, `INSERT`, `CREATE`, `ALTER`, and `/* */` comments all pass — see Section D. |
| `/ddl` executes DDL while GPT instructions forbid delete/drop/alter | **CONFIRMED that it executes DDL; the prohibition is only partly server-side** | Execution + commit at `ddl.py:89-90`. Server-side enforcement is the substring test at `:56` and the regex list at `:9-16`, both defeatable (`DROP/**/TABLE`). There is **no role check** separating `/ddl` from `/talkToYourData`: both route through `handle_request` (`function_app.py:43,58,62`), which reads `roles` at `:27-32` and never evaluates it. |
