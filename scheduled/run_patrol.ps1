<#
  A-Share Invest - 20:00 patrol (pure code, 0 token)
  Called by the Windows scheduled task A-Share-Invest-Patrol (Mon-Fri 20:00).

    1) scripts/paper_exec.py --ledger L     settle conditional orders that filled today
    2) scripts/patrol.py --date auto --brief risk / holdings brief -> out/patrol_*.md|json

  The 19:00 daily task already fetched today's data, so this never touches the network.
  Exit 0 = ok, 1 = at least one step failed (details in the log file).

  ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
param([string]$Ledger = '50k')

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$py = Join-Path $root 'stock\.venv\Scripts\python.exe'
if (-not (Test-Path $py)) { Write-Host "[patrol] ERROR: venv python missing: $py"; exit 1 }

$logDir = Join-Path $root 'stock\data\logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('patrol_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
$env:PYTHONIOENCODING = 'utf-8'; $env:PYTHONUTF8 = '1'; $env:TQDM_DISABLE = '1'
$env:STOCK_HOME = Join-Path $root 'stock'

$script:bad = 0
function Step([string]$name, [string[]]$cmdArgs) {
  $head = '[{0}] step {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $name
  Write-Host $head; Add-Content -Path $log -Value $head -Encoding utf8
  & $py @cmdArgs 2>&1 | Tee-Object -FilePath $log -Append | Out-Host
  $rc = $LASTEXITCODE
  if ($rc -ne 0) { $script:bad = 1; Add-Content -Path $log -Value ("[$name] rc=$rc") -Encoding utf8 }
}

Push-Location $root
try {
  Step 'paper_exec' @('scripts\paper_exec.py', '--ledger', $Ledger)
  Step 'patrol'     @('scripts\patrol.py', '--date', 'auto', '--brief')
} finally { Pop-Location }

$msg = '[{0}] patrol DONE rc={1} log={2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $script:bad, $log
Write-Host $msg; Add-Content -Path $log -Value $msg -Encoding utf8
exit $script:bad
