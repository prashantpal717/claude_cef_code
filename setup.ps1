<#
.SYNOPSIS
  Wire this context sidecar into the SCA product repo. Run once per machine.

.DESCRIPTION
  Creates a directory junction for .claude, writes the CLAUDE.md import stub, adds the
  git exclude entries, and provisions the Python 3.12 test venv.

  Junctions are used rather than symlinks because symlinks need Developer Mode or an
  elevated shell, and junctions do not. A hard link was tried for CLAUDE.md and broke on
  the first write (editors rename over the file), so the working-tree CLAUDE.md is a static
  stub that imports through the junction instead.

  Idempotent: safe to re-run.

.PARAMETER RepoRoot
  Path to the SuperChargedAnalytics git repo. Defaults to a sibling of this sidecar.

.PARAMETER SkipDeps
  Create the venv and install pytest, but skip the two requirements.txt files (~1 GB, slow).
  Enough for pure-logic tests; not enough to import the Azure SDKs.

.EXAMPLE
  .\setup.ps1
  .\setup.ps1 -RepoRoot D:\src\SuperChargedAnalytics -SkipDeps
#>
[CmdletBinding()]
param(
  [string]$RepoRoot,
  [switch]$SkipDeps
)

$ErrorActionPreference = 'Stop'
$Sidecar = $PSScriptRoot

function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Ok ($m) { Say "  OK    $m" 'Green' }
function Warn($m) { Say "  WARN  $m" 'Yellow' }
function Fail($m) { Say "  FAIL  $m" 'Red' }

Say "`nSCA context sidecar setup" 'Cyan'
Say "  sidecar: $Sidecar"

# ---------------------------------------------------------------- locate the repo
if (-not $RepoRoot) { $RepoRoot = Join-Path (Split-Path $Sidecar -Parent) 'SuperChargedAnalytics' }
if (-not (Test-Path (Join-Path $RepoRoot '.git'))) {
  Fail "No git repo at $RepoRoot. Pass -RepoRoot <path>."; exit 1
}
$Project = Join-Path $RepoRoot 'Supercharged_Code\SCA.Functions'
if (-not (Test-Path $Project)) { Fail "Backend not found at $Project"; exit 1 }
Ok "repo   : $RepoRoot"
Ok "project: $Project"

# ---------------------------------------------------------------- 1. .claude junction
Say "`n[1/4] .claude junction"
$link = Join-Path $Project '.claude'
$target = Join-Path $Sidecar '.claude'
$item = Get-Item $link -Force -ErrorAction SilentlyContinue

if ($item -and $item.LinkType -eq 'Junction') {
  if (($item.Target -join '') -eq $target) { Ok "already linked" }
  else { Warn "points elsewhere: $($item.Target -join ',') - remove it and re-run" }
}
elseif ($item) {
  Warn "a real directory exists at $link (copy-mode from an earlier run?)"
  Warn "back it up and delete it, then re-run to get a live link"
}
else {
  try {
    New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop | Out-Null
    Ok "junction created"
  } catch {
    Warn "junction failed: $($_.Exception.Message)"
    Warn "falling back to a COPY - this is one-directional."
    Warn "re-run setup.ps1 after any sidecar change or your config goes stale."
    Copy-Item $target $link -Recurse -Force
    Ok "copied (stale-prone)"
  }
}

# ---------------------------------------------------------------- 2. CLAUDE.md stub
Say "`n[2/4] CLAUDE.md stub"
$stubPath = Join-Path $Project 'CLAUDE.md'
$stub = "# SCA backend`n`n@.claude/CLAUDE.md`n"
if ((Test-Path $stubPath) -and ((Get-Content $stubPath -Raw) -eq $stub)) { Ok "already correct" }
else {
  Set-Content -Path $stubPath -Value $stub -Encoding utf8 -NoNewline
  Ok "written (static; never needs updating)"
}
if (-not (Test-Path (Join-Path $Project '.claude\CLAUDE.md'))) {
  Fail "canonical CLAUDE.md not reachable through the link - config will not load"
}

# ---------------------------------------------------------------- 3. git exclude
Say "`n[3/4] git exclude"
$ex = Join-Path $RepoRoot '.git\info\exclude'
$entries = @('Supercharged_Code/SCA.Functions/CLAUDE.md',
             'Supercharged_Code/SCA.Functions/.claude/')
$cur = if (Test-Path $ex) { Get-Content $ex -Raw } else { '' }
$missing = $entries | Where-Object { $cur -notmatch [regex]::Escape($_) }
if ($missing) {
  if ($cur -notmatch 'agent context layer') {
    Add-Content $ex "`n# --- agent context layer (local only; never committed) ---"
  }
  $missing | ForEach-Object { Add-Content $ex $_ ; Ok "added: $_" }
} else { Ok "already excluded" }

# never touch .gitignore - it is tracked, and adding entries there would publish
# the very thing these exclude entries keep private.

# ---------------------------------------------------------------- 4. test venv
Say "`n[4/4] python 3.12 test venv"
$venv = Join-Path $Sidecar '.venv'
$py = Join-Path $venv 'Scripts\python.exe'
if (Test-Path $py) { Ok "venv exists: $(& $py -c 'import sys;print(sys.version.split()[0])')" }
else {
  $c = @("$env:LOCALAPPDATA\Programs\Python\Python312\python.exe",
         "$env:ProgramFiles\Python312\python.exe", 'C:\Python312\python.exe')
  $base = $c | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $base) {
    Warn "Python 3.12 not found. Tests must run on 3.12 - the Functions worker does not"
    Warn "support 3.14. Install 3.12 and re-run, or skip automated verification."
  } else {
    Ok "base: $base"
    & $base -m venv $venv
    & $py -m pip install --quiet --upgrade pip
    & $py -m pip install --quiet pytest
    Ok "pytest installed"
    if ($SkipDeps) { Warn "-SkipDeps: Azure SDKs not installed; pure-logic tests only" }
    else {
      Say "  installing both requirements.txt (slow, ~1 GB)..."
      foreach ($r in 'az_ai_search\requirements.txt','data_ingestion\requirements.txt') {
        & $py -m pip install --quiet -r (Join-Path $Project $r)
        Ok "installed $r"
      }
    }
  }
}
New-Item -ItemType Directory -Path (Join-Path $Sidecar 'tests') -Force | Out-Null

# ---------------------------------------------------------------- verify footprint
Say "`nfootprint verification" 'Cyan'
Push-Location $RepoRoot
$st = git status --porcelain
if ([string]::IsNullOrWhiteSpace($st)) { Ok "git status --porcelain is empty" }
else { Fail "working tree not clean:"; $st | ForEach-Object { Say "        $_" } }
$ig = git check-ignore -v Supercharged_Code/SCA.Functions/CLAUDE.md Supercharged_Code/SCA.Functions/.claude 2>&1
if ($ig -match 'exclude') { Ok "both paths excluded via .git/info/exclude" } else { Fail "exclusion NOT active" }
$tracked = git ls-files | Select-String -Pattern '(^CLAUDE\.md|^\.claude/)'
if (-not $tracked) { Ok "nothing tracked under CLAUDE.md or .claude/" } else { Fail "TRACKED: $tracked" }
Pop-Location

Say "`nDone. Open Claude Code at:" 'Cyan'
Say "  $Project`n"
