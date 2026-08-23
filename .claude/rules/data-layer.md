---
paths:
  - "az_ai_search/endpoints/ddl.py"
  - "az_ai_search/endpoints/structure.py"
  - "az_ai_search/endpoints/talk_to_your_data.py"
  - "az_ai_search/endpoints/talk_to_your_data_csv.py"
  - "az_ai_search/endpoints/talk_to_your_data_csv_64.py"
  - "az_ai_search/utils/db_manager.py"
  - "az_ai_search/utils/db_processing.py"
  - "data_ingestion/utils/db_manager.py"
---

# Database and SQL conventions

Full detail: `<ctx>/docs/architecture/modules/data-layer.md`. Read it before changing a query.

## SQL construction

- **Any value that came from an HTTP request is bound as a parameter.** No exceptions, regardless of
  what the surrounding code does. This is the one rule that overrides local style.
- For everything else, **match the surrounding file** (decision D4). Some files use
  `psycopg2.sql.Identifier` correctly; 19 sites interpolate. Do not refactor either way as a side
  quest — a security review will report the interpolated sites separately, and that is intended.
- Where a dynamic table or column name is unavoidable and the file has no `Identifier` precedent,
  route it through the existing `normalize_name` validator rather than inventing a new one.

## The SELECT-only gate — do not touch

`is_valid_query` is length + `startswith("SELECT")` + a regex denylist. It is **already bypassable**:
`INSERT`, `CREATE`, `ALTER`, `GRANT`, `TRUNCATE`, `INTO`, `;` and `/* */` are absent from the
denylist, and `cursor.execute` runs multi-statement strings.

- **Never relax it.** Do not remove a pattern, do not raise the length cap, do not add a statement type.
- **Never "improve" it either** unless hardening it is the assigned task — a partial fix here reads
  as a security change and needs review, not a drive-by.
- A stricter validator exists at `az_ai_search/utils/db_manager.py` with zero callers. Do not wire it
  up opportunistically; that changes behaviour for every caller.

## Connections and transactions

- Use the context manager. Two endpoints call `db.__enter__()` without `__exit__` and leak a
  connection per request — do not copy that shape.
- Close on failure paths too. No connection pooling exists; assume every connection is scarce.
- There is **no migration mechanism**. Tables are created by application code gated on
  `DB_IS_CREATE_TABLE`. A new table means new creation code plus a note in the module doc — and that
  flag is read as `bool(os.getenv(...))`, so `"false"` enables it.

## Errors and audit

- Do not return `str(e)`; psycopg2 messages carry host, database, and role.
- `audit_trail` has **no `CREATE TABLE` anywhere in the repo**, so inserts fail silently on a fresh
  database and `get_data_from_db` never logs at all. Do not rely on the audit trail as evidence that
  something was recorded.
