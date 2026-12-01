#!/usr/bin/env bash
# The gate for mexc-trading-bot. Answers ONE question: is this tree safe to run?
#
#   scripts/check.sh
#
# Exit: 0 PASS · 1 FAIL · 2 usage · 3 UNKNOWN.
# 3 is NEVER a pass. Missing python3 or gitleaks means this gate cannot prove the
# tree is good, and silence must not look like success.
#
# WHY THIS REPO GETS A GATE AT ALL: it moves real money on a live exchange, and it
# had none. The first run found src/stop.py unparseable since the initial commit —
# see check 2. Nothing here talks to MEXC or needs credentials: this gate must run
# on a laptop with no keys present, so "does the bot trade correctly" is out of
# scope by construction. It proves the tree is syntactically live and secret-free.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
REPO=$(pwd)

[ $# -eq 0 ] || { sed -n '2,14p' "$0"; exit 2; }

pass=0; fail=0; unknown=0
ok()      { printf '✓ %s\n' "$1"; pass=$((pass+1)); }
bad()     { printf '✗ %s\n' "$1"; fail=$((fail+1)); }
unproven(){ printf '? %s\n' "$1"; unknown=$((unknown+1)); }

# --- 0. dependencies (gate-design rule 1) ----------------------------------- #
# Never check without resolved dependencies, or the gate reports the tool's
# absence as the repo's fault.
have() { command -v "$1" >/dev/null 2>&1; }
have python3 || unproven "dependency missing: python3 — cannot parse the sources"
have gitleaks || unproven "dependency missing: gitleaks — cannot prove the tree is secret-free"
have git     || unproven "dependency missing: git — cannot enumerate tracked files"
if [ "$unknown" -gt 0 ]; then
  printf '\nUNKNOWN — %d dependency check(s) unresolved. Not a pass.\n' "$unknown"
  exit 3
fi

# --- mutation guard (gate-design rule 2) ------------------------------------ #
# A gate that rewrites a tracked file would let an unattended loop commit its own
# side effects under a green check. Note python3 -m compileall/py_compile WRITE
# __pycache__; check 2 deliberately uses ast.parse instead, which writes nothing.
before=$(git status --porcelain | shasum -a 256 | cut -d' ' -f1)

# --- 1. every tracked Python file parses ------------------------------------ #
# The single highest-value mechanical check for this repo. A trading script that
# cannot be parsed cannot run — and, worse, a half-fixed one can run WRONG.
# Reads via git ls-files so untracked scratch files never fail the gate.
parse_out=$(git ls-files '*.py' | python3 -c '
import ast, sys, pathlib
bad = []
for line in sys.stdin.read().splitlines():
    p = pathlib.Path(line)
    if not p.exists():
        continue
    try:
        ast.parse(p.read_text(encoding="utf-8", errors="replace"), filename=line)
    except SyntaxError as e:
        bad.append(f"{line}:{e.lineno}: {type(e).__name__}: {e.msg}")
    except Exception as e:
        bad.append(f"{line}: unreadable: {e}")
print("\n".join(bad))
print(f"__COUNT__{len(bad)}")
' 2>&1)
parse_rc=$?
# Capture stderr AND read the interpreter rc separately (gate-design rule 7):
# a traceback on stdout-only capture would leave $parse_out empty and read as a pass.
if [ "$parse_rc" -ne 0 ]; then
  unproven "python parse check crashed (rc=$parse_rc): $(printf '%s' "$parse_out" | tail -1)"
elif ! printf '%s' "$parse_out" | grep -q '__COUNT__'; then
  unproven "python parse check produced no verdict — refusing to call that a pass"
else
  n=$(printf '%s' "$parse_out" | sed -n 's/^__COUNT__//p')
  if [ "$n" = "0" ]; then
    ok "all $(git ls-files '*.py' | wc -l | tr -d ' ') tracked .py files parse"
  else
    bad "$n tracked .py file(s) do NOT parse — they cannot run:"
    printf '%s\n' "$parse_out" | grep -v '__COUNT__' | sed 's/^/    /'
  fi
fi

# --- 2. credential files are not tracked ------------------------------------ #
# By NAME, never by pattern (gate-design rule 6). Real exchange keys live in
# config/cr1.ini and the encrypted blobs; only the .example may ever be tracked.
CRED_FILES="cr1.ini .env credentials.bin auto.bin"
tracked_creds=""
for f in $CRED_FILES; do
  # match the basename anywhere in the tree, but never the .example template
  hit=$(git ls-files | grep -E "(^|/)${f}$" || true)
  [ -n "$hit" ] && tracked_creds="$tracked_creds $hit"
done
if [ -z "$tracked_creds" ]; then
  ok "no credential file is tracked (checked:$(printf ' %s' $CRED_FILES))"
else
  bad "credential file(s) COMMITTED:$tracked_creds"
fi

# --- 3. .gitignore still names every credential file ------------------------ #
# The stale-exemption failure mode inverted: if someone drops a line from
# .gitignore, check 2 stays green until the file is actually committed. This
# fails at the moment the protection is removed, not after the leak.
# NOTE: this .gitignore has CRLF line terminators, so a naive `grep -qxF cr1.ini`
# never matches (the line is "cr1.ini\r") and the gate blames the repo for a
# protection that is in fact present. Strip CR before comparing.
missing_ignore=""
ignore_lines=$(tr -d '\r' < .gitignore 2>/dev/null || true)
for f in $CRED_FILES; do
  printf '%s\n' "$ignore_lines" | grep -qxF "$f" || missing_ignore="$missing_ignore $f"
done
if [ -z "$missing_ignore" ]; then
  ok ".gitignore names every credential file"
else
  bad ".gitignore no longer protects:$missing_ignore"
fi

# --- 4/5. gitleaks over HISTORY and the WORKING TREE ------------------------ #
# Both, per gate-design rule 8: `gitleaks detect` scans history ONLY, so a secret
# written but not yet committed — exactly the state an unattended loop is in when
# it calls this gate — is invisible without --no-git.
#
# A non-zero rc alone is NOT proof of a leak: `-q` is not a flag in this gitleaks
# build, and the first version of this gate reported that usage error as "secrets
# found in HISTORY". So require a parseable JSON report and count its entries;
# anything else is UNKNOWN, never a fail and never a pass.
gl_scan() {  # gl_scan <label> <extra-flag-or-empty>
  local label="$1" extra="${2:-}"
  local rep="/tmp/mexc-gl-${label}.$$.json" log="/tmp/mexc-gl-${label}.$$.log"
  # shellcheck disable=SC2086
  gitleaks detect $extra --no-banner --redact \
      --report-format json --report-path "$rep" >"$log" 2>&1
  local rc=$?
  if [ ! -s "$rep" ]; then
    # No report written at all => gitleaks never completed a scan.
    if [ "$rc" -eq 0 ]; then
      ok "gitleaks: no secrets in $label"
    else
      unproven "gitleaks could not scan $label (rc=$rc): $(head -1 "$log")"
    fi
    return
  fi
  local n
  n=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$rep" 2>/dev/null)
  if [ -z "$n" ]; then
    unproven "gitleaks report for $label is not valid JSON (rc=$rc) — refusing to call that clean"
  elif [ "$n" = "0" ]; then
    ok "gitleaks: no secrets in $label"
  else
    bad "gitleaks found $n secret(s) in $label — see $rep"
  fi
}
gl_scan "history" ""
gl_scan "worktree" "--no-git"

# --- 6. no untracked Python in any shipping path ---------------------------- #
# Money-moving code that is not committed is unreviewed, unbacked-up, and absent
# from any deploy. It is also invisible to checks 1, 4 and 5's history scan.
#
# WIDENED 2026-07-31: the shipping path is no longer src/. `deployments/<bot>/`
# now mirrors each /opt/<bot> 1:1, because a flat src/ could not represent
# production — 51 deployed files but only 37 distinct contents, and buy.py,
# sell.py, indicators.py and P2_enhanced.py each have DIFFERENT per-bot variants.
# src/ is now the shared library only (aiqso_creds, notify). See
# docs/RECONCILIATION.md.
#
# WIDENED again 2026-08-01 to include tests/, and this one caught itself: check 8
# iterates `git ls-files`, so a test script that is written but not committed is
# not run — the gate reports "2 test script(s) pass" while a third sits there
# untracked and unexecuted. Same failure as the shipping paths above: absent from
# the check that was supposed to cover it, and silence reads as success.
#
# WIDENED a third time 2026-08-01, during the estate-wide rule 12 audit, to add
# scripts/. This guard and the zero-salt check below were written to the same
# intent — "every path that ships or runs" — but the zero-salt check listed FIVE
# globs and this guard listed four. scripts/ was the one it was missing, and the
# zero-salt comment calls scripts/ load-bearing in so many words: the v1->v2
# migration tool must contain a zero-salt reader to read v1 at all. So an
# untracked scripts/*.py could carry exactly the weak KDF that check exists to
# quarantine, and the check would never have opened it. Keep this glob list and
# the zero-salt list identical; if one gains a directory, so does the other.
untracked_py=$(git ls-files --others --exclude-standard 'src/*.py' 'deployments/*.py' 'candidates/*.py' 'tests/*.py' 'scripts/*.py' | tr '\n' ' ' | sed 's/ $//')
if [ -z "$untracked_py" ]; then
  ok "no untracked .py under src/, deployments/, candidates/, tests/ or scripts/"
else
  bad "untracked Python in a shipping path — runs but is not committed: $untracked_py"
fi

# --- 6b. deployment copies of the shared library match src/ ------------------ #
# Each deployments/<bot>/ must be self-contained: the bots run as `python3
# P2_enhanced.py` with cwd=/opt/<bot>, so `import aiqso_creds` resolves to the
# copy sitting NEXT TO the script, not to src/. That is the only way a per-
# deployment layout can work — and it is exactly how the KDF got copy-pasted into
# twelve files in the first place.
#
# So the copies are permitted, and this check is the price: they must be byte
# identical to src/. Without it, one host silently keeps an old credential reader
# after src/ is fixed, and check 7 stays green because the stale copy still has no
# zero-salt literal — it is just OLD, which is a different failure.
lib_mismatch=""
lib_checked=0
for lib in aiqso_creds.py notify.py; do
  [ -f "src/$lib" ] || { lib_mismatch="$lib_mismatch src/$lib(absent)"; continue; }
  canon=$(shasum -a 256 "src/$lib" | cut -d' ' -f1)
  for copy in $(git ls-files "deployments/*/$lib"); do
    lib_checked=$((lib_checked+1))
    [ "$(shasum -a 256 "$copy" | cut -d' ' -f1)" = "$canon" ] || lib_mismatch="$lib_mismatch $copy"
  done
done
if [ "$lib_checked" -eq 0 ]; then
  unproven "no deployment copies of the shared library found — expected one per deployments/<bot>/"
elif [ -z "$lib_mismatch" ]; then
  ok "$lib_checked shared-library copies are byte-identical to src/"
else
  bad "shared-library copy has DRIFTED from src/ — a host would run stale credential code:$lib_mismatch"
fi

# --- 6c. no hardcoded secret as an env-var default -------------------------- #
# 🔴 This check exists because gitleaks did NOT catch the real thing. The deployed
# control center carried
#     CRED_PASSWORD = os.getenv("CRED_PASSWORD", "<the live password>")
# — the password that decrypts the MEXC API keys, as a fallback default — and that
# service has no .env, so the literal was what actually ran. It sat in git history
# from an early commit and was re-committed by the rescue capture.
#
# gitleaks misses it because it is not shaped like a token: no prefix, no entropy
# signature, just a short string in an ordinary function call. Matching on the
# CALL SHAPE instead of the value is what catches it.
#
# Only flags a NON-EMPTY string default for a security-sensitive name. `os.getenv(
# "TELEGRAM_BOT_TOKEN", "")` is the correct pattern and stays green.
#
# 2026-08-01, rule 12 audit: this scans UNTRACKED-but-not-ignored .py as well as
# tracked, and here that is not merely a guard — it is the only correct input set.
# This check exists precisely because gitleaks CANNOT see this shape (no prefix,
# no entropy, just a short string in an ordinary call), so unlike a token-shaped
# secret there is no --no-git scan backstopping it. Reading tracked files only
# meant the one file guaranteed not to be examined was the freshly-written one —
# and a hardcoded credential in an untracked file is one `git add .` from being
# committed, so "not tracked yet" is a statement about timing, not about safety.
# Unlike the parse check, this cannot cry wolf over scratch files: a scratch file
# fails here only if it really does hardcode a secret, which is a true finding.
hc_out=$( { git ls-files '*.py'; git ls-files --others --exclude-standard '*.py'; } | sort -u | python3 -c '
import ast, re, sys, pathlib
SENSITIVE = ("PASSWORD", "SECRET", "TOKEN", "API_KEY", "APIKEY", "CRED", "PASSPHRASE")

# A PATH is not a secret. MEXC_CREDENTIALS defaults to "credentials.bin" and the
# control center defaults to "/opt/trading-bot/credentials.bin" — both matched
# "CRED" and both are correct code. Keep the broad name list (so a secret in
# MEXC_CRED is still caught) and exempt only defaults that are shaped like a file
# path. The trade-off is explicit: a secret that happens to look like "a.bcd"
# would slip through. Real ones do not.
PATHISH = re.compile(r"^(/|\./|\.\./)|^[\w.@-]+\.[A-Za-z0-9]{1,5}$")
hits = []
for line in sys.stdin.read().splitlines():
    p = pathlib.Path(line)
    if not p.exists():
        continue
    try:
        tree = ast.parse(p.read_text(encoding="utf-8", errors="replace"), filename=line)
    except SyntaxError:
        continue  # check 1 owns parse failures
    for n in ast.walk(tree):
        if not isinstance(n, ast.Call) or len(n.args) < 2:
            continue
        f = n.func
        name = (f.attr if isinstance(f, ast.Attribute) else
                f.id if isinstance(f, ast.Name) else "")
        if name not in ("getenv", "get"):
            continue
        var, dflt = n.args[0], n.args[1]
        if not (isinstance(var, ast.Constant) and isinstance(var.value, str)):
            continue
        if not (isinstance(dflt, ast.Constant) and isinstance(dflt.value, str)):
            continue
        if not dflt.value:
            continue  # "" is the correct, intended pattern
        if PATHISH.match(dflt.value):
            continue  # a filename/path default, not a credential
        if any(s in var.value.upper() for s in SENSITIVE):
            hits.append(f"{line}:{n.lineno}: {var.value} has a non-empty literal default")
print("\n".join(hits))
print(f"__HC__{len(hits)}")
' 2>&1)
hc_rc=$?
if [ "$hc_rc" -ne 0 ]; then
  unproven "hardcoded-default check crashed (rc=$hc_rc): $(printf '%s' "$hc_out" | tail -1)"
elif ! printf '%s' "$hc_out" | grep -q '__HC__'; then
  unproven "hardcoded-default check produced no verdict — refusing to call that a pass"
else
  hc_n=$(printf '%s' "$hc_out" | sed -n 's/^__HC__//p')
  if [ "$hc_n" = "0" ]; then
    ok "no security-sensitive env var has a hardcoded fallback value"
  else
    bad "$hc_n hardcoded secret default(s) — gitleaks does not catch these:"
    printf '%s\n' "$hc_out" | grep -v '__HC__' | sed 's/^/    /'
  fi
fi

# --- 7. no legacy zero-salt KDF remains -------------------------------------- #
# Twelve copies of the credential code derived their Fernet key with
# `salt = b"\x00" * 16`. A fixed, publicly-known salt makes the password->key
# mapping identical for everyone, so ONE precomputed table against this exact KDF
# breaks every credentials.bin this repo has ever written. src/aiqso_creds.py is
# now the single implementation and uses a per-file random salt. This check is
# what stops a copy-paste from bringing the weak path back — a migration is only
# durable once a gate defends it.
#
# Done in python3 rather than `grep -E` on purpose: the pattern needs a
# backreference to match the quote style, and it must survive shell quoting.
# The script arrives via -c (argv), so the pipe still owns stdin — see check 1.
#
# Exempt by NAME, never by pattern (gate-design rule 6), and fail on a STALE
# exemption: tests/test_aiqso_creds.py must KEEP building a legacy zero-salt
# file, because that is how it proves load_credentials() refuses one. If that
# test stops doing so, the exemption is covering nothing and must be removed.
#
# SCOPE WIDENED 2026-07-31 — and the rescue/ carve-out is GONE, because rescue/ is
# gone. The previous version of this comment explained that rescue/ was quarantine
# holding un-migrated host code, so scanning it would keep the gate permanently
# red. That reconciliation is now done: every rescued file was either migrated into
# deployments/ or parked in candidates/, and rescue/ was deleted. The exemption
# would now be a STALE one, hiding real code rather than acknowledged quarantine.
#
# Scope is now every path that ships or runs: src/ (the shared library),
# deployments/ (what lands on each host), candidates/ (not deployed, but one
# `cp` away from being), and tests/.
# scripts/ IS in scope, and that is load-bearing rather than tidy: the v1->v2
# migration tool must contain a zero-salt reader to read v1 at all. Left out of
# scope it would be an ACCIDENTAL exemption — the weak KDF living on in a file
# nothing checks. In scope and exempt BY NAME, the stale-exemption rule applies to
# it too: once the migration is done and that reader is deleted, the gate fails
# until the exemption is dropped, so the quarantine cannot outlive its purpose.
ZS_EXEMPT="tests/test_aiqso_creds.py scripts/migrate_credentials_v1_to_v2.py"
zs_out=$(git ls-files 'src/*.py' 'tests/*.py' 'deployments/*.py' 'candidates/*.py' 'scripts/*.py' | ZS_EXEMPT="$ZS_EXEMPT" python3 -c '
import os, re, sys, pathlib
RE = re.compile(r"""b(["\x27])\\x00\1\s*\*\s*16""")
exempt = set(os.environ["ZS_EXEMPT"].split())
hits = {}
for line in sys.stdin.read().splitlines():
    p = pathlib.Path(line)
    if not p.exists():
        continue
    for i, src in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        if RE.search(src):
            hits.setdefault(line, []).append(i)
print("__OFFENDERS__" + " ".join(sorted(
    "%s:%s" % (f, ",".join(map(str, ls))) for f, ls in hits.items() if f not in exempt)))
print("__STALE__" + " ".join(sorted(e for e in exempt if e not in hits)))
' 2>&1)
zs_rc=$?
if [ "$zs_rc" -ne 0 ]; then
  unproven "zero-salt check crashed (rc=$zs_rc): $(printf '%s' "$zs_out" | tail -1)"
elif ! printf '%s' "$zs_out" | grep -q '__OFFENDERS__'; then
  unproven "zero-salt check produced no verdict — refusing to call that a pass"
else
  zs_off=$(printf '%s' "$zs_out" | sed -n 's/^__OFFENDERS__//p')
  zs_stale=$(printf '%s' "$zs_out" | sed -n 's/^__STALE__//p')
  if [ -n "$zs_off" ]; then
    bad "legacy zero-salt PBKDF2 remains — derive via src/aiqso_creds.py instead: $zs_off"
  elif [ -n "$zs_stale" ]; then
    bad "stale zero-salt exemption — that file no longer needs one, drop it: $zs_stale"
  else
    ok "no legacy zero-salt KDF (exempt by name: $ZS_EXEMPT)"
  fi
fi

# --- 8. the repo's own test scripts actually pass ---------------------------- #
# IN SCOPE, despite the header's "does the bot trade correctly is out of scope":
# that exclusion is about MEXC, and these tests take no credentials and open no
# socket. They are pure-function checks that run on a bare laptop, exactly like
# every check above. Until now NOTHING executed them — tests/ could rot silently
# while this gate stayed green, and a test nothing runs is only documentation.
# What forced the issue: tests/test_convert_to_usdt.py defends a real-money bug
# (`xrp all` rounding a sell quantity UP, above the balance, so MEXC rejects the
# whole order and an exit the operator believes happened did not).
#
# PYTHONDONTWRITEBYTECODE=1 is load-bearing, not tidiness: without it the test
# imports write __pycache__ and the mutation guard below correctly fails the gate.
#
# </dev/null per check 1's lesson: a test that read stdin would otherwise eat the
# file list this loop is iterating. Process substitution, not a pipe, so the
# counters survive (a `git ls-files | while` runs the body in a subshell).
# Read line-by-line rather than $(...) word-splitting — a filename with a space
# would otherwise become two paths that do not exist, and read as clean.
#
# Each script exits 0 PASS / 1 FAIL / 3 UNKNOWN. 3 propagates as unproven
# (gate-design rule 1) — a missing dependency is never the repo's fault, and
# never a pass.
test_fail=""; test_unknown=""; test_ran=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  test_ran=$((test_ran+1))
  test_out=$(PYTHONDONTWRITEBYTECODE=1 python3 "$t" 2>&1 </dev/null)
  test_rc=$?
  case "$test_rc" in
    0) ;;
    3) test_unknown="$test_unknown $t" ;;
    *) test_fail="$test_fail $t(rc=$test_rc)"
       printf '%s\n' "$test_out" | grep -E '^ *FAIL|^FAIL' | head -5 | sed 's/^/    /' ;;
  esac
done < <(git ls-files 'tests/test_*.py')
if [ "$test_ran" -eq 0 ]; then
  unproven "no tests/test_*.py found — this repo is expected to have test scripts"
elif [ -n "$test_fail" ]; then
  bad "repo test script(s) FAILED:$test_fail"
elif [ -n "$test_unknown" ]; then
  unproven "repo test script(s) could not run, dependency missing:$test_unknown"
else
  ok "$test_ran repo test script(s) pass"
fi

# --- mutation guard, closing half ------------------------------------------- #
after=$(git status --porcelain | shasum -a 256 | cut -d' ' -f1)
if [ "$before" = "$after" ]; then
  ok "gate mutated nothing (git status unchanged)"
else
  bad "THIS GATE MUTATED THE TREE — git status changed while it ran"
fi

# --- verdict ----------------------------------------------------------------- #
printf '\n%d passed · %d failed · %d unproven\n' "$pass" "$fail" "$unknown"
if   [ "$fail"    -gt 0 ]; then printf 'FAIL\n';    exit 1
elif [ "$unknown" -gt 0 ]; then printf 'UNKNOWN\n'; exit 3
else                            printf 'PASS\n';    exit 0
fi
