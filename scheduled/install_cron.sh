#!/usr/bin/env bash
# Install / remove the A-Share Invest cron jobs (Linux/macOS).
#
#   ./scheduled/install_cron.sh install     add the block (idempotent: replaces an old one)
#   ./scheduled/install_cron.sh remove      remove the block, keep files/ledger
#   ./scheduled/install_cron.sh show        print the current block
#
# Default times (Mon-Fri data 19:00, patrol 20:00; Wed/Sat decision 20:30).
# System local time is used. If the machine is not in Asia/Shanghai, either run the
# cron daemon with TZ=Asia/Shanghai (cronie honours CRON_TZ below) or edit the times.
# Override per install:  INVEST_SKILL_LEDGER=50k INVEST_SKILL_CRON_TZ=Asia/Shanghai ./install_cron.sh
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LEDGER="${INVEST_SKILL_LEDGER:-50k}"
CRON_TZ="${INVEST_SKILL_CRON_TZ:-Asia/Shanghai}"
MARK="# >>> a-share-invest scheduled jobs >>>"
END="# <<< a-share-invest scheduled jobs <<<"
PY="$ROOT/stock/.venv/bin/python"

strip_block() {
  awk -v a="$MARK" -v b="$END" 'BEGIN{skip=0} $0==a{skip=1;next} $0==b{skip=0;next} skip==0{print}'
}

show_block() {
  crontab -l 2>/dev/null | awk -v a="$MARK" -v b="$END" 'BEGIN{show=0} $0==a{show=1} show==1{print} $0==b{show=0}'
}

case "${1:-install}" in
  install|--install)
    if [ ! -x "$PY" ]; then echo "ERROR: venv python missing: $PY (run ./install.sh first)" >&2; exit 1; fi
    for f in scheduled/run_data.sh scheduled/run_patrol.sh scheduled/run_decision.sh; do
      chmod +x "$ROOT/$f" 2>/dev/null || true
    done
    mkdir -p "$ROOT/stock/data/logs"
    cur="$(crontab -l 2>/dev/null | strip_block || true)"
    block="$(cat <<EOF
$MARK
# A-Share Invest ($ROOT) ledger=$LEDGER; times are $CRON_TZ
CRON_TZ=$CRON_TZ
0 19 * * 1-5 $ROOT/scheduled/run_data.sh >> $ROOT/stock/data/logs/cron_data.log 2>&1
0 20 * * 1-5 $ROOT/scheduled/run_patrol.sh >> $ROOT/stock/data/logs/cron_patrol.log 2>&1
30 20 * * 3,6 $ROOT/scheduled/run_decision.sh >> $ROOT/stock/data/logs/cron_decision.log 2>&1
$END
EOF
)"
    if [ -n "$cur" ]; then printf '%s\n%s\n' "$cur" "$block" | crontab -; else printf '%s\n' "$block" | crontab -; fi
    echo "installed cron block for $ROOT:"
    show_block
    ;;
  remove|--remove)
    cur="$(crontab -l 2>/dev/null | strip_block || true)"
    if [ -n "$cur" ]; then printf '%s\n' "$cur" | crontab -; else crontab -r 2>/dev/null || true; fi
    echo "removed cron block for $ROOT"
    ;;
  show|--show)
    block="$(show_block)"
    if [ -n "$block" ]; then echo "$block"; else echo "no a-share-invest cron block installed"; fi
    ;;
  *)
    echo "usage: $0 [install|remove|show]" >&2; exit 2
    ;;
esac
