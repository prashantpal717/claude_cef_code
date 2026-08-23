#!/usr/bin/env bash
# Wire this context sidecar into the SCA product repo (POSIX / WSL / Git Bash).
#
# On native Windows prefer setup.ps1 — it creates a directory junction, which needs
# neither Developer Mode nor elevation. This script can only make symlinks, which on
# Windows usually require one of those, and it falls back to copying when they fail.
#
# Idempotent: safe to re-run.
#
# Usage: ./setup.sh [/path/to/SuperChargedAnalytics]

set -euo pipefail

SIDECAR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${1:-$(cd "$SIDECAR/.." && pwd)/SuperChargedAnalytics}"
PROJECT="$REPO_ROOT/Supercharged_Code/SCA.Functions"

ok()   { printf '  OK    %s\n' "$1"; }
warn() { printf '  WARN  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; }

printf '\nSCA context sidecar setup\n  sidecar: %s\n' "$SIDECAR"

[ -d "$REPO_ROOT/.git" ] || { fail "no git repo at $REPO_ROOT"; exit 1; }
[ -d "$PROJECT" ]        || { fail "backend not found at $PROJECT"; exit 1; }
ok "repo   : $REPO_ROOT"
ok "project: $PROJECT"

# ------------------------------------------------------------------ 1. .claude link
printf '\n[1/3] .claude link\n'
LINK="$PROJECT/.claude"
TARGET="$SIDECAR/.claude"
if [ -L "$LINK" ]; then
  ok "symlink already present -> $(readlink "$LINK")"
elif [ -e "$LINK" ]; then
  warn "a real directory exists at $LINK (copy-mode from an earlier run?)"
  warn "back it up and delete it, then re-run for a live link"
elif ln -s "$TARGET" "$LINK" 2>/dev/null; then
  ok "symlink created"
else
  warn "symlink failed (needs Developer Mode or elevation on Windows)"
  warn "falling back to a COPY — this is ONE-DIRECTIONAL."
  warn "re-run setup.sh after every sidecar change or your config goes stale."
  warn "on Windows, setup.ps1 avoids this entirely by using a junction."
  cp -r "$TARGET" "$LINK"
  ok "copied (stale-prone)"
fi

# ------------------------------------------------------------------ 2. CLAUDE.md stub
printf '\n[2/3] CLAUDE.md stub\n'
STUB_PATH="$PROJECT/CLAUDE.md"
printf '# SCA backend\n\n@.claude/CLAUDE.md\n' > "$STUB_PATH"
ok "written (static; never needs updating)"
[ -f "$PROJECT/.claude/CLAUDE.md" ] \
  && ok "canonical CLAUDE.md reachable through the link" \
  || fail "canonical CLAUDE.md NOT reachable — config will not load"

# ------------------------------------------------------------------ 3. git exclude
printf '\n[3/3] git exclude\n'
EX="$REPO_ROOT/.git/info/exclude"
add_entry() {
  if grep -qxF "$1" "$EX" 2>/dev/null; then
    ok "already excluded: $1"
  else
    grep -q 'agent context layer' "$EX" 2>/dev/null \
      || printf '\n# --- agent context layer (local only; never committed) ---\n' >> "$EX"
    printf '%s\n' "$1" >> "$EX"
    ok "added: $1"
  fi
}
add_entry 'Supercharged_Code/SCA.Functions/CLAUDE.md'
add_entry 'Supercharged_Code/SCA.Functions/.claude/'

# .gitignore is deliberately never touched: it is a tracked file, so adding entries
# there would publish the very thing these exclude entries keep private.

mkdir -p "$SIDECAR/tests"

# ------------------------------------------------------------------ verify
printf '\nfootprint verification\n'
cd "$REPO_ROOT"
if [ -z "$(git status --porcelain)" ]; then ok "git status --porcelain is empty"
else fail "working tree not clean:"; git status --porcelain | sed 's/^/        /'; fi

git check-ignore -v Supercharged_Code/SCA.Functions/CLAUDE.md \
                    Supercharged_Code/SCA.Functions/.claude 2>/dev/null \
  | grep -q exclude && ok "both paths excluded via .git/info/exclude" \
  || fail "exclusion NOT active"

if git ls-files | grep -qE '(^CLAUDE\.md|^\.claude/)'; then
  fail "TRACKED files found under CLAUDE.md or .claude/"
else
  ok "nothing tracked under CLAUDE.md or .claude/"
fi

printf '\nNote: this script does not provision the Python 3.12 test venv.\n'
printf 'Run setup.ps1 for that, or create it manually:\n'
printf '  python3.12 -m venv "%s/.venv"\n\n' "$SIDECAR"
printf 'Done. Open Claude Code at:\n  %s\n\n' "$PROJECT"
