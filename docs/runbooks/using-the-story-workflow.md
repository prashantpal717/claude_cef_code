# How to use this: taking a user story from ADO to a pushed branch

Written for whoever picks up a story next, technical or not. You do not need to understand the
backend to follow this.

---

## One-time setup

The context system is **not** in the product repository. A fresh clone of
`SuperChargedAnalytics` gets none of it. On a new machine:

1. Clone the sidecar repo next to the product repo, so the two sit side by side:
   ```
   C:\...\SuperChargedAnalytics\            <- product repo
   C:\...\SuperChargedAnalytics-context\    <- this sidecar
   ```
2. Run the setup script once, from the sidecar folder:
   ```powershell
   .\setup.ps1
   ```
   Add `-SkipDeps` to skip the ~1 GB of Python packages. You only need them if a story requires
   tests that talk to Azure libraries; most do not.
3. It finishes by printing the folder to open. **Open Claude Code at that folder**, not at the repo
   root. Opening the wrong folder is the most common mistake — none of the context loads.

If it prints `WARN falling back to a COPY`, the setup worked but is now a snapshot: re-run
`setup.ps1` after anyone changes the sidecar, or your config silently goes stale.

## Running a story

1. Start a **fresh** Claude Code session. If you have been doing something else, run `/clear` first —
   leftover context makes the triage worse, not better.
2. Type `/story` and paste the whole story: title, description, and all acceptance criteria. Paste
   too much rather than too little. Do not tidy it up, do not remove the contradictions, and do not
   drop the notes in italics — those are often where the real questions hide.
3. Then just answer the questions. There are two points where it stops and waits for you.

## The two gates, and what you are actually approving

**Gate 1 — the triage table.** Every acceptance criterion gets sorted into one of four buckets:

| Bucket | Meaning |
|---|---|
| `BACKEND` | Backend work, no impact on the screen |
| `FRONTEND-ONLY` | Screen work — colour, spacing, layout, tabs. **Not done here.** |
| `SHARED-CONTRACT` | The screen and the backend must agree on something |
| `BLOCKED` | Cannot start — something is missing or undecided |

**What you are checking:** did anything land in the wrong bucket? In particular, is anything marked
`FRONTEND-ONLY` that you expected the backend to deliver? Say so now. Getting this wrong is the most
expensive mistake in the whole process, which is why it stops here.

**Gate 2 — the plan.** A written plan naming the exact files to change, how it will be verified, and
an explicit **out of scope** list. That list matters most: it is where every `FRONTEND-ONLY` and
`BLOCKED` item goes, so nobody later assumes those were delivered.

**What you are checking:** does the out-of-scope list contain any nasty surprises? Better to find out
here than in a demo.

## When it asks a question you cannot answer

This is expected and normal. It will ask things like:

- *Which role is allowed to call this?*
- *Does this list need paging, and what happens when there are too many rows to show?*
- *Should this count include only the files this user uploaded, or all of them?*

**Say you do not know.** Do not guess to keep things moving. Guessing produces code that looks
finished and is wrong, and nobody finds out for weeks.

When you say you do not know:

- The question is written into `OPEN-QUESTIONS.md` so it is not lost.
- That acceptance criterion stays `BLOCKED` and is **not** implemented.
- Everything else still gets built.
- The blocked item appears in the pull request as explicitly not delivered.

That is the design working, not failing. Take the question to whoever does know — usually the BA or
the person named in the story — and re-run later.

## What happens at the end

`/ship` creates a branch, commits, and pushes. **It does not create the pull request.** It prints a
ready-made PR description for you to paste into Azure DevOps, and the link to the PR form.

The description lists every acceptance criterion with evidence, the out-of-scope list, the test
output, and the security review result. If something was not delivered, it says so. Read it before
pasting — it is a factual record a reviewer will rely on.

## Things it will refuse to do, on purpose

Not bugs. Each one exists because guessing there caused real problems:

- **Screen appearance.** Colour, spacing, scrollbars, layout. Frontend work.
- **Invent paging.** No screen in this system pages today. If a story needs it, that is a decision
  for a human.
- **Pick wording.** If a story *suggests* a message like "No results found", it will ask rather than
  choose.
- **Work from an attachment it cannot see.** Figma links, screenshots, and attached documents are not
  visible to it. It will ask for the content.
- **"Fix" things that are working as specified.** Newly uploaded files showing no metadata is
  intended behaviour — metadata only applies when someone clicks Apply Metadata.
- **Fix security problems it finds.** It reports them. Fixing one is its own piece of work with its
  own review.

## If something looks wrong

- **No questions asked, went straight to writing code** — the context did not load. Check you opened
  Claude Code at `Supercharged_Code\SCA.Functions` and that a `CLAUDE.md` file exists there.
- **Says it cannot find the tests** — run `setup.ps1` again; the Python environment is missing.
- **Claims something is verified but shows no test output** — do not accept it. Ask for the actual
  command and its output. It is instructed never to claim verification it does not have.
- **Wants to change `requirements.txt`, `host.json`, or `.gitignore`** — it should refuse. If it asks,
  say no and check with a backend engineer.

## What this system is genuinely bad at

Be realistic about when to involve a backend engineer instead:

- **Anything spanning backend and frontend as one deliverable.** It only does the backend half.
- **Changing how metadata merging works.** That logic is subtle — a blank cell in the file sheet
  erases an inherited value — and changes have no effect until metadata is re-applied.
- **Anything touching the SQL query endpoints.** Known security weaknesses there; changes need a
  human security review.
- **Performance or cost problems.** No measurement tooling exists in this repo.
- **Stories with no acceptance criteria.** Triage has nothing to work from. Get criteria written
  first.
