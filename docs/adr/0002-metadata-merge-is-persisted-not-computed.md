# ADR 0002 — Merged metadata is persisted as a snapshot, not computed on read

**Status:** Accepted (observed in code, not a decision taken here)
**Date recorded:** 2026-08-18 · **Evidence commit:** `05d92e21`

## Context

Metadata arrives as a two-sheet workbook: folder-level rows and file-level rows. Every consumer —
the metadata view, the search index — needs the *final* value per file after folder inheritance and
file-level override are resolved.

That resolution could happen on every read, or once at apply time.

## Decision

It happens **once, at apply time**, and the result is persisted.

The merge is a three-step chain in exactly one place. Folder metadata resolves by walking path
segments deepest-to-shallowest and breaking at the first match, so the **deepest ancestor wins**
(`data_ingestion/processes/metadata_processing.py:296-328`, specifically `:311-316`). Folder metadata
is then stamped onto each file (`ingestion_sharepoint_sync.py:495-496`). Finally the File sheet
**replaces the entire dict** for any file it lists (`metadata_processing.py:337-341`).

The collapsed result is written to `private.metadata.data` with `isrowactive` versioning — the prior
active row is flipped false and a new active row inserted (`:386-407`, called from `:548`).

Both readers consume the stored snapshot and never re-derive inheritance
(`az_ai_search/utils/metadata_view.py:32-38`, `ingestion_unstructured.py:1026-1054`).

## Rationale

**Not recorded.** The versioned-row pattern suggests auditability or cheap reads were wanted, but no
comment or document says so, and that is not asserted here as fact.

## Consequences

These are the ones that catch people, and all are evidenced:

- **Changing merge logic has no effect until metadata is re-applied.** A code fix appears to do
  nothing. This is the most common way to lose an afternoon here.
- **Precedence is row-granular, not field-granular.** Because the File sheet replaces the whole dict,
  a blank cell arrives as `None` (`:333`) and **erases** a folder-inherited value instead of falling
  through to it. Stakeholders describing "file-level overrides folder-level" usually mean
  field-level. They are not the same thing, and the code implements the row-level version.
- **The snapshot is keyed by bare file name**, so two files with the same name in different folders
  collide.
- Applying metadata deletes and recreates the search index (`:461-467`) — a destructive operation
  that any authenticated caller can trigger.
- A data-only change with no JSONL diff reindexes nothing (`:479-481`).

## Alternatives not taken

Computing the merge on read, or storing both raw layers and resolving in the query. No evidence
either was considered. Note that the response deliberately carries the **computed final** value, not
the raw layers — so a client cannot re-derive precedence itself.
