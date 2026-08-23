# ADR 0003 — New HTTP endpoints validate the `roles` claim value

**Status:** Accepted — decision taken 2026-08-18 during agent-context setup (Phase 3, D2)
**Evidence commit:** `05d92e21`

## Context

Authentication in this backend is sound. Bearer tokens are verified with PyJWT against a JWKS
signing key matched by `kid`, with issuer and audience both mandatory, and every failure path fails
closed (`az_ai_search/utils/auth.py:29-60`, `:96-99`). There is **no bypass** — no debug flag, no
local-dev short circuit, no disabling environment variable.

**Authorization does not exist.** `function_app.py:27` checks only that a `roles` claim is *present*
and copies it into `user_details['Roles']` (`:32`), which **nothing anywhere reads**. Any token valid
for the audience therefore reaches every endpoint, including `/ddl`, `/DeleteFile`, `/mde_delete`,
and `/ApplyMetadata` — the last of which deletes and recreates the search index.

Separately, no endpoint scopes results to the caller: there is no tenant predicate in any query and
no tenant column on `private.metadata`. Isolation depends on each environment being deployed with
differently-named containers and indexes (`DISCREPANCIES.md` B1, B4).

## Decision

**New HTTP endpoints must check the value of the `roles` claim, not merely its presence.**

The required role is **not** hardcoded, **not** given a config default, and **not** inferred. `/story`
asks which role gates each new endpoint, every time, and records the answer in the plan. No role
value exists anywhere in the codebase to infer from.

Existing endpoints are **not** retrofitted. That would be a security change across the whole surface
and needs its own review, not a drive-by.

## Rationale

Recorded, because this one was decided rather than observed:

- Following the existing pattern would mean every new endpoint widens an already-broad exposure.
- Inventing a role scheme without knowing the deployed app-registration values would produce checks
  that are wrong, or worse, checks that pass vacuously.
- Asking per story is slower but cannot be silently wrong. Getting authorization wrong is not
  recoverable by a later refactor once callers depend on the behaviour.

The accepted cost is a deliberate inconsistency: new endpoints will be stricter than every existing
one.

## Consequences

- `/story` gains a mandatory question whenever a story adds an endpoint. Stories stall until it is
  answered — intended.
- A role check authenticates *what* a caller may do; it does **not scope which rows they see**. Tenant
  scoping remains unresolved (`OPEN-QUESTIONS.md` Q2). Do not treat a role check as having solved it.
- `/security-review-backend` continues to report the unauthorized existing endpoints as findings.
  Those findings are for a human to triage, not for a story to fix in passing.
