<#
  A-Share Invest - Wednesday / Saturday 20:30 decision (pure code, 0 token)
  Called by the Windows scheduled task A-Share-Invest-Decision.

  Flow (mirrors scripts/decide.py, one ledger):
    1) doctor.py --ledger L           integrity / data-freshness gate (NO-GO aborts)
    2) out/stage3_plan.json missing?  run.py once (reads the 19:00 cache)
    3) weekly.py --ledger L --reuse   build targets -> orders -> paper ledger
       - rc=2 (plan capital stale, e.g. a sell settled at 20:00) -> run.py --only-plan, retry once
    4) review.py --ledger L           performance scorecard (non-strict, always 0 unless broken)

  Decision day never fetches data: it reuses what the Mon-Fri 19:00 task produced.
  Exit 0 = ok, 1 = aborted (details in the log file).

  ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
param([string]$Ledger = '50k', [switch]$SkipDoctor)

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$py = Join-Path $root 'stock\.venv\Scripts\python.exe'
$outDir = Join-Path $root 'stock\data\invest\out'
if (-not (Test-Path $py)) { Write-Host "[decision] ERROR: venv python missing: $py"; exit 1 }

$logDir = Join-Path $root 'stock\data\logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('decision_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
$env:PYTHONIOENCODING = 'utf-8'; $env:PYTHONUTF8 = '1'; $env:TQDM_DISABLE = '1'
$env:STOCK_HOME = Join-Path $root 'stock'
$env:A_SHARE_WORKDIR = Join-Path $root 'stock\data\invest'

function Run([string]$name, [string[]]$cmdArgs) {
  $head = '[{0}] step {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $name
  Write-Host $head; Add-Content -Path $log -Value $head -Encoding utf8
  & $py @cmdArgs 2>&1 | Tee-Object -FilePath $log -Append | Out-Host
  $rc = $LASTEXITCODE
  Add-Content -Path $log -Value ("[$name] rc=$rc") -Encoding utf8
  return $rc
}

Push-Location $root
$rc = 0
try {
  if (-not $SkipDoctor) {
    if ((Run 'doctor' @('scripts\doctor.py', '--ledger', $Ledger)) -ne 0) {
      $rc = 1
      Add-Content -Path $log -Value '[decision] doctor NO-GO: ledger/data not ready, decision skipped' -Encoding utf8
    }
  }

  if ($rc -eq 0) {
    if (-not (Test-Path (Join-Path $outDir 'stage3_plan.json'))) {
      Write-Host '[decision] out/stage3_plan.json missing -> run.py (cold path)'
      if ((Run 'run' @('scripts\run.py')) -ne 0) { $rc = 1 }
    }
  }

  if ($rc -eq 0) {
    $wrc = Run 'weekly' @('scripts\weekly.py', '--ledger', $Ledger, '--reuse')
    if ($wrc -eq 2) {
      Write-Host '[decision] plan capital stale -> run.py --only-plan, then retry weekly once'
      if ((Run 'run_plan' @('scripts\run.py', '--only-plan')) -eq 0) {
        $wrc = Run 'weekly_retry' @('scripts\weekly.py', '--ledger', $Ledger, '--reuse')
      }
    }
    if ($wrc -ne 0) { $rc = 1 }
  }

  if ($rc -eq 0) {
    # review is a report card: a non-zero exit means a real error, not a bad quarter.
    if ((Run 'review' @('scripts\review.py', '--ledger', $Ledger)) -ne 0) { $rc = 1 }
  }
} finally { Pop-Location }

$msg = '[{0}] decision DONE rc={1} log={2} (weekly report under stock\data\invest\out)' -f `
  (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $rc, $log
Write-Host $msg; Add-Content -Path $log -Value $msg -Encoding utf8
exit $rc
