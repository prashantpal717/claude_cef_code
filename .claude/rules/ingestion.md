---
paths:
  - "data_ingestion/function_app.py"
  - "data_ingestion/processes/__init__.py"
  - "data_ingestion/processes/ingestion_sharepoint_sync.py"
  - "data_ingestion/processes/ingestion_unstructured.py"
  - "data_ingestion/processes/ingestion_structured.py"
  - "data_ingestion/processes/delete_file.py"
  - "data_ingestion/utils/blob_processing.py"
  - "data_ingestion/utils/libreoffice.py"
  - "data_ingestion/utils/status_tracker.py"
---

# Ingestion pipeline conventions

Full detail: `<ctx>/docs/architecture/modules/ingestion.md`.

## Stage order — do not reorder

SharePoint discovery (Graph) → blob landing → LibreOffice conversion → Document Intelligence OCR →
**PII redaction of OCR output** → summary → semantic chunk → embeddings → JSONL append → index upload.

PII redaction runs **on OCR output**, never before OCR. It overwrites matched spans with equal-length
spaces and covers only `Person`, `USPhoneNumber`, and `Email`. Do not describe it as general PII
removal, and do not move it.

## Adding a trigger

Register in `function_app.py` with the matching decorator and take the schedule, queue name, or
container from `Config.*` — **never a literal**. Every existing schedule and container name is
env-driven. Add the new setting to both `local.settings.json` files' key list only if asked; do not
open those files.

## Status values

The `Status` enum has eight members: `Success, Failed, In Progress, Pending, Completed,
Partially Succeeded, Skipped, Delete`. Use the enum, never a bare string — `deletion_status` uses raw
strings and is the deviation, not the pattern. There is no `STARTED`.

## Traps that will bite

- **Feature flags are read as `bool(os.getenv(...))`**, so `"false"` evaluates **true**.
  `IS_PII_TEXT_REDACTION` and `DB_IS_CREATE_TABLE` cannot be switched off by setting them to
  `"false"`. Do not add a flag using this pattern; do not assume an existing flag is off.
- **Both `process_*_file` entry points swallow top-level exceptions without re-raising**, so the
  poison-queue retry path never fires. If a task needs failures to retry, this is the cause — raise
  it rather than silently changing exception handling across the pipeline.
- **Document Intelligence has no retry and no timeout**, and neither does anything else here. Adding
  one to a new call is welcome; changing existing calls is a separate task.
- `libreoffice.py` runs `apt-get install` at invocation time. Do not extend that pattern.
- Temp files are cleaned on both success and failure paths — preserve that. One handler can call
  `os.path.exists(None)`; do not copy its shape.
- Only JSONL is written, never plain JSON, and it is **appended**. A rewrite would corrupt prior runs.
