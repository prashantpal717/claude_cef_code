---
name: ship
description: Branch, commit, and push a completed story, then print a PR description for a human to paste into Azure DevOps. Never creates or merges a PR.
disable-model-invocation: true
---

# /ship — branch, commit, push, hand over

`az` is not installed and the remote is Azure DevOps, so `gh` would not work either. **This skill
pushes and stops** (decision D6). Creating the pull request is a human action.

---

## 1. Abort checks — run these first

```bash
git -C <repo-root> status --porcelain
```

**Abort immediately if any of these are true:**

- `CLAUDE.md` or `.claude/` appears in the output. They must be excluded via `.git/info/exclude`;
  if they are showing, the exclusion is broken and nothing should be committed until it is fixed.
- Any path outside `Supercharged_Code/SCA.Functions/` is staged, unless the story explicitly covers
  it.
- `.gitignore` is modified. Never commit that.
- Any sidecar path appears. The sidecar is a separate repository.

Then confirm the working tree contains only the story's own changes. Report anything unexpected
rather than committing it.

## 2. Branch

Follow the observed convention: `Dev_<Month>[_<Name|Feature>]` — e.g. `Dev_Aug_MetadataFilter`.

```bash
git -C <repo-root> checkout -b Dev_<Month>_<Feature>
```

Never commit directly to `main`. Never force-push. Never merge.

## 3. Commit

Stage **only** the story's files, by explicit path. Never `git add -A` — the monorepo contains a
frontend, notebooks, and an untracked `venv/`.

Write a plain, factual one-line subject describing what changed, with a short body if it helps a
reviewer. There is **no commit convention in this repo to imitate** — history is ADO squash-merges
(`Merged PR <id>: ...`) over author commits reading `commiting changes` and `updates`. Do not copy
those, and do not impose conventional-commits.

**Add no tool-attribution trailer and no generated-by footer.** Not by stripping one — simply do not
write one.

## 4. Push

```bash
git -C <repo-root> push -u origin <branch>
```

Push only the story branch. If the push is rejected, report it — never force.

## 5. Print the PR description

Output this as text for a human to paste into the Azure DevOps PR form. Do not create the PR.

```markdown
## <Story ID> — <title>

### Acceptance criteria
| # | Class | Status | Evidence |
|---|---|---|---|
| 1 | BACKEND | Done | `path:line` — what implements it |
| 2 | SHARED-CONTRACT | Done | `path:line` |
| 3 | FRONTEND-ONLY | Not in this PR | out of scope |
| 4 | BLOCKED | Not delivered | <the unanswered question> |

### Out of scope
Every FRONTEND-ONLY and BLOCKED item, listed explicitly so nobody assumes it was delivered.

### Verification
<the exact command, and its actual output>

### Security review
<result of /security-review-backend, or "not run" — never omit this heading>

### Docs updated
<docs changed per .docmap.json, or "none required">
```

Every `BACKEND` and `SHARED-CONTRACT` row needs evidence pointing at real code. **If an AC was not
delivered, say so** — the PR is a factual record and a reviewer relies on it being accurate. Do not
describe work in a way that overstates what was done or who did it.

Finish by printing the branch name and the ADO repo URL so the reviewer can open the PR form:
`https://dev.azure.com/Ava-myRnD/SuperChargedAnalytics/_git/SuperChargedAnalytics/pullrequestcreate`

## 6. Final footprint check

```bash
git -C <repo-root> status --porcelain
```

Should show only what you intended. Confirm `CLAUDE.md` and `.claude/` are still absent.

---

## Never

- Never create, approve, or merge a pull request.
- Never force-push, amend a pushed commit, or rewrite history.
- Never commit `local.settings.json`, `.gitignore`, `CLAUDE.md`, `.claude/`, or any sidecar path.
- Never stage with `-A` or `.`.
- Never add tool attribution to a commit or PR body.
- Never claim tests passed if they did not run.
