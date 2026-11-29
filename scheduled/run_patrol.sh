#!/usr/bin/env bash
# A-Share Invest - 20:00 patrol (Linux/macOS, pure code, 0 token)
#   1) scripts/paper_exec.py --ledger L     settle conditional orders that filled today
#   2) scripts/patrol.py --date auto --brief risk / holdings brief
# Uses the data fetched by the 19:00 job; no network fetch here.
# Exit 0 = ok, 1 = a step failed (see log).
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/stock/.venv/bin/python"
LEDGER="${LEDGER:-50k}"
if [ ! -x "$PY" ]; then echo "[patrol] ERROR: venv python missing: $PY (run install.sh first)" >&2; exit 1; fi

export PYTHONIOENCODING=utf-8 PYTHONUTF8=1 TQDM_DISABLE=1 STOCK_HOME="$ROOT/stock"
LOG_DIR="$ROOT/stock/data/logs"; mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/patrol_$(date +%Y%m%d_%H%M%S).log"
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
run paper_exec "$PY" scripts/paper_exec.py --ledger "$LEDGER" || rc=1
run patrol "$PY" scripts/patrol.py --date auto --brief || rc=1
echo "[patrol] done rc=$rc log=$LOG" | tee -a "$LOG"
exit "$rc"
