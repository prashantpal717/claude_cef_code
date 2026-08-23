---
paths:
  - "az_ai_search/utils/metadata_validation.py"
  - "az_ai_search/utils/metadata_view.py"
  - "data_ingestion/processes/metadata_processing.py"
---

# Metadata subsystem conventions

Full detail: `<ctx>/docs/architecture/modules/metadata.md`. Read it before changing anything here —
this subsystem has more undocumented behaviour than any other.

## Invariants that must not break

- **Folder/file merge happens in exactly one place.** Do not reimplement it. Folder inheritance
  resolves deepest-ancestor-wins; the File sheet then wins.
- **File-level precedence is row-granular, not field-granular.** A file listed on the File sheet takes
  that entire row, and blank cells arrive as `None` and *erase* folder-inherited values rather than
  falling through. This is existing behaviour — do not "fix" it without being asked, and do not
  describe it to a stakeholder as field-level merge.
- **The merged result is persisted, not computed on read.** Both readers consume the stored snapshot.
  A change to merge logic has no effect until metadata is re-applied.
- **Metadata is applied only on explicit user action** (`/ApplyMetadata`), never on ingest. Newly
  ingested files legitimately show "Not Added". That is specified behaviour, not a bug.
- **`Applied` / `Not Added` is derived at read time** from whether any attribute is non-null. There is
  no metadata status column, no status enum, and no `Stats_msg` anywhere — despite what design docs
  say.
- **Null semantics: the attribute key is always present with a JSON `null` value.** Never emit `"-"`,
  `""`, or omit the key. Dashes are a rendering concern for the client.
- **The response carries the dynamic column set alongside the rows.** Attribute names are data, not
  schema. Never hardcode a column list.

## Workbook validation is deliberately parked

Validation exists twice and the two diverge: the API side enforces sheet and header parity, duplicate
keys, and file-must-already-be-ingested; the worker side tolerates mismatch via union back-fill and
its blank-header check is unreachable dead code.

**Neither side is canonical (decision D7). Do not extend either.** A task needing new workbook
validation stops and asks which side owns the rule.

Sheet names are `"Folder metadata"` and `"File metadata"`; key columns are `"Folder name"` and
`"File name"` — spaced, not snake_case.

## Known traps

- The snapshot is keyed by **bare file name**, so same-named files in different folders collide.
- `searchable=True` on a metadata index field is **silently discarded** by `SimpleField`; those
  attributes are filterable and facetable but not full-text searchable.
- `create_search_index` early-returns when the index exists, so a per-file call can never add a field
  to a live index — only the explicit delete-and-recreate path can.
- `/ApplyMetadata` deletes and recreates the search index, and any authenticated caller can trigger
  it. Treat it as a destructive operation.
- KPI aggregates are computed over the **unfiltered** set, and `last_updated` is the snapshot's
  global timestamp, not per-file.
