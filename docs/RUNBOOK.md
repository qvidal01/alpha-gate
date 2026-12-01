---
runbook: true
repo: alpha-gate
status: paused
type: experiment
updated: 2026-12-01
health: unknown
deploy: capture host via cron; host identity and live state are unknown
next: record realized Sharpe per trial before sealing additional strategies
owner: aiqso
verdict: archive
---

# alpha-gate — Runbook

## Purpose

`alpha-gate` is a forward-only experiment for disproving trading strategies before
they receive capital. It pre-registers strategy code and parameters, captures only
new public market data, accounts for venue fees and order-book slippage, compares
results with buy-and-hold, and deflates Sharpe ratios by the number of attempted
trials. It is deliberately unable to place orders, sign requests, or store exchange
credentials. A `PASS` justifies more testing, not deployment of capital.

## Stack

- Python 3.10+ package using setuptools, pandas, and NumPy.
- `pytest` is the development/test dependency.
- CLI entry point: `alpha-gate` / `python -m alpha_gate.cli`.
- Public MEXC market data; no API keys.
- Append-only bar data and immutable JSON trial seals in `registry/`.

## Where it runs

Repository documentation names only an unspecified **capture host** as the system of
record. `CLAUDE.md` says capture runs there at minute 3 of every hour, logging wherever the
cron entry redirects output; `README.md` instead shows a scheduling example at
minute 0. The host identity, installed cron entries, notification target, backup
target, and current process health are not verifiable from the repository.

Do not run a second capture on another machine: divergent append-only records cannot
be reconciled without resembling prohibited backfill.

## Run / deploy

Set up and verify the repository:

```bash
cd ~/projects/alpha-gate
python3 -m venv .venv
./.venv/bin/pip install -e ".[dev]"
./scripts/check.sh
```

Operate or inspect an already sealed trial:

```bash
cd ~/projects/alpha-gate
./.venv/bin/python -m alpha_gate.cli capture
./.venv/bin/python -m alpha_gate.cli status
./.venv/bin/python -m alpha_gate.cli trials
./.venv/bin/python -m alpha_gate.cli evaluate
```

The documented cron example is:

```cron
0 * * * *  cd ~/projects/alpha-gate && ./scripts/daily.sh capture
5 13 * * * cd ~/projects/alpha-gate && ./scripts/daily.sh report
```

Before installing it, reconcile the capture minute with the minute-3 claim in
`CLAUDE.md` and confirm that only the system-of-record host captures data.

## Health & recovery

Health is **unknown** because the repository contains no current runtime evidence.
Use `./scripts/check.sh` as the trust gate: exit 0 is PASS, 1 is FAIL, and 3 is
UNKNOWN; UNKNOWN is never success. Then inspect `status`, `trials`, and `evaluate`.

If capture has gaps, do not backfill `data/bars/`. Restore forward capture and wait;
if the gap is material, seal a fresh trial and restart the clock. Never edit an
existing file in `registry/`, and do not edit
`src/alpha_gate/strategies/_indicators_salvaged.py`, because its hash is part of the
sealed evidence. The harness must never gain order placement, request signing, API
keys, or credential storage.

## Current status

The latest commit is `3cea809` from 2026-09-02, so the repository is paused under the
recency rule. That commit relicensed the project to MIT and made backup and
notification hosts configuration-only. The preceding August commits hardened the
trust gate for corrupted seals, test-collection failures, unhashable files, and
untracked Python files; the July commits added coverage reporting, backup rewrite
detection, capture-density gating, and Minimum Track Record Length.

Repository docs still describe only Trial #1, sealed 2026-07-31 for `ta_aggregate`
on BTC, ETH, XRP, and FLR. Its documented earliest possible verdict was approximately
2026-10-29, but no later verdict is recorded in the allowed repository evidence.
Before adding trials, `docs/METHOD.md` recommends recording each trial's realized
per-observation Sharpe and using empirical cross-trial variance once at least two
trials exist.

Verdict reason: archive because development is paused and runtime health is unknown, but the unique sealed experiment and honesty controls remain worth keeping.

## Links

- [README](../README.md) — rationale, verdict meanings, usage, and limitations.
- [Operator notes](../CLAUDE.md) — invariants and capture discipline.
- [Method notes](METHOD.md) — statistical implementation and known departures.
- Odoo project: not named in `CLAUDE.md` or `docs/`.
