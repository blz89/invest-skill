#!/usr/bin/env bash
# A-Share Invest - Wednesday / Saturday 20:30 decision (Linux/macOS, pure code, 0 token)
#   1) doctor.py --ledger L            integrity / data-freshness gate
#   2) out/stage3_plan.json missing?   run.py once
#   3) weekly.py --ledger L --reuse    targets -> orders -> paper ledger
#      rc=2 (plan capital stale) -> run.py --only-plan, retry once
#   4) review.py --ledger L            scorecard (non-strict)
# Decision day never fetches data.
# Exit 0 = ok, 1 = aborted (see log).
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/stock/.venv/bin/python"
LEDGER="${LEDGER:-50k}"
OUT="$ROOT/stock/data/invest/out"
if [ ! -x "$PY" ]; then echo "[decision] ERROR: venv python missing: $PY (run install.sh first)" >&2; exit 1; fi

export PYTHONIOENCODING=utf-8 PYTHONUTF8=1 TQDM_DISABLE=1 STOCK_HOME="$ROOT/stock"
LOG_DIR="$ROOT/stock/data/logs"; mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/decision_$(date +%Y%m%d_%H%M%S).log"
cd "$ROOT" || exit 1

run() {
  local name="$1"; shift
  echo "[$name] $(date '+%F %T') $*" | tee -a "$LOG"
  "$@" 2>&1 | tee -a "$LOG"
  local rc=${PIPESTATUS[0]}
  echo "[$name] rc=$rc" | tee -a "$LOG"
  return "$rc"
}

rc=0
if ! run doctor "$PY" scripts/doctor.py --ledger "$LEDGER"; then
  echo "[decision] doctor NO-GO: ledger/data not ready, decision skipped" | tee -a "$LOG"
  rc=1
fi

if [ "$rc" -eq 0 ] && [ ! -f "$OUT/stage3_plan.json" ]; then
  run run "$PY" scripts/run.py || rc=1
fi

if [ "$rc" -eq 0 ]; then
  run weekly "$PY" scripts/weekly.py --ledger "$LEDGER" --reuse; wrc=$?
  if [ "$wrc" -eq 2 ]; then
    echo "[decision] plan capital stale -> run.py --only-plan, retry weekly once" | tee -a "$LOG"
    if run run_plan "$PY" scripts/run.py --only-plan; then
      run weekly_retry "$PY" scripts/weekly.py --ledger "$LEDGER" --reuse; wrc=$?
    fi
  fi
  [ "$wrc" -ne 0 ] && rc=1
fi

if [ "$rc" -eq 0 ]; then
  run review "$PY" scripts/review.py --ledger "$LEDGER" || rc=1
fi

echo "[decision] done rc=$rc log=$LOG (weekly report under stock/data/invest/out)" | tee -a "$LOG"
exit "$rc"
