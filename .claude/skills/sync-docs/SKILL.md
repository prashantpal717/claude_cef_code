---
name: sync-docs
description: Detect and repair drift between the architecture docs and the code they describe, using .docmap.json. Reports what changed, updates affected docs from current code, and re-pins the synced commit.
---

# /sync-docs — keep the docs true

`.claude/.docmap.json` maps each doc to the source files it describes and the commit it was last
verified against. This skill is what keeps the system alive as the project grows.

There is **no hook enforcing doc freshness** (decision D5), so this runs when invoked — by `/story`
step 9, or on demand.

---

## 1. Read the map

Load `.claude/.docmap.json`. Note `product_repo_head` and each entry's `last_synced_commit`.

Source paths are relative to the **project root** (`Supercharged_Code/SCA.Functions`), not the git
repo root. Prefix accordingly when running git commands from the repo root.

## 2. Diff each entry

For every entry, list commits touching its `sources` since `last_synced_commit`:

```bash
git -C <repo-root> log --oneline <last_synced_commit>..HEAD -- <prefixed source paths>
```

And see what actually changed:

```bash
git -C <repo-root> diff --stat <last_synced_commit>..HEAD -- <prefixed source paths>
```

Respect `exclude_globs` — never let `venv/`, `.venv/`, `site-packages/`, `__pycache__/`, or
`Supercharged_BE_Demo/` into a diff. A bare `**/*.py` matches 7,664 paths in this project against a
real source tree of 41.

## 3. Report drift before changing anything

Present a table:

| Doc | Commits behind | Files changed | What changed |
|---|---|---|---|

Entries with no commits are current — say so and leave them alone. Do not rewrite a doc that has
not drifted.

## 4. Update the affected docs

For each drifted entry, read the changed source and update the doc from **current code**, not from
the diff summary and not from memory.

Hold the line on evidence:

- Every factual claim carries a `path:line`.
- No pasted code block over ~10 lines.
- Module docs stay under 200 lines.
- If a doc's claim is now false, correct it — do not append a contradicting sentence.
- Never copy a value out of `local.settings.json`, and never record a secret.

If a change contradicts something in `DISCREPANCIES.md`, update that too — a refuted claim may have
become true, or a confirmed one may have broken.

If a change invalidates a rule in `.claude/rules/`, say so explicitly. Rules and docs share the same
partition by design; `owner_rule` names the rule that travels with each doc.

## 5. Re-pin

Set each updated entry's `last_synced_commit` to the current HEAD, and update `product_repo_head`.
Leave untouched entries at their existing commit — do not blanket-update, or the map starts lying.

## 6. Report

State which docs changed, which were already current, and anything you could not resolve. Add
genuine uncertainties to `OPEN-QUESTIONS.md` rather than guessing.

---

## When a new source file appears

`.docmap.json` should cover every real source file. If a new one is not matched by any entry:

1. Say so explicitly — silent gaps are how this system rots.
2. Propose which entry should own it, and which rule file's `paths:` needs the same addition.
3. Keep the owning entries **disjoint**. Overlap breaks the guarantee that opening a file loads
   exactly one subsystem rule.

Docs with `owner_rule: null` are derived narrative views and may overlap deliberately.
