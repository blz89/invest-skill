<#
  Register / remove the A-Share Invest Windows scheduled tasks.

    A-Share-Invest-Daily     Mon-Fri 19:00  stock\scripts\daily_patrol.ps1  (fetch data + run pipeline + prune)
    A-Share-Invest-Patrol    Mon-Fri 20:00  scheduled\run_patrol.ps1        (settle orders + risk brief)
    A-Share-Invest-Decision  Wed,Sat 20:30  scheduled\run_decision.ps1      (doctor + weekly --reuse + scorecard)

  Usage (no admin needed by default):
    powershell -NoProfile -ExecutionPolicy Bypass -File scheduled\register_tasks.ps1
    ... -DryRun            show what would be registered, change nothing
    ... -Remove            unregister the three tasks (keeps files/ledger)
    ... -Highest           run as highest privileges (asks for admin; not required)
    ... -DailyTime 19:00 -PatrolTime 20:00 -DecisionTime 20:30
    ... -SkipDaily -SkipPatrol -SkipDecision

  ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
param(
  [string]$InstallDir = '',
  [string]$Ledger = '50k',
  [string]$DailyTime = '19:00',
  [string]$PatrolTime = '20:00',
  [string]$DecisionTime = '20:30',
  [string[]]$TradingDays = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday'),
  [switch]$SkipDaily,
  [switch]$SkipPatrol,
  [switch]$SkipDecision,
  [switch]$Remove,
  [switch]$DryRun,
  [switch]$Highest
)

$ErrorActionPreference = 'Stop'
if (-not $InstallDir) { $InstallDir = Split-Path -Parent $PSScriptRoot }
$InstallDir = (Resolve-Path $InstallDir).Path

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$user = '{0}\{1}' -f $env:USERDOMAIN, $env:USERNAME
$runLevel = if ($Highest) { 'Highest' } else { 'Limited' }
$prefix = 'A-Share-Invest'

$tasks = @(
  @{ Name = "$prefix-Daily";    Script = 'stock\scripts\daily_patrol.ps1'; Time = $DailyTime;
     Days = $TradingDays; Hours = 4; Extra = @('-Ledger', $Ledger); Skip = $SkipDaily },
  @{ Name = "$prefix-Patrol";   Script = 'scheduled\run_patrol.ps1';       Time = $PatrolTime;
     Days = $TradingDays; Hours = 1; Extra = @('-Ledger', $Ledger); Skip = $SkipPatrol },
  @{ Name = "$prefix-Decision"; Script = 'scheduled\run_decision.ps1';     Time = $DecisionTime;
     Days = @('Wednesday', 'Saturday'); Hours = 2; Extra = @('-Ledger', $Ledger); Skip = $SkipDecision }
)

function Get-TaskAction($t) {
  $scriptPath = Join-Path $InstallDir $t.Script
  $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $scriptPath, ($t.Extra -join ' ')
  New-ScheduledTaskAction -Execute $psExe -Argument $argLine -WorkingDirectory $InstallDir
}

function Get-TaskTrigger($t) {
  New-ScheduledTaskTrigger -Weekly -DaysOfWeek $t.Days -At $t.Time
}

function Get-TaskSettings($t) {
  New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours $t.Hours)
}

function Get-TaskPrincipal($t) {
  New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel $runLevel
}

function Show-Plan($t) {
  $scriptPath = Join-Path $InstallDir $t.Script
  Write-Host ('  {0,-24} {1,-10} {2,-22} {3}' -f $t.Name, $t.Time, ($t.Days -join ','), $scriptPath)
}

Write-Host "A-Share Invest scheduled tasks | dir: $InstallDir | ledger: $Ledger | run level: $runLevel"

if ($Remove) {
  foreach ($t in $tasks) {
    if (Get-ScheduledTask -TaskName $t.Name -ErrorAction SilentlyContinue) {
      if ($DryRun) { Write-Host "  [dry-run] would unregister $($t.Name)"; continue }
      Unregister-ScheduledTask -TaskName $t.Name -Confirm:$false
      Write-Host "  removed $($t.Name)"
    } else {
      Write-Host "  not present $($t.Name)"
    }
  }
  exit 0
}

$missing = @()
foreach ($t in $tasks) {
  if ($t.Skip) { continue }
  $p = Join-Path $InstallDir $t.Script
  if (-not (Test-Path $p)) { $missing += $p }
}
if ($missing.Count -gt 0) {
  Write-Host 'ERROR: required scripts not found:'
  $missing | ForEach-Object { Write-Host "  $_" }
  exit 1
}

if ($DryRun) {
  Write-Host '  [dry-run] would register:'
  foreach ($t in $tasks) { if (-not $t.Skip) { Show-Plan $t } }
  exit 0
}

foreach ($t in $tasks) {
  if ($t.Skip) { Write-Host "  skipped $($t.Name)"; continue }
  $action = Get-TaskAction $t
  $trigger = Get-TaskTrigger $t
  $settings = Get-TaskSettings $t
  $principal = Get-TaskPrincipal $t
  Register-ScheduledTask -TaskName $t.Name -Action $action -Trigger $trigger -Settings $settings `
    -Principal $principal -Description 'A-Share Invest (local, paper ledger; educational use)' -Force | Out-Null
  $info = Get-ScheduledTaskInfo -TaskName $t.Name
  Write-Host ('  registered {0,-24} next run: {1}' -f $t.Name, $info.NextRunTime)
}

Write-Host 'Done. Logs: <dir>\stock\data\logs   Ledger: <dir>\ledger'
Write-Host 'Remove later: powershell -NoProfile -ExecutionPolicy Bypass -File scheduled\register_tasks.ps1 -Remove'
