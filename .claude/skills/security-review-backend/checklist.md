# Backend security checklist — mapped to this codebase

The organisation's scan list, filtered to what a backend reviewer can assess in code and translated
into concrete checks against *this* architecture. `[P0]` items are what this system is most exposed
to. Read this when `/security-review-backend` runs.

---

## Injection and query construction

### [P0] SQL injection
- Is any HTTP-derived value interpolated into SQL? **This is the one absolute rule** — guardrails
  require parameter binding regardless of surrounding style.
- New `f"..."`, `%`, `.format()`, or `+` in a SQL string: where does each substituted value come from?
- If the diff touches `is_valid_query` or the denylist in `az_ai_search/utils/common.py`: has the gate
  been **widened**? Never permit a new statement type or raise the length cap.
- Baseline to reason against, not re-report: the gate is `startswith("SELECT")` + regex denylist;
  `INSERT`, `CREATE`, `ALTER`, `GRANT`, `TRUNCATE`, `INTO`, `;`, `/* */` are absent; `cursor.execute`
  runs multi-statement strings.
- Is `/ddl` reachable by a caller who should not have it? Is the dead stricter validator at
  `az_ai_search/utils/db_manager.py` newly wired up (behaviour change for every caller)?

### [P0] OData filter injection
- Any new caller-supplied filter surface? It inherits the existing exposure: field **names** are
  validated against the live schema, operators are a flat allow-list, structure is unvalidated, and
  **values are never escaped**.
- Was the allowed-keyword list widened?
- Is `refine` — or any client-supplied filter — being relied on for per-user or per-tenant scoping?
  It cannot be: a caller can append `or true`. Scoping must be server-side.
- Does a new index field become filterable, and therefore reachable, unintentionally?

### [P0] Prompt injection via ingested content
- Does the diff put document text, metadata values, taxonomy entries, or file names into a prompt?
- Is that content delimited and marked as untrusted? Baseline: it is not, and `{master_dictionary}`
  lands in the **system** message.
- Can content originating in an ingested document trigger a downstream action — a tool call, a SQL
  statement, a write, a SharePoint upload?

### Command injection
- Any new `subprocess` call. Baseline: no `shell=True` anywhere; user-derived filenames reach argv,
  making it an argument-injection surface. Does the diff introduce `shell=True` or a shell string?
- `libreoffice.py` runs `apt-get install` at invocation. Does the diff extend that pattern?

## AuthN / AuthZ

### [P0] Cross-client data access
- Is an index name, container, schema, or table name taken from a **request body**? Baseline: index
  name is server-side from `Config`, and it must stay that way.
- Does a new read endpoint scope results server-side? Baseline: nothing does; there is no tenant
  column and no tenant predicate.

### Authorization
- **Does a new endpoint check the *value* of the `roles` claim?** Required by ADR-0003. Presence-only
  is the old pattern and is not acceptable for new code.
- Is a destructive operation (delete, index recreate, DDL) reachable without a role check?
- IDOR: is an identifier from the caller — `file_name`, `chunk_id`, blob path, run id — used to fetch
  or delete without an ownership check? Baseline: `mde_delete_code` accepts `user_id` and ignores it.

### Token validation
- Any new route bypassing `handle_request` or the WSGI bridge?
- Is signature, issuer, or audience verification weakened anywhere? Is `verify_signature=False`,
  `options={"verify_..."}`, or an unsigned algorithm introduced?
- Any debug flag, env var, or exception path that returns authenticated on failure? Baseline: none
  exists and none may be added.
- Known gaps — report only if the diff touches them: empty `require` accepts a token with no `exp`;
  `get_jwk` is cached forever so key rotation never applies.

## Input handling

### [P0] File upload and path traversal
- Is a blob path, SharePoint path, or local path built from caller-supplied input? Check `../`,
  absolute paths, and UNC.
- Extension, MIME, and magic-byte validation on new upload paths; size limits.
- Is a filename echoed into a Graph API path unsanitised?

### Unbounded input
- Every new caller-controlled numeric or list parameter needs an explicit cap. Baseline:
  `k_nearest_neighbors` is unbounded; do not add more.
- Search-term length, facet count, page size, request body size. **The application has no
  request-size cap and no rate limiting** — APIM is the only one, so it is a single point of failure,
  not defence in depth.
- Schema validation at the boundary: reject, do not coerce.

## Output handling

### [P0] Excessive data exposure
- **Does the diff add a `str(e)` to a response?** Baseline is ~25 paths; do not add another.
  psycopg2 errors carry host, database, and role names.
- Stack traces, SQL text, connection strings, internal paths in any response body.
- Raw DB rows returned where a shaped response was intended.
- Does `select` on a search query newly expose a field? Baseline: every non-vector field is returned
  automatically.

### Stored XSS and content type
- Metadata attribute values originate in a user-supplied workbook — untrusted on the way out.
- Correct `Content-Type`; no HTML rendering path; escaping where output reaches a browser.

### Headers and CORS
- `X-Content-Type-Options`, `X-Frame-Options` / CSP, `Cache-Control` on sensitive responses. APIM may
  add these — verify rather than assume, and note a gateway header does not make the application one
  redundant.
- CORS: explicit allow-list, never `*` alongside credentials.

## Secrets and configuration

### [P0] Hardcoded credentials
- Scan the diff for credentials in source, config, tests, and fixtures. **Report the variable name
  and `path:line` only — never the value.**
- Baseline: `local.settings.json` is tracked and appears to hold live values (`OPEN-QUESTIONS.md`
  Q1). Never open it.
- Does the diff add a plaintext credential fallback? Baseline: `get_azure_credential` already falls
  back to `ClientSecretCredential` from a plaintext `AZURE_CLIENT_SECRET`; do not extend it.
- Is a secret newly cached in a module or class global, logged, or returned?

## Data protection and logging

- Does the diff log a secret, token, connection string, full SQL statement, or PII? **File names may
  themselves be PII** — check before logging or returning them in bulk.
- PII redaction covers only `Person`, `USPhoneNumber`, `Email`, and runs on OCR output. The raw
  document stays in the input container. Does the diff move, widen, or bypass that stage?
- Temp files cleaned on **both** success and failure paths.
- Audit: does the diff rely on `audit_trail` as evidence? It has no `CREATE TABLE` in the repo and
  inserts fail silently. Conversely `private.llm_audit_logs` stores **full prompts and responses** —
  does the diff send anything sensitive there?

## Supply chain

- New dependency: is it pinned, and does it carry a known critical advisory? **Report only; never
  upgrade, and never edit `requirements.txt`.**
- Neither app pins versions and there is no lockfile. That is pre-existing.

## Reliability that is security-adjacent

- **Does every new external call have an explicit timeout?** Baseline: none anywhere, and `host.json`
  sets `functionTimeout: "-1"`, so a hung dependency hangs the function indefinitely.
- Retry and backoff on new Azure OpenAI, AI Search, Document Intelligence, and Language Service calls.
- Token and cost bounds on new LLM calls.
- Connection lifecycle: does the diff copy the `__enter__` without `__exit__` shape that leaks a
  PostgreSQL connection per request?
