---
name: new-flask-route
description: Scaffold a new web-client API route in the embedded Flask app, reached at /sca-api/<route>. Includes the mandatory roles check that new endpoints require.
---

# New Flask route (`/sca-api/<route>`)

The web-client API. 13 routes exist in `az_ai_search/endpoints/sca_api.py`. Detail:
`<ctx>/docs/architecture/modules/http-surface.md`.

## Before you write

Ask, and do not default:

1. **Which role gates this endpoint?** Mandatory — ADR-0003. No role value exists in code to infer
   from.
2. **Does it return a list?** Then confirm scope. No endpoint paginates and none filters
   server-side; do not invent either (decision D3).

## Shape

```python
@app.route("/YourRoute", methods=["POST"])
@auth_validation()
def your_route(**kwargs):
    try:
        body = request.get_json(silent=True) or {}
        # validate explicitly — reject, do not coerce
        # check the roles claim value here
        result = ...
        return jsonify({"status": "success", "data": result}), 200
    except ValueError as e:
        logging.warning("YourRoute validation failed")
        return jsonify({"status": "error", "message": "Invalid request"}), 400
    except Exception:
        logging.exception("YourRoute failed")
        return jsonify({"status": "error", "message": "YourRoute failed"}), 500
```

Prefer the `(dict, status)` handler-tuple form used by the `mde_*` routes — it is the cleaner
variant. Do not retrofit the other routes to match.

## Rules

- **`@auth_validation()` does not authenticate.** It reads `X-User-Email`, which the WSGI bridge
  already overwrote with the verified identity. Real authentication happened upstream in
  `function_app.py`. Never rely on this decorator for security, and never trust a client-supplied
  header.
- Identity is `kwargs['User']['Email']`.
- **Never put `str(e)` in the response.** ~25 existing paths do. Log the detail; return a generic
  message. psycopg2 errors carry host, database, and role names.
- Bound anything the caller controls — the app has no request-size cap and no rate limiting.
- Any HTTP-derived value reaching SQL is **bound as a parameter**, whatever the surrounding file does.
- The route is reached at `/sca-api/YourRoute`. Keep any docstring in agreement with the real path —
  `mde.py` docstrings already name routes that do not exist; do not copy that.

## After

- Note that the Angular client must be updated separately — that is frontend work and out of scope.
- Update `docs/architecture/modules/http-surface.md` and re-pin `.docmap.json`.
