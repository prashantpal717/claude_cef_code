---
paths:
  - "az_ai_search/utils/common.py"
  - "az_ai_search/utils/constants.py"
  - "az_ai_search/utils/auth.py"
  - "data_ingestion/utils/common.py"
---

# Config, auth, clients, logging

Full detail: `<ctx>/docs/architecture/modules/cross-cutting.md`.

## There are two `Config` classes

One per function app (`az_ai_search/utils/common.py`, `data_ingestion/utils/common.py`). They are
read at **import time** with no validation, and they drift. **Changing one does not change the
other** — if a setting is needed in both apps, add it to both and say so in the summary.

- A missing variable is usually a silent `None`, sometimes the literal string `"None"` inside a
  built path, and at two sites a hard import-time `TypeError`. Prefer an explicit failure over a
  silent default when adding a setting.
- **Never read a value as `bool(os.getenv(...))`** — `"false"` is truthy. Compare explicitly.
- Names are inconsistent by convention already (`SHAREPOINT_ClientId` vs `AZURE_CLIENT_ID`). Match
  the neighbouring names rather than normalising.

## Secrets

- Key Vault via `SecretClient`; several settings hold Key Vault **secret names**, not values.
  `get_secret` re-raises rather than falling back — keep it that way.
- `get_azure_credential` falls back to `ClientSecretCredential` from a plaintext `AZURE_CLIENT_SECRET`
  and returns `None` silently if absent. Do not extend the plaintext path; do not add a new fallback.
- Secrets are cached in class-level and module-level globals. Do not log, return, or echo them.

## Auth

Authentication is sound and must stay that way: JWKS-fetched RS256 signing key matched by `kid`, with
issuer and audience both mandatory, and every failure path failing closed.

- **Never add a bypass** — no debug flag, no local-dev short-circuit, no `verify=False`, no
  exception path that returns success.
- Two known gaps, both fine to fix *if that is the task*, not otherwise: `require` is empty so a token
  with no `exp` is accepted, and `get_jwk` is cached forever so key rotation is never picked up.
- `user_details['Roles']` is populated and read by nothing. New endpoints must check it.

## Clients, logging, errors

- Obtain Azure clients through the existing `Config` factory methods, never by constructing an SDK
  client inline.
- **No external call anywhere has a timeout.** Add one to new calls; changing existing calls is a
  separate task.
- Log with the module `logging` calls already in use. Never log a secret, token, connection string,
  full SQL statement, or a bulk list of file names.
- `traceback` is imported in both apps but only ever passed to `logging.debug` — keep it out of
  responses.
