#!/usr/bin/env bash
# One-shot installer for the A-Share Invest skill (macOS / Linux).
#
# One command (no repo checkout, no GitHub account needed):
#   curl -fsSL https://raw.githubusercontent.com/blz89/invest-skill/main/install.sh | bash
#
# What it does (all local, paper trading only, no broker connection):
#   1. get the code      git clone / update into the install dir (curl zip if git is absent)
#   2. venv + deps       stock/.venv, requirements.txt, stock/ (editable), pypdf
#   3. verify            offline self-test (scripts/selftest_all.py --fast)
#   4. data layout       stock/data/invest/cache -> stock/data/shared/cache (symlink)
#   5. paper ledger      create the 50k ledger (scripts/weekly.py --init)
#   6. cron              Mon-Fri 19:00 data, 20:00 patrol; Wed+Sat 20:30 decision
#
# Overridable via environment variables:
#   INVEST_SKILL_DIR         install dir (default: ~/.dsh/skills/invest)
#   INVEST_SKILL_REF         branch or tag (default: main)
#   INVEST_SKILL_SKIP_TEST   set to 1 to skip the self-test
#   INVEST_SKILL_NO_CRON     set to 1 to skip cron registration
#   INVEST_SKILL_SRC         install from this local checkout instead of cloning (offline / CI)
#   INVEST_SKILL_PIP_INDEX   PyPI index, e.g. https://pypi.tuna.tsinghua.edu.cn/simple
#   INVEST_SKILL_CRON_TZ     time zone for the cron block (default: Asia/Shanghai)
#
# Exit code: 0 = installed and verified, non-zero = failed (safe to re-run).

set -euo pipefail

DIR="${INVEST_SKILL_DIR:-$HOME/.dsh/skills/invest}"
REPO="${INVEST_SKILL_REPO:-https://github.com/blz89/invest-skill.git}"
REF="${INVEST_SKILL_REF:-main}"
SKIP_TEST="${INVEST_SKILL_SKIP_TEST:-0}"
NO_CRON="${INVEST_SKILL_NO_CRON:-0}"
PIP_INDEX="${INVEST_SKILL_PIP_INDEX:-}"
LEDGER="50k"

log() { printf '==> %s\n' "$*"; }
ok()  { printf 'OK  %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if command -v python3 >/dev/null 2>&1; then
  PY=python3
elif command -v python >/dev/null 2>&1; then
  PY=python
else
  die "Python 3.10+ not found in PATH (install python3 and re-run)"
fi
"$PY" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)' \
  || die "Python 3.10+ required"
ok "python: $("$PY" -c 'import sys; print(sys.executable, sys.version.split()[0])')"

# --- 1. code ---------------------------------------------------------------
fetch_zip() {
  command -v curl >/dev/null 2>&1 || die "need git or curl to download the code"
  command -v unzip >/dev/null 2>&1 || die "unzip not found (apt install unzip / brew install unzip)"
  TMP="$(mktemp -d)"
  ZIP="$TMP/src.zip"
  got=0
  for u in \
    "https://codeload.github.com/blz89/invest-skill/zip/refs/heads/$REF" \
    "https://codeload.github.com/blz89/invest-skill/zip/refs/tags/$REF" \
    "https://gh-proxy.com/https://github.com/blz89/invest-skill/archive/refs/heads/$REF.zip" \
    "https://gh-proxy.com/https://github.com/blz89/invest-skill/archive/refs/tags/$REF.zip"; do
    if curl -fsSL --max-time 300 "$u" -o "$ZIP"; then got=1; break; fi
    log "download failed: $u"
  done
  [ "$got" -eq 1 ] || die "could not download the repository zip (network/proxy); retry, or clone manually and re-run with INVEST_SKILL_DIR"
  mkdir -p "$TMP/x"
  unzip -q "$ZIP" -d "$TMP/x"
  TOP="$(find "$TMP/x" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  [ -n "$TOP" ] || die "unexpected zip layout"
  mkdir -p "$DIR"
  cp -R "$TOP"/. "$DIR"/
  rm -rf "$TMP"
}

mkdir -p "$(dirname "$DIR")"
if [ -n "${INVEST_SKILL_SRC:-}" ]; then
  [ -f "$INVEST_SKILL_SRC/install.sh" ] || die "INVEST_SKILL_SRC=$INVEST_SKILL_SRC does not look like the repository"
  log "Installing from local checkout: $INVEST_SKILL_SRC"
  mkdir -p "$DIR"
  ( cd "$INVEST_SKILL_SRC" && tar -cf - \
      --exclude=.git --exclude=.venv --exclude=ledger --exclude=out \
      --exclude=__pycache__ --exclude='*.pyc' --exclude=logs . ) | ( cd "$DIR" && tar -xf - )
elif [ -d "$DIR/.git" ]; then
  command -v git >/dev/null 2>&1 || die "existing checkout found but git is missing"
  log "Updating existing checkout at $DIR"
  ok_fetch=0
  for i in 1 2 3; do
    if git -C "$DIR" fetch --depth 1 "$REPO" "$REF"; then ok_fetch=1; break; fi
    log "git fetch attempt $i failed; retrying in 3s"
    sleep 3
  done
  [ "$ok_fetch" -eq 1 ] || die "git fetch failed (ref: $REF; network?)"
  git -C "$DIR" reset --hard FETCH_HEAD || die "git reset failed"
elif command -v git >/dev/null 2>&1; then
  if [ -e "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null || true)" ] && [ ! -d "$DIR/.git" ]; then
    die "$DIR exists and is not empty; remove it or set INVEST_SKILL_DIR"
  fi
  ok_clone=0
  for i in 1 2 3; do
    rm -rf "$DIR"
    if git clone --depth 1 --branch "$REF" "$REPO" "$DIR"; then ok_clone=1; break; fi
    log "git clone attempt $i failed; retrying in 3s"
    sleep 3
  done
  if [ "$ok_clone" -ne 1 ]; then
    log "git clone failed (network): falling back to zip download"
    rm -rf "$DIR"
    fetch_zip
  fi
else
  log "git not found: downloading the repository zip"
  fetch_zip
fi

# --- 2. venv + deps --------------------------------------------------------
VENV="$DIR/stock/.venv"
VPY="$VENV/bin/python"
if [ ! -x "$VPY" ]; then
  log "Creating Python venv: stock/.venv"
  "$PY" -m venv "$VENV" || die "failed to create venv (is the venv module available?)"
fi

pip_install() {
  if [ -n "$PIP_INDEX" ]; then
    "$VPY" -m pip install --quiet --disable-pip-version-check -i "$PIP_INDEX" "$@"
  else
    "$VPY" -m pip install --quiet --disable-pip-version-check "$@" && return 0
    log "retrying with the Tsinghua PyPI mirror"
    "$VPY" -m pip install --quiet --disable-pip-version-check "$@" -i https://pypi.tuna.tsinghua.edu.cn/simple
  fi
}

log "Installing Python dependencies (pandas, baostock, mini-racer, ...)"
"$VPY" -m pip install --upgrade pip --quiet --disable-pip-version-check || true
pip_install -r "$DIR/requirements.txt" || die "pip install -r requirements.txt failed"
pip_install -e "$DIR/stock" || die "pip install -e stock failed"
pip_install pypdf || die "pip install pypdf failed"

# --- 3. verify -------------------------------------------------------------
if [ "$SKIP_TEST" = "1" ]; then
  log "Skipping offline self-test (INVEST_SKILL_SKIP_TEST=1)"
else
  log "Running offline self-test (python scripts/selftest_all.py --fast)"
  ( cd "$DIR" && A_SHARE_OFFLINE=1 PYTHONIOENCODING=utf-8 TQDM_DISABLE=1 "$VPY" scripts/selftest_all.py --fast ) \
    || die "offline self-test failed"
  ok "offline self-test passed"
fi

# --- 4. shared data cache --------------------------------------------------
log "Preparing the shared data cache (stock/data/shared/cache)"
SHARED="$DIR/stock/data/shared/cache"
LINK="$DIR/stock/data/invest/cache"
mkdir -p "$SHARED" "$(dirname "$LINK")"
if [ -L "$LINK" ]; then
  ok "shared cache already linked"
elif [ -d "$LINK" ]; then
  if [ -n "$(ls -A "$LINK" 2>/dev/null || true)" ]; then
    mv "$LINK" "$LINK.bak-$(date +%Y%m%d_%H%M%S)"
  else
    rmdir "$LINK"
  fi
  ln -s "$SHARED" "$LINK"
else
  ln -s "$SHARED" "$LINK"
fi

# --- 5. paper ledger -------------------------------------------------------
log "Creating the paper ledger (ledger/state_$LEDGER.json)"
( cd "$DIR" && A_SHARE_OFFLINE=0 PYTHONIOENCODING=utf-8 TQDM_DISABLE=1 STOCK_HOME="$DIR/stock" \
    "$VPY" scripts/weekly.py --ledger "$LEDGER" --init ) || die "ledger init failed"

# --- 6. cron ---------------------------------------------------------------
if [ "$NO_CRON" = "1" ]; then
  log "Skipping cron registration (INVEST_SKILL_NO_CRON=1)"
elif command -v crontab >/dev/null 2>&1; then
  log "Registering cron jobs"
  INVEST_SKILL_LEDGER="$LEDGER" bash "$DIR/scheduled/install_cron.sh" install \
    || die "cron registration failed (run scheduled/install_cron.sh install manually)"
else
  log "crontab not found: schedule manually with scheduled/install_cron.sh, or use systemd timers"
fi

printf '\n'
ok "installed: $DIR"
ok "python:    $VPY"
ok "ledger:    $DIR/ledger/state_$LEDGER.json"
ok "data:      $DIR/stock/data/invest"
if command -v crontab >/dev/null 2>&1 && [ "$NO_CRON" != "1" ]; then
  printf '    cron: 19:00 data (Mon-Fri), 20:00 patrol (Mon-Fri), 20:30 decision (Wed/Sat)\n'
fi
printf '\nNext:\n'
printf '  - verify a run now (pure code, ~1 min): bash "%s/scheduled/run_patrol.sh"\n' "$DIR"
printf '  - fetch data + run the pipeline now:    bash "%s/scheduled/run_data.sh"\n' "$DIR"
printf '  - logs: %s/stock/data/logs   weekly reports: %s/stock/data/invest/out\n' "$DIR" "$DIR"
printf '  - remove the schedule: bash "%s/scheduled/install_cron.sh" remove\n' "$DIR"
printf '  - DSH picks it up as skill "invest" on the next session (if you use DSH).\n'
