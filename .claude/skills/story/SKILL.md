---
name: story
description: Turn a pasted Azure DevOps user story into a triaged backend contract, a plan, and an implementation. Separates backend work from frontend, asks about every gap instead of guessing.
disable-model-invocation: true
---

# /story — ADO story → backend contract → plan → implementation

Stories here arrive UI-first, verbose, partly contradictory, and with the backend work left
implicit. Roughly a third of acceptance criteria carry backend work and **none of them name an
endpoint**. That is normal, not unusual.

Work the steps in order. **Do not skip a gate.** Getting scope wrong is the most expensive error
available here.

---

## 1. Restate

Produce a structured spec:

- **Story ID and title** (ask if not given — `/ship` and the plan filename need it).
- **Goal** in one sentence, and who benefits.
- **Acceptance criteria as a numbered checklist, copied verbatim.** Do not paraphrase, merge, or
  renumber. If the description and the AC disagree, keep both and flag it in step 4.

## 2. Triage — GATE

Delegate the raw story text to the `story-triage` subagent so a 3,000-word UI story never occupies
this session. Classify **every** acceptance criterion into exactly one of:

| Class | Meaning |
|---|---|
| `BACKEND` | Backend-only work, no client contract change |
| `FRONTEND-ONLY` | Rendering, colour, spacing, layout, scrollbars, tab placement |
| `SHARED-CONTRACT` | Requires an agreed request/response shape between client and server |
| `BLOCKED` | Cannot proceed — see step 4 |

Present the table with a one-line reason each. **Stop. Get explicit confirmation before any further
work.** Do not begin analysis on an unconfirmed triage.

Calibration: colour and label rendering is always `FRONTEND-ONLY`. A count or aggregate is
`SHARED-CONTRACT` because someone must define it server-side. "Show dashes for empty values" is
`SHARED-CONTRACT` — the dash is the client's job, but *null vs absent vs empty string* is the
contract.

## 3. Derive the backend contract — a PROPOSAL, not a finding

For every `BACKEND` and `SHARED-CONTRACT` item, state the implied:

- endpoint, method, and which layer (native Action route vs Flask `/sca-api/` route)
- request parameters, with types and whether optional
- response shape, with exact key names
- aggregate definitions — and **whether each is computed over the filtered or unfiltered set**
- null / empty / absent semantics for every field
- what happens on zero results

**Label this explicitly as an assumption and get it confirmed.** Stories in this project never state
the contract; inferring it silently is the single most likely way this workflow produces wrong code.

Check first whether the endpoint already exists — several do, and extending one is very different
from building it. Read the module doc named in the `CLAUDE.md` navigation table before proposing.

## 4. Detect blockers — then ask in ONE batch

Scan the story text for these signals. **Every hit becomes a `BLOCKED` item with a specific
question**, never a resolution:

| Signal | Examples |
|---|---|
| Explicit unknown | `TBD`, `to be confirmed`, `not shown in`, `is not there`, a `?` inside an AC |
| Suggestion, not decision | `Suggestion:`, `Suggested`, `we could` |
| Verbal decision by a person | `As per <name>` — someone decided this in a conversation you were not in |
| Artifact you cannot see | `attached`, `as per Figma`, `see screenshot`, `existing design and HTMLs` |
| Same thing named twice | Compare the description against the AC — a KPI labelled two ways may or may not be one definition |
| Appearance-only AC | colour, spacing, layout, scrollbars → `FRONTEND-ONLY`, carried forward visibly |
| Sibling-story cross-reference | `covered in the separate <X> story` — confirm the boundary, do not assume it |

Also ask, whenever they apply:

- **Which role gates any new endpoint?** Required by ADR-0003. No role value exists in code to infer
  from. This question is mandatory and has no default.
- **Anything implying pagination.** No endpoint in this codebase paginates. Never invent a scheme —
  mark it `BLOCKED` and ask (decision D3).
- **Anything implying per-user or per-tenant scoping.** There is no tenant boundary in the
  application; do not assume `refine` or a client-supplied filter provides one.

Ask via `AskUserQuestion` in **one batch**. Anything unanswered goes to `OPEN-QUESTIONS.md` and the
item **stays blocked** — implement around it or stop. Never implement through it.

## 5. Locate the pattern

1. Consult the `CLAUDE.md` navigation table for the affected subsystems.
2. Read **only** those module docs.
3. Delegate to `pattern-scout` for the canonical existing implementation.

**Do not read the repository broadly from this session.** If a pattern skill covers the task
(`new-flask-route`, `new-ingestion-trigger`, `new-action-route`, `new-config-setting`), use it.

If the relevant rule file says a pattern is **parked** — metadata workbook validation is — stop and
ask rather than picking a side.

## 6. Plan — GATE

Write `docs/plans/<story-id>.md` in the sidecar containing:

- the confirmed triage table
- the confirmed contract
- **exact files to change**, with what changes in each
- tests to add, under `<sidecar>/tests/`, and the exact verification command
- an explicit **Out of scope** list carrying forward *every* `FRONTEND-ONLY` and `BLOCKED` item, so
  nobody later assumes they were delivered
- open questions still unanswered

**Stop for approval.**

## 7. Implement

Follow the located pattern. Match the surrounding file's style — except that any HTTP-derived value
is bound as a SQL parameter, always (guardrails).

Add tests under `<sidecar>/tests/`. Run them:

```
<ctx>/.venv/Scripts/python -m pytest <ctx>/tests -q
```

**Show the actual output.** If tests did not run, say so plainly. Never describe a change as
verified on the strength of a reading.

## 8. Review

Invoke `/security-review-backend` on the diff. Report findings with severity and `path:line`.
Findings in *existing* code are reported, not fixed.

## 9. Sync docs

For every touched source path, check `.claude/.docmap.json` for the owning doc and update it. Then
update `last_synced_commit`. There is no hook enforcing this (decision D5) — it is on you.

## 10. Hand off

Invoke `/ship`. It branches, commits, pushes, and prints the PR description for a human to paste. It
does not create the PR.

---

## Never

- Never implement a `FRONTEND-ONLY` item — no colour, spacing, scrollbar, or layout work.
- Never invent a pagination scheme, an empty-state message, or any wording a story merely *suggested*.
- Never proceed on an AC that depends on an attachment you cannot see.
- Never "fix" specified behaviour. Newly ingested files showing no metadata is intended, not a bug.
- Never reimplement folder/file metadata precedence — it exists in exactly one place.
- Never widen a SQL path or relax a validator.
- Never claim an AC is met without evidence you can point at.
