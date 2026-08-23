---
name: new-action-route
description: Scaffold a new native Azure Functions HTTP route on the ChatGPT Action surface. Flags the OpenAPI contract change this implies for four custom GPTs.
---

# New native Functions route (ChatGPT Action surface)

8 routes exist. This is the GPT-facing surface — **not** the web-client API. If the caller is the
Angular client, use `new-flask-route` instead.

## Stop first — this is a contract change

Four custom GPTs consume this surface via OpenAPI schemas in
`Supercharged_Scripts/GPTs/{Data_Analyzer, Discover_AI, Insight_Bridge, Table_Wiz}`.

- Adding a route means a **schema update outside this backend**. Say so explicitly in the plan and
  the PR.
- Changing an existing route's response shape is a **breaking change** for those GPTs.
- The public path is `/<env>/data-analyzer/<route>`. That prefix is imposed by APIM;
  `host.json` sets `routePrefix: ""` and the prefix appears nowhere in backend code.

Also ask: **which role gates this endpoint?** Mandatory, ADR-0003, no default.

## Three edits, in order

**1.** `az_ai_search/endpoints/<name>.py`

```python
import azure.functions as func, json, logging

def <name>_code(req: func.HttpRequest, user_details: dict) -> func.HttpResponse:
    try:
        body = req.get_json()
        # validate explicitly; return 400 on validation failure, not 500
        # check the roles claim value from user_details
        return func.HttpResponse(json.dumps(result), status_code=200,
                                 mimetype="application/json")
    except Exception:
        logging.exception("<name> failed")
        return func.HttpResponse("<name> failed", status_code=500)
```

**2.** `az_ai_search/endpoints/__init__.py` — export it.

**3.** `az_ai_search/function_app.py` — register it. The decorated body is **exactly one line**:

```python
@app.route(route="<name>", methods=["POST"])
def <name>(req: func.HttpRequest) -> func.HttpResponse:
    return handle_request(req, endpoints.<name>_code)
```

## Rules

- **Never put logic in the decorated function** and never bypass `handle_request` — it is the
  authentication gate.
- A validation failure returns **400**. `index_search_multi_doc` returns 500 labelled "Error creating
  search client" for this case; that is a bug, not the pattern.
- Index, container, and model names come from `Config`, resolved **server-side**. Never read an index
  name from the request body — that would create the cross-client exposure this codebase currently
  avoids.
- Bound every caller-controlled numeric or list parameter.
- If the handler touches SQL, add `log_query_attempt` in a `finally`, matching the existing SQL
  handlers.
- Never return `str(e)`.

## After

Update `docs/architecture/modules/http-surface.md`, re-pin `.docmap.json`, and state the required
OpenAPI schema change in the PR description.
