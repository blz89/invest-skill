# One-shot installer for the A-Share Invest skill (Windows / PowerShell 5.1+).
#
# One command (no repo checkout, no GitHub account needed):
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/blz89/invest-skill/main/install.ps1)))
#
# What it does (all local, paper trading only, no broker connection):
#   1. get the code      git clone / update into the install dir (zip download if git is absent)
#   2. python env        find Python 3.10+ (offers winget install when missing), create stock\.venv
#   3. dependencies      pip install requirements.txt + stock (editable) + pypdf
#   4. verify            run the offline self-test (scripts/selftest_all.py --fast)
#   5. data layout       shared cache junction: stock\data\invest\cache -> stock\data\shared\cache
#   6. paper ledger      create the 50k ledger (scripts/weekly.py --init)
#   7. daily schedule    register Windows tasks: Mon-Fri 19:00 data, 20:00 patrol,
#                        Wed+Sat 20:30 decision  (scheduled\register_tasks.ps1)
#
# Options:
#   -Dir <path>       install dir (default: %USERPROFILE%\.dsh\skills\invest)
#   -Ref <ref>        branch or tag (default: main)
#   -FromDir <path>   install from a local checkout instead of GitHub (offline / development)
#   -PythonExe <p>    use this Python interpreter (else auto-detect, then winget)
#   -PipIndex <url>   PyPI index, e.g. https://pypi.tuna.tsinghua.edu.cn/simple
#   -SkipTest         skip the offline self-test
#   -NoTasks          do not register the scheduled tasks
#   -RunNow           start the data task once after registering (verify end-to-end)
#
# Exit code: 0 = deployed and verified, non-zero = failed (safe to re-run).

[CmdletBinding()]
param(
    [string]$Dir = (Join-Path $env:USERPROFILE '.dsh\skills\invest'),
    [string]$Ref = 'main',
    [string]$FromDir = '',
    [string]$PythonExe = '',
    [string]$PipIndex = '',
    [switch]$SkipTest,
    [switch]$NoTasks,
    [switch]$RunNow
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$RepoUrl = 'https://github.com/blz89/invest-skill.git'
$Ledger = '50k'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message) { Write-Host "OK  $Message" -ForegroundColor Green }
function Stop-Install([string]$Message) { Write-Host "ERROR: $Message" -ForegroundColor Red; exit 1 }

$python = $null
$venvPython = ''

# --- 1. python 3.10+ --------------------------------------------------------
function Get-PyVersion([string]$exe, [string[]]$pre) {
    try {
        $out = & $exe @pre -c "import sys; print('%d.%d' % sys.version_info[:2])" 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
        return [version]($out.Trim())
    } catch { return $null }
}

function Find-Python {
    $list = New-Object System.Collections.ArrayList
    if ($PythonExe) {
        [void]$list.Add(@{ Exe = $PythonExe; Pre = @() })
    } else {
        foreach ($name in 'python', 'python3') {
            $c = Get-Command $name -ErrorAction SilentlyContinue
            if ($c) { [void]$list.Add(@{ Exe = $c.Source; Pre = @() }) }
        }
        $py = Get-Command py -ErrorAction SilentlyContinue
        if ($py) { [void]$list.Add(@{ Exe = $py.Source; Pre = @('-3') }) }
        $roots = @(
            (Join-Path $env:LOCALAPPDATA 'Programs\Python'),
            'C:\Python',
            (Join-Path $env:ProgramFiles 'Python')
        )
        foreach ($root in $roots) {
            if (-not $root -or -not (Test-Path $root)) { continue }
            Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object {
                    $e = Join-Path $_.FullName 'python.exe'
                    if (Test-Path $e) { [void]$list.Add(@{ Exe = $e; Pre = @() }) }
                }
        }
    }
    foreach ($item in $list) {
        $v = Get-PyVersion $item.Exe $item.Pre
        if ($v -and $v -ge [version]'3.10') { return $item }
    }
    return $null
}

$python = Find-Python
if (-not $python) {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $winget) {
        Stop-Install 'Python 3.10+ not found and winget is unavailable. Install Python from https://www.python.org/downloads/ and re-run.'
    }
    Write-Step 'Python 3.10+ not found: installing Python 3.13 with winget (one-time, a few minutes)'
    & winget install --id Python.Python.3.13 -e --source winget --scope user --silent --accept-package-agreements --accept-source-agreements
    $python = Find-Python
    if (-not $python) { Stop-Install 'winget finished but Python 3.10+ still not found; install it manually and re-run.' }
}
Write-Ok ("python: {0} (pre: {1})" -f $python.Exe, ($python.Pre -join ' '))

# --- 2. code ----------------------------------------------------------------
function Install-FromZip {
    $refs = @("refs/heads/$Ref", "refs/tags/$Ref")
    $urls = @()
    foreach ($r in $refs) {
        $urls += "https://codeload.github.com/blz89/invest-skill/zip/$r"
        $urls += "https://gh-proxy.com/https://github.com/blz89/invest-skill/archive/$r.zip"
    }
    $tmp = Join-Path $env:TEMP ('invest-skill-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $zip = Join-Path $tmp 'src.zip'
    $ok = $false
    foreach ($u in $urls) {
        try {
            Invoke-WebRequest -Uri $u -OutFile $zip -UseBasicParsing -TimeoutSec 180
            $ok = $true; break
        } catch { Write-Host "    download failed: $u" }
    }
    if (-not $ok) { Stop-Install 'could not download the repository zip (network / proxy?). Pass -FromDir <local checkout> to install offline.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $ext = Join-Path $tmp 'x'
    New-Item -ItemType Directory -Path $ext -Force | Out-Null
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $ext)
    $top = Get-ChildItem $ext -Directory | Where-Object { $_.Name -like 'invest-skill-*' } | Select-Object -First 1
    if (-not $top) { Stop-Install 'unexpected zip layout' }
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    Get-ChildItem -Force $top.FullName | ForEach-Object { Copy-Item $_.FullName -Destination $Dir -Recurse -Force }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

try {
    $Dir = [System.IO.Path]::GetFullPath($Dir)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Dir) | Out-Null

    $sameSource = $false
    if ($FromDir) {
        $src = [System.IO.Path]::GetFullPath($FromDir)
        if (Test-Path $Dir) {
            if ([System.IO.Path]::GetFullPath($Dir).TrimEnd('\') -eq $src.TrimEnd('\')) { $sameSource = $true }
        }
    }

    if ($sameSource) {
        Write-Step "Using the code already in $Dir"
    } elseif ($FromDir) {
        $src = [System.IO.Path]::GetFullPath($FromDir)
        Write-Step "Installing from local checkout: $src"
        New-Item -ItemType Directory -Force -Path $Dir | Out-Null
        & robocopy $src $Dir /E /NFL /NDL /NJH /NJS /NP /XD '.git' '.venv' '__pycache__' 'ledger' 'logs' 'data' /XF '*.pyc' | Out-Null
        if ($LASTEXITCODE -ge 8) { Stop-Install "robocopy failed (exit $LASTEXITCODE)" }
    } else {
        $git = Get-Command git -ErrorAction SilentlyContinue
        if (-not $git) {
            Write-Step 'git not found: downloading the repository zip'
            Install-FromZip
        } elseif (Test-Path (Join-Path $Dir '.git')) {
            Write-Step "Updating existing checkout at $Dir"
            $fetchOk = $false
            for ($i = 1; $i -le 2; $i++) {
                & git -C $Dir fetch --depth 1 $RepoUrl $Ref
                if ($LASTEXITCODE -eq 0) { $fetchOk = $true; break }
                Write-Host "    git fetch attempt $i failed; retrying..."
                Start-Sleep -Seconds 3
            }
            if (-not $fetchOk) { Stop-Install "git fetch failed (ref: $Ref; network?). Re-run, or pass -FromDir <local checkout>." }
            & git -C $Dir reset --hard FETCH_HEAD
            if ($LASTEXITCODE -ne 0) { Stop-Install 'git reset failed' }
        } else {
            if (Test-Path $Dir) {
                $extra = @(Get-ChildItem -Force $Dir | Where-Object { $_.Name -ne '.venv' })
                if ($extra.Count -gt 0) {
                    Stop-Install "$Dir exists and is not empty; remove it or pass -Dir <other path>"
                }
            }
            Write-Step "Cloning $RepoUrl ($Ref) into $Dir"
            $cloneOk = $false
            for ($i = 1; $i -le 3; $i++) {
                if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue }
                & git clone --depth 1 --branch $Ref $RepoUrl $Dir
                if ($LASTEXITCODE -eq 0) { $cloneOk = $true; break }
                Write-Host "    git clone attempt $i failed; retrying..."
                Start-Sleep -Seconds 3
            }
            if (-not $cloneOk) {
                Write-Step 'git clone failed (network): falling back to zip download'
                if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue }
                Install-FromZip
            }
        }
    }
} catch {
    Stop-Install $_.Exception.Message
}

$env:PYTHONIOENCODING = 'utf-8'
$env:TQDM_DISABLE = '1'
$env:STOCK_HOME = Join-Path $Dir 'stock'

# --- 3. venv + dependencies -------------------------------------------------
try {
    $venv = Join-Path $Dir 'stock\.venv'
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    if (-not (Test-Path $venvPython)) {
        if (Test-Path $venv) { Remove-Item $venv -Recurse -Force }
        Write-Step 'Creating Python venv: stock\.venv'
        $preArgs = @($python.Pre)
        & $python.Exe @preArgs -m venv $venv
        if ($LASTEXITCODE -ne 0) { Stop-Install 'failed to create venv (is the "venv" module available?)' }
    }

    $pipExtra = @()
    if ($PipIndex) { $pipExtra = @('-i', $PipIndex) }

    function Invoke-PipRetry([string[]]$PipArgs, [string]$What) {
        & $venvPython -m pip install --quiet --disable-pip-version-check @PipArgs @pipExtra
        if ($LASTEXITCODE -eq 0) { return $true }
        if (-not $PipIndex) {
            Write-Host '    retrying with the Tsinghua PyPI mirror'
            & $venvPython -m pip install --quiet --disable-pip-version-check @PipArgs -i 'https://pypi.tuna.tsinghua.edu.cn/simple'
            if ($LASTEXITCODE -eq 0) { return $true }
        }
        Write-Host "    $What failed"
        return $false
    }

    Write-Step 'Installing Python dependencies (pandas, baostock, mini-racer, ...)'
    & $venvPython -m pip install --upgrade pip --quiet --disable-pip-version-check @pipExtra
    if (-not (Invoke-PipRetry @('-r', (Join-Path $Dir 'requirements.txt')) 'requirements install')) {
        Stop-Install 'pip install -r requirements.txt failed'
    }
    if (-not (Invoke-PipRetry @('-e', (Join-Path $Dir 'stock')) 'stock package install')) {
        Stop-Install 'pip install -e stock failed'
    }
    # pypdf is optional at runtime (only cninfo.py --body needs it) but used by the tests.
    if (-not (Invoke-PipRetry @('pypdf') 'pypdf install')) {
        Stop-Install 'pip install pypdf failed'
    }
} catch {
    Stop-Install $_.Exception.Message
}

# --- 4. offline self-test ---------------------------------------------------
if (-not $SkipTest) {
    Write-Step 'Running offline self-test (python scripts/selftest_all.py --fast)'
    $env:A_SHARE_OFFLINE = '1'
    Push-Location $Dir
    try {
        & $venvPython (Join-Path $Dir 'scripts\selftest_all.py') --fast
    } finally {
        Pop-Location
        Remove-Item Env:\A_SHARE_OFFLINE -ErrorAction SilentlyContinue
    }
    if ($LASTEXITCODE -ne 0) { Stop-Install 'offline self-test failed' }
    Write-Ok 'offline self-test passed'
}

# --- 5. shared data cache ---------------------------------------------------
Write-Step 'Preparing the shared data cache (stock\data\shared\cache)'
$cacheLink = Join-Path $Dir 'stock\data\invest\cache'
$cacheItem = Get-Item -LiteralPath $cacheLink -Force -ErrorAction SilentlyContinue
if ($cacheItem -and $cacheItem.LinkType) {
    Write-Ok 'shared cache already linked'
} else {
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Dir 'stock\scripts\setup_shared_cache.ps1') -Execute
    if ($LASTEXITCODE -ne 0) { Stop-Install 'shared cache setup failed' }
}

# --- 6. paper ledger --------------------------------------------------------
Write-Step "Creating the paper ledger (ledger\state_$Ledger.json)"
Push-Location $Dir
try {
    # the ledger needs the trade calendar; never inherit an offline guard from the caller
    $env:A_SHARE_OFFLINE = '0'
    & $venvPython (Join-Path $Dir 'scripts\weekly.py') --ledger $Ledger --init
} finally {
    Pop-Location
    Remove-Item Env:\A_SHARE_OFFLINE -ErrorAction SilentlyContinue
}
if ($LASTEXITCODE -ne 0) { Stop-Install 'ledger init failed' }

# --- 7. scheduled tasks -----------------------------------------------------
if ($NoTasks) {
    Write-Host '    (scheduled tasks NOT registered: -NoTasks)'
} else {
    Write-Step 'Registering scheduled tasks (Mon-Fri 19:00 data, 20:00 patrol; Wed+Sat 20:30 decision)'
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Dir 'scheduled\register_tasks.ps1') -InstallDir $Dir -Ledger $Ledger
    if ($LASTEXITCODE -ne 0) { Stop-Install 'scheduled task registration failed' }
}

if ($RunNow -and -not $NoTasks) {
    Write-Step 'Starting the data task once to verify end-to-end (continues in the background)'
    Start-ScheduledTask -TaskName 'A-Share-Invest-Daily'
    Write-Host "    follow: $Dir\stock\data\logs ; status: Get-ScheduledTaskInfo -TaskName A-Share-Invest-Daily"
}

Write-Host ''
Write-Ok "installed: $Dir"
Write-Ok "python:    $venvPython"
Write-Ok "ledger:    $(Join-Path $Dir "ledger\state_$Ledger.json")"
Write-Ok "data:      $(Join-Path $Dir 'stock\data\invest')"
Write-Host ''
if (-not $NoTasks) {
    foreach ($name in 'A-Share-Invest-Daily', 'A-Share-Invest-Patrol', 'A-Share-Invest-Decision') {
        $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        if ($t) {
            $info = Get-ScheduledTaskInfo -TaskName $name
            Write-Host ('    {0}  next: {1}' -f $name, $info.NextRunTime)
        }
    }
}
Write-Host ''
Write-Host 'Next:'
Write-Host "  - verify a run now (pure code, ~1 min): powershell -NoProfile -ExecutionPolicy Bypass -File `"$Dir\scheduled\run_patrol.ps1`""
Write-Host "  - fetch data + run the pipeline now:    powershell -NoProfile -ExecutionPolicy Bypass -File `"$Dir\stock\scripts\daily_patrol.ps1`""
Write-Host "  - logs: $Dir\stock\data\logs   weekly reports: $Dir\stock\data\invest\out"
Write-Host "  - remove the schedule: powershell -NoProfile -ExecutionPolicy Bypass -File `"$Dir\scheduled\register_tasks.ps1`" -Remove"
Write-Host '  - DSH picks it up as skill "invest" on the next session (if you use DSH).'
