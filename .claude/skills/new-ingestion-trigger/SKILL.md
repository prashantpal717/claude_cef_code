---
name: new-ingestion-trigger
description: Scaffold a new timer, queue, or blob trigger in the data_ingestion Function App, with the Config-driven binding and Status enum conventions this codebase requires.
---

# New trigger in `data_ingestion`

12 triggers exist in `data_ingestion/function_app.py` — 4 timers, 4 queue (incl. poison), 5 blob.
This app has **no HTTP surface**. Detail: `<ctx>/docs/architecture/modules/ingestion.md`.

## The one rule that matters most

**Every binding value comes from `Config`, never a literal.** No cron expression, queue name,
container name, index name, or model name is hardcoded anywhere in this codebase, and that is what
lets each environment be configured independently.

```python
@app.schedule(schedule=Config.schedule_your_thing, arg_name="mytimer",
              run_on_startup=False, use_monitor=True)
def Your_Thing_TimerTrigger(mytimer: func.TimerRequest) -> None:
    try:
        processes.your_thing()
    except Exception:
        logging.exception("Your_Thing_TimerTrigger failed")

@app.queue_trigger(arg_name="msg", queue_name=f"{Config.YOUR_QUEUE_NAME}",
                   connection="AzureWebJobsStorage")
def Your_Thing_QueueTrigger(msg: func.QueueMessage) -> None: ...

@app.blob_trigger(arg_name="blob", path=f"{your_container_name}/{{name}}",
                  connection="AzureWebJobsStorage")
def Your_Thing_BlobTrigger(blob: func.InputStream) -> None: ...
```

Add the setting to **both** `Config` classes if both apps need it — they are separate and they drift
(see `new-config-setting`). Do not open `local.settings.json`.

## Status tracking

Use the `Status` enum from `data_ingestion/utils/db_manager.py:13-21` — eight members: `Success,
Failed, In Progress, Pending, Completed, Partially Succeeded, Skipped, Delete`. **Never a bare
string.** `deletion_status` uses raw strings and is the deviation, not the pattern. There is no
`STARTED`.

Status is the idempotence gate across these pipelines: `Completed` and `Failed` are not reprocessed.
If your trigger changes status semantics, say so explicitly — it changes reprocessing behaviour.

## Traps specific to this app

- **`maxDequeueCount: 1`** — a failed queue message goes straight to poison with no retry.
- **Both `process_*_file` entry points swallow top-level exceptions without re-raising**, so the
  poison path never actually fires. If your trigger needs failures to retry, raise it as a question
  rather than quietly changing exception handling across the pipeline.
- **Never read a flag as `bool(os.getenv(...))`** — `"false"` is truthy. Two existing flags have this
  bug; do not add a third.
- **No external call anywhere has a timeout.** Add one to yours.
- Clean up temp files on **both** success and failure paths.
- JSONL output is **appended**. A rewrite corrupts prior runs.

## Registering the disable switch

Deployed triggers carry an `AzureWebJobs.<FunctionName>.Disabled` app setting. Name your function to
match the existing convention — `<Area>_<Thing>_<TriggerType>` — and mention the new setting in the
PR so it can be added to each environment.

## After

Update `docs/architecture/modules/ingestion.md` and `docs/architecture/data-flows.md`, then re-pin
`.docmap.json`.
