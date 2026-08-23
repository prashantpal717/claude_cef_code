# Decisions and open questions

Part 1 records decisions taken in Phase 3 — these are binding on every later phase and on every
future story. Part 2 is what remains genuinely unresolved. Part 3 records consequences accepted
knowingly, so nobody rediscovers them as surprises.

Nothing here was silently assumed. Where a decision has a cost, the cost is stated.

---

## Part 1 — decisions taken (Phase 3)

### D1 — Verification: sidecar tests on a Python 3.12.10 venv

There is no backend test suite, no test dependency, and no CI pipeline in this repo. **Decision:
tests live in the sidecar only**, so the product repo stays byte-identical, and they run on a
**venv built from Python 3.12.10** (`%LOCALAPPDATA%\Programs\Python\Python312\python.exe`) with both
`requirements.txt` files plus `pytest` installed.

3.12.10 is chosen because the Azure Functions Python worker does not support 3.14, and 3.14.3 is
what happens to be first on `PATH`. A test passing on the wrong interpreter would prove nothing.

**Operationally:** `setup.ps1` provisions `<sidecar>/.venv`; `/story` step 7 runs pytest from it;
`/ship` pastes the real output. **Cost:** the tests never reach teammates or any pipeline, so they
decay unless deliberately maintained. Resolves prior Q2 and Q3.

### D2 — Authorization: new endpoints check roles; the role value is asked per story

The codebase authenticates soundly but has **no authorization** (see `DISCREPANCIES.md` B4).
**Decision: new backend endpoints validate the actual value of the `roles` claim** — they do not
follow the existing existence-only pattern.

The required role value is **not** hardcoded and **not** read from a config default. **`/story`
must ask which role gates each new endpoint**, every time, and record the answer in the plan. No
role name appears anywhere in the code today, so there is nothing to infer from.

**Cost:** new endpoints will be stricter than every existing one, which is an intentional
inconsistency. `/story` stalls on this question until answered — that is the accepted trade.

### D3 — Pagination: never invented, always raised as BLOCKED

No list endpoint paginates anywhere, and `total_records` is a payload length, not a page total.
**Decision: `/story` classifies any pagination requirement as `BLOCKED` and asks.** It must not
invent limit/offset, cursor paging, or any other scheme, and must not quietly return a full set
either when a story implies paging.

This matches the Section 8 calibration target, where pagination is explicitly undecided in the
story text.

### D4 — SQL identifiers: match the surrounding file, except for HTTP-derived values

`psycopg2.sql.Identifier` is used correctly in some places and f-string interpolation in 19 others,
sometimes within the same file. **Decision: new code matches the style of the surrounding file** —
consistency with local convention wins.

**One non-negotiable exception: any value originating in an HTTP request is bound as a parameter,
never interpolated**, regardless of surrounding style. There is already a live SQL injection in
this codebase (`DISCREPANCIES.md` B5); this carve-out is what stops new endpoints adding to it.

**Consequence stated plainly:** internal identifiers may still be interpolated in files that
already do so, so `/security-review-backend` will keep reporting those sites. It reports them as
findings for a human to judge rather than as violations of the authoring rule — the two are
deliberately not the same thing.

### D5 — No hooks

`jq` is absent from both PATHs, and the brief's hook design depends on it. **Decision: build no
hooks at all.** `.claude/hooks/` and `.claude/.state/` are therefore not created.

What this loses, and what is recovered another way, is set out in **Part 3 (C1)** — this is the
largest single departure from the brief and its cost is real.

### D6 — `/ship` pushes only; it does not create a PR

`az` is not installed and the remote is Azure DevOps, so `gh` would not work regardless.
**Decision: `/ship` creates the branch, commits, pushes, and stops.** It does not run
`az repos pr create` and does not attempt to detect `az`.

`/ship` will still **emit the PR description as text** — story ID, the acceptance-criteria
checklist with evidence, the out-of-scope list, test output, security-review result, docs updated —
for a human to paste into the ADO PR form. Pushing a branch is not publishing; creating a PR is,
and that stays a human action. Resolves prior Q5.

### D7 — Metadata workbook validation: parked, extend neither side

API-side validation enforces sheet-name parity, cross-sheet header parity, case-insensitive
duplicate keys, and file-must-already-be-ingested. Worker-side tolerates header mismatch via union
back-fill, and its blank-header check is dead code (unreachable after normalisation).

**Decision: neither side is canonical. Do not extend either.** A story that needs new metadata
validation **stops and asks** rather than picking a side. Both behaviours are documented in
`docs/architecture/modules/metadata.md`; neither is presented as the pattern to follow.

### D8 — Commit and PR message convention: none to imitate

Observed history is entirely ADO squash-merges (`Merged PR <id>: <Month> Release Updates`); author
commits read `commiting changes`, `updates`. **Decision: `/ship` writes a plain, factual one-line
subject describing the change, with no tool-attribution trailer and no generated-by footer.** It
does not imitate the existing low-information messages and does not impose conventional-commits.

Branch naming follows the observed convention: `Dev_<Month>[_<Name|Feature>]`.

---

## Part 2 — still open

### Q1 — Committed credentials in `local.settings.json` `[OPEN]` `[SECURITY]`

Unchanged from Phase 0, and now with a confirmed consumer. Both apps track `local.settings.json`:

- `az_ai_search/local.settings.json`
- `data_ingestion/local.settings.json`

**Key Vault secret *names* (safe pattern):** `DB_CONNECTION`, `DB_CONNECTION_SUPER`,
`SHAREPOINT_ClientId`, `SHAREPOINT_ClientSecret`, `SHAREPOINT_TenantId`, `AUTH_CLIENT_ID`,
`AUTH_TENANT_ID`.

**Apparent raw credential values:** `AzureWebJobsStorage`, `AZURE_CLIENT_SECRET`, `AZURE_CLIENT_ID`,
`AZURE_TENANT_ID`. Inferred from value **length** only; no value was read or recorded.

Phase 1 closed the loop: `get_azure_credential` falls back to `ClientSecretCredential` built from a
plaintext `AZURE_CLIENT_SECRET` (`az_ai_search/utils/common.py:360-367`). So a committed secret has
a live code path consuming it.

**Question:** are those four live? If so they need rotating and the file needs untracking — both
changes to the product repo, outside this task's remit.

**Meanwhile:** `.claude/settings.json` denies reads of `local.settings.json` so no future session
pulls the values into context by accident.

### Q2 — Is the absence of tenant scoping intentional? `[OPEN]`

`DISCREPANCIES.md` B1: isolation rests entirely on each environment getting differently *named*
containers and indexes via app settings (`2-raw-input`, `2-dev-index`). No route scopes a read by
caller identity; `private.metadata` has no tenant column.

D2 settles what new endpoints do about **roles**, but not about **tenancy**. A role check does not
scope data. If two clients ever share a deployment, every read endpoint returns both clients' data.

**Question:** is per-deployment separation the permanent model, or should new read endpoints carry a
server-side environment/client predicate?

**Meanwhile:** new endpoints inherit the existing global scope. `/story` flags it when a story adds
a read endpoint, and `/security-review-backend` reports it. Not assumed to be either fine or broken.

### Q3 — `DB_CONTAINER_INPUT` environment-prefix mismatch `[OPEN — low]`

Every container and index in `az_ai_search/local.settings.json` carries the `2-` prefix except
`DB_CONTAINER_INPUT`, which is `1-excel-input`. If that prefix is an environment discriminator, the
structured-data path in this configuration reads from a different environment's container.

**Question:** intentional, or a configuration error? Local settings only — deployed settings not
inspected.

### Q4 — The 17 security findings from Phase 1 `[OPEN — reported, not fixed]`

Recorded in the module docs and summarised in `DISCREPANCIES.md`. Per constraint 2.2 none were
fixed. They need triage by someone who can authorise product-code changes. The ones I would
escalate first: bypassable SELECT-only (B5), absent authorization (B4), `/ddl` reachable by any
valid token (A8), unguarded prompt injection with `{master_dictionary}` in the system message, and
the hollow audit trail (B7).

---

## Part 3 — consequences accepted knowingly

### C1 — What "no hooks" (D5) costs, and what is recovered

**Lost outright:**

- **The `Stop` docs-freshness gate.** The brief described this as "the mechanism that makes
  documentation maintenance non-optional rather than a good intention." Without it, doc sync depends
  on `/story` step 9 and `/sync-docs` actually being invoked. **This is the biggest loss in the
  whole design** — the system's self-maintenance becomes a convention rather than a guarantee, and
  it will drift.
- **`SessionStart` context injection** — current branch, working-tree cleanliness, open-question
  count, stale docmap entries. Partially compensated by `CLAUDE.md`'s navigation table, but a
  session no longer learns automatically that docs are stale.
- **`PostToolUse` touched-file recording**, so `/sync-docs` cannot diff "what this session changed"
  and must diff against `last_synced_commit` instead. Workable, slightly less precise.

**Recovered declaratively instead:** the `PreToolUse` protect-paths intent survives in
`.claude/settings.json` `permissions.deny`, which is a separate mechanism from hooks and needs no
`jq`. It will deny writes to `.gitignore`, `.env*`, and key/cert files, and deny reads of
`local.settings.json`. This matters specifically because `.gitignore` is the one file an agent might
"helpfully" edit in a way that defeats the zero-footprint design.

### C2 — The context layer exists only on machines that were set up

By design (brief §4.3), nothing is committed to the product repo. A teammate who clones
`SuperChargedAnalytics` gets none of this. They must clone the sidecar beside it and run
`setup.ps1`. Version history for the context layer lives in the sidecar, so the two repos can drift
apart in ways git cannot detect.

### C3 — Wiring is a directory junction plus an import stub (the hard link failed)

Symlinks require Developer Mode or elevation; neither is available. The initial design used a
**directory junction** for `.claude` and a **hard link** for `CLAUDE.md`.

**The hard link broke on the very first write.** Authoring `CLAUDE.md` in Phase 4 decoupled it: the
sidecar copy had 102 lines while the working-tree copy still held the 1-line placeholder, and
`fsutil hardlink list` showed a single path. The editor wrote to a temp file and renamed, creating a
new inode — exactly the failure predicted here. Claude Code would have silently loaded nothing.

**Final design, which cannot fail the same way:**

- Canonical content lives at `<sidecar>/.claude/CLAUDE.md`. Because `.claude` is a *directory*
  junction, any file created inside it is visible through the junction regardless of inode — a
  rename inside the directory is harmless.
- The working-tree `Supercharged_Code/SCA.Functions/CLAUDE.md` is a **static 3-line stub** whose
  entire content is `@.claude/CLAUDE.md`. It never changes, so nothing can break it.

**Deviation from the brief:** §5 places `CLAUDE.md` at the sidecar root. It is at
`<sidecar>/.claude/CLAUDE.md` instead. The alternative was a layout that silently stops loading on
first edit. `setup.ps1` writes the stub and the junction; there is no link integrity to re-verify.

### C4 — Rule globs are project-root-relative, contradicting the brief

The brief's §5 says rule `paths:` globs are written relative to the *product repo root*. Because the
backend is a subdirectory of a monorepo, Claude Code resolves them relative to the **project root**
(`Supercharged_Code/SCA.Functions`). Globs are therefore written as `az_ai_search/**/*.py`, not
`Supercharged_Code/SCA.Functions/az_ai_search/**/*.py`. Following the brief literally would produce
rules that silently never load.
