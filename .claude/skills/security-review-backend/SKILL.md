---
name: security-review-backend
description: Adversarial security review of a backend diff against this codebase's known exposure profile. Reports findings with severity and path:line. Reports only; never fixes.
---

# /security-review-backend

Reviews a diff against the organisation's scan list, mapped to *this* architecture. The full
checklist lives in `checklist.md` beside this file — **read it when you run**, not before.

**This skill reports. It does not fix.** Findings in existing code go to `OPEN-QUESTIONS.md`.

---

## 1. Scope the diff

```bash
git -C <repo-root> diff --stat main...HEAD -- Supercharged_Code/SCA.Functions
git -C <repo-root> diff main...HEAD -- Supercharged_Code/SCA.Functions
```

Review **the change**, plus any existing code whose safety the change now depends on. Do not review
the whole repository.

Exclude `venv/`, `.venv/`, `site-packages/`, `__pycache__/`, `Supercharged_BE_Demo/`.

## 2. Run existing tooling

There is **no SAST, linter, type checker, or dependency scanner in the product repo**, and none may
be added to it. Say so in the report rather than implying tooling ran.

If the sidecar venv exists, a dependency check is available and worth running:

```bash
<ctx>/.venv/Scripts/python -m pip list --outdated
```

Report advisories; **never upgrade anything.**

## 3. Read `checklist.md` and work it

Delegate to the `security-reviewer` subagent for an independent adversarial pass, then reconcile.
The checklist is ordered by this system's actual exposure, `[P0]` first.

For each item: does this diff introduce it, worsen it, or depend on something already broken?

## 4. Reason about bypasses concretely

For any validator, denylist, or regex the diff touches or relies on, state on paper whether these
slip through, citing the code:

- stacked statements (`; DROP`, `; INSERT`), `SELECT ... INTO`
- comment terminators — `--` with a leading space, and `/* */`
- leading whitespace, mixed case, a leading `(`
- OData boolean widening: appending `or true` to a filter
- path traversal: `../`, absolute paths, UNC paths

A regex denylist is not a parser. Say which it is.

## 5. Report

Group by severity, most severe first. Every finding needs:

- **Severity** — Critical / High / Medium / Low
- **`path:line`**
- **The concrete failure** — inputs or state → wrong outcome. Not "could be unsafe".
- **New or pre-existing** — introduced by this diff, or already there and now relied upon

Then state plainly what you checked and found **clean**. A review that only lists problems reads as
if everything is broken.

**Do not produce style preferences or speculative hardening.** A reviewer asked to find problems will
always find some. If the diff is clean, say it is clean.

---

## Known-broken baseline — do not re-report as new

These are documented in `DISCREPANCIES.md` and `OPEN-QUESTIONS.md`. Report them **only** if the diff
touches, worsens, or newly depends on them:

- `is_valid_query` SELECT-only is a regex denylist and is bypassable (B5)
- No authorization anywhere; `roles` is existence-checked only (B4)
- `/ddl` reachable by any valid token (A8)
- OData `refine` validates field names only; operators unvalidated, values unescaped (B6)
- No tenant scoping in the application (B1)
- `str(e)` returned to callers on ~25 paths
- No timeout on any external call
- Prompt templates interpolate untrusted content undelimited
- `audit_trail` has no `CREATE TABLE` in the repo (B7)
- `local.settings.json` tracked with apparent live credentials (Q1)

**Do report** if the diff adds a 26th `str(e)` path, a new unauthenticated route, a new interpolated
SQL site fed by HTTP input, or a new unbounded caller-controlled parameter.
