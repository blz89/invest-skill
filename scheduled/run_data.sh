#!/usr/bin/env bash
# A-Share Invest - 19:00 data job (Linux/macOS, pure code, 0 token)
#   1) stock prefetch   fetch today's market data (network)
#   2) scripts/run.py   screening + plan, reads the fresh cache
#   3) stock prune      housekeeping (keep 90 days)
# Exit 0 = ok, 1 = a step failed (see log).
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/stock/.venv/bin/python"
if [ ! -x "$PY" ]; then echo "[data] ERROR: venv python missing: $PY (run install.sh first)" >&2; exit 1; fi

export PYTHONIOENCODING=utf-8 PYTHONUTF8=1 TQDM_DISABLE=1 STOCK_HOME="$ROOT/stock"
LOG_DIR="$ROOT/stock/data/logs"; mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/data_$(date +%Y%m%d_%H%M%S).log"
cd "$ROOT" || exit 1

run() {
  local name="$1"; shift
  echo "[$name] $(date '+%F %T') $*" | tee -a "$LOG"
  "$@" 2>&1 | tee -a "$LOG"
  local rc=${PIPESTATUS[0]}
  if [ "$rc" -ne 0 ]; then echo "[$name] rc=$rc" | tee -a "$LOG"; fi
  return "$rc"
}

rc=0
run prefetch "$PY" -m stock prefetch --workers 8 || rc=1
if [ "$rc" -eq 0 ]; then run run "$PY" scripts/run.py || rc=1; fi
run prune "$PY" -m stock prune --days 90 || rc=1
echo "[data] done rc=$rc log=$LOG" | tee -a "$LOG"
exit "$rc"
