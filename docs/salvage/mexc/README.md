# docs/salvage/mexc

Two generic files kept from a retired private exchange-bot repo (salvaged 2026-12-01 before it
was archived). Reference copies only — **not wired** into alpha-gate's gate or package.

- `check.sh` — that repo's "is this tree safe to run?" gate (exit 0 PASS / 1 FAIL / 3 UNKNOWN).
  Worth reading for the patterns: dependency checks that return UNKNOWN rather than pass,
  a mutation guard, gitleaks over history *and* working tree with a parsed-report check,
  an AST check for hardcoded secret defaults in `os.getenv(...)` calls, a zero-salt KDF
  quarantine with by-name exemptions that fail when stale. Its paths assume the old repo's
  layout (`src/`, `deployments/`, `tests/`), so it will not run as-is here.
- `aiqso_creds.py` — a small credential store: PBKDF2-HMAC-SHA256 with a per-file random salt
  stored in the file header, Fernet encryption, atomic 0600 writes. No embedded secret; the
  password and the credential file are supplied at runtime.

Both come from a repository owned by the alpha-gate owner and are published here under this repository's
MIT licence. Strategy research and capital notes from the same repo stay private.
