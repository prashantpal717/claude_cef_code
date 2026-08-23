---
paths:
  - "az_ai_search/endpoints/index_search_multi_doc.py"
  - "az_ai_search/endpoints/index_search_faceted.py"
  - "az_ai_search/endpoints/highlight_file.py"
  - "az_ai_search/endpoints/highlight_file_cleanup.py"
---

# Search and retrieval conventions

Full detail: `<ctx>/docs/architecture/modules/rag-retrieval.md`.

## Non-negotiables

- **The index name is resolved server-side** from `Config.unstructured_index` at module scope. It is
  **never** read from the request body. Do not add a body field for it — that would create the
  cross-client exposure this codebase currently does not have.
- **The `refine` / OData filter is the sharpest edge here.** `validate_filters` checks field *names*
  against the live index schema and nothing else: operators are a flat allow-list applied to any
  field, structure is unvalidated, and **no value is ever escaped** before the string is concatenated
  into `search(filter=...)`. A caller can already append `or true`.
  - Do not widen the keyword allow-list.
  - Do not add a new caller-supplied filter surface without escaping values.
  - If a task needs per-user or per-tenant scoping, it must be applied **server-side**, not by
    trusting `refine`.
- **Bound anything a caller controls.** `k_nearest_neighbors` is currently unbounded from the request
  body. New numeric or list parameters get an explicit cap.

## Patterns to follow

- Validate the body with the existing allow-list helper before touching a client, and return **400**
  on a validation failure. `index_search_multi_doc` returns 500 labelled "Error creating search
  client" for this case — that is a bug, not the pattern; `index_search_faceted` gets it right.
- Vector fields are discovered from the live schema by EDM type rather than hardcoded. Keep it that
  way; a new index field should not require a code change here.
- Semantic reranking is best-effort: it degrades to hybrid, then plain, on error. Preserve that
  ladder. The semantic configuration name `"my-semantic-config"` is a literal — if you change it,
  change it where the index is built too (`ingestion_unstructured.py`).
- `use_hybrid_query` is caller-supplied and defaults to pure vector. Do not assume hybrid is on.

## Known traps

- `select` returns every non-vector field automatically. Adding a field to the index exposes it to
  search callers with no further change — check before adding one.
- `search.in` / `search.ismatch` are on the allowed-keyword list but the tokenizer splits on `.`, so
  they are always rejected. Do not "fix" this as a side quest; note it if a task needs them.
