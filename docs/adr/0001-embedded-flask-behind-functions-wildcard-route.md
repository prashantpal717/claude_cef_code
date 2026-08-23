# ADR 0001 — An embedded Flask app is served behind a single Functions wildcard route

**Status:** Accepted (observed in code, not a decision taken here)
**Date recorded:** 2026-08-18 · **Evidence commit:** `05d92e21`

## Context

`az_ai_search` must serve two very different clients: ChatGPT Enterprise custom GPTs calling
Actions, and the Angular web client. The two need different request shapes, different error
envelopes, and different route ergonomics.

## Decision

The app is an Azure Functions v2 application (`function_app.py:15`). Eight native `@app.route`
handlers serve the GPT Action surface (`:54-83`). A **ninth** route,
`@app.route(route="sca-api/{*route}")` (`:104`), captures everything under `/sca-api/` and bridges it
into a full Flask application (`endpoints/sca_api.py:15`) via `WsgiMiddleware`, after
re-implementing the authentication check inline and injecting the authenticated email into the WSGI
environ (`utils/auth.py:63-68`, wired at `function_app.py:118-120`).

Thirteen Flask routes serve the web client from inside that bridge.

## Rationale

**Not recorded anywhere.** No commit message, comment, README, or design document explains why this
shape was chosen. Plausible motivations — one deployment unit, Flask's routing ergonomics for a
chattier client, incremental migration — are **not** evidenced, and are deliberately not asserted
here.

What *is* evidenced: the two surfaces genuinely differ. Native handlers take
`(req, user_details)` and return `HttpResponse`; Flask handlers take `**kwargs` and return
`jsonify(...), status`. They are not interchangeable.

## Consequences

- **Every supplied design document describes only the native layer.** Roughly half the HTTP surface,
  and three whole subsystems reached through it, are undocumented. This is the largest single source
  of scoping error for a new story (`DISCREPANCIES.md` B2).
- **Authentication is implemented twice.** `handle_request` (`:43-52`) guards the native routes; the
  bridge re-implements the same check inline (`:109-116`) and drops `Roles` while doing so. A change
  to one does not change the other.
- `@auth_validation()` inside Flask performs **no** validation. It reads a header that the bridge
  already overwrote. It is safe only because of that ordering — which is not obvious at the call
  site.
- Adding a web-client endpoint means a Flask route only; adding a GPT Action endpoint means a native
  handler, an `endpoints/__init__.py` export, and a `function_app.py` registration.

## Alternatives not taken

Two separate Function Apps, or Flask routes promoted to native Functions routes. No evidence exists
that either was considered.
