---
paths:
  - "az_ai_search/function_app.py"
  - "az_ai_search/endpoints/__init__.py"
  - "az_ai_search/endpoints/sca_api.py"
  - "az_ai_search/endpoints/delete_file.py"
---

# HTTP endpoint conventions

Two layers with different conventions. Match the layer you are editing.
Full detail: `<ctx>/docs/architecture/modules/http-surface.md`.

## Native Functions route (ChatGPT Action surface)

1. Write `<name>_code(req, user_details) -> func.HttpResponse` in `az_ai_search/endpoints/<name>.py`.
2. Export it from `endpoints/__init__.py`.
3. Register in `function_app.py` with `@app.route(route="<name>", methods=[...])` whose body is the
   single line `return handle_request(req, endpoints.<name>_code)`.

`handle_request` is the auth gate. Never put logic in the decorated function; never bypass
`handle_request`. SQL-touching handlers add `log_query_attempt` in a `finally`.

## Flask route (web-client surface, `/sca-api/<route>`)

```python
@app.route("/X", methods=["POST"])
@auth_validation()
def h(**kwargs): ...
```

- Read the body with `request.get_json(silent=True) or {}`. Validate explicitly — reject, do not coerce.
- Return `jsonify({...}), <status>`. Success is `{"status": "success", ...}`; failure is
  `{"status": "error", "message": "<API> failed"}`.
- Identity is `kwargs['User']['Email']`. `@auth_validation()` does **not** authenticate — it only
  reads the header that `wsgi_with_user` already overwrote. Real authentication happened upstream.
- The `mde_*` routes use a `(dict, status)` handler-tuple form. It is the cleaner variant; prefer it
  for new routes and do not retrofit the others.

## Rules for both layers

- **Do not put `str(e)` in a response.** ~25 existing paths do; do not add the 26th. Log the detail,
  return a generic message. psycopg2 errors carry host, database, and role names.
- **New endpoints check the value of the `roles` claim.** Ask which role gates the endpoint.
- **No endpoint paginates and none scopes results to the caller.** If a task needs either, mark it
  `BLOCKED` and ask — do not invent a scheme and do not silently return everything.
- Keep the route path and any docstring in agreement. `mde.py` docstrings already name routes that
  do not exist (`/sca-api/mde/list` vs the real `/mde_list`); do not copy that.
- There is no request-size cap and no rate limiting in the app. Do not assume APIM covers a new
  unbounded input — bound it here.
