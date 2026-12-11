[CmdletBinding()]
param(
    [string]$Distro = 'Ubuntu-24.04',
    [switch]$Web,
    [switch]$NoLaunch,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$WslExe = Join-Path $env:WINDIR 'System32\wsl.exe'

function Write-Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function ConvertTo-BashLiteral([string]$Value) {
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function ConvertTo-PowerShellLiteral([string]$Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

function Invoke-WingetInstall([string]$PackageId, [string]$Override = '') {
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "winget is not installed. Install $PackageId manually, then rerun this script."
    }
    $arguments = @(
        'install', '--id', $PackageId, '--exact',
        '--accept-package-agreements', '--accept-source-agreements'
    )
    if ($Override) {
        $arguments += @('--override', $Override)
    } else {
        $arguments += '--silent'
    }
    & $winget.Source @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "winget could not install $PackageId (exit code $LASTEXITCODE)."
    }
}

function Ensure-Git {
    if (Get-Command git.exe -ErrorAction SilentlyContinue) { return }
    Write-Step 'Installing Git for Windows'
    Invoke-WingetInstall -PackageId 'Git.Git'
    $gitCmd = Join-Path $env:ProgramFiles 'Git\cmd'
    if (Test-Path (Join-Path $gitCmd 'git.exe')) {
        $env:Path = "$gitCmd;$env:Path"
    }
    if (-not (Get-Command git.exe -ErrorAction SilentlyContinue)) {
        throw 'Git installation finished, but git.exe is not available in this terminal. Close and reopen the setup script.'
    }
}

function Add-UserPathEntry([string]$Directory) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries = @($userPath -split ';' | Where-Object { $_ })
    if ($entries -notcontains $Directory) {
        $newPath = (@($entries) + $Directory) -join ';'
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    }
    if (($env:Path -split ';') -notcontains $Directory) {
        $env:Path = "$Directory;$env:Path"
    }
}

function Install-FlutterStable {
    Ensure-Git
    Write-Step 'Downloading the latest Flutter stable SDK'
    $releaseIndex = Invoke-RestMethod -Uri 'https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json'
    $stableHash = $releaseIndex.current_release.stable
    $release = $releaseIndex.releases | Where-Object { $_.hash -eq $stableHash } | Select-Object -First 1
    if (-not $release -or -not $release.archive) {
        throw 'Flutter release metadata did not contain the current stable Windows SDK.'
    }

    $downloadRoot = Join-Path $env:TEMP ('surveillance_flutter_' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $downloadRoot
    $zipPath = Join-Path $downloadRoot 'flutter.zip'
    $stagePath = Join-Path $downloadRoot 'unpacked'
    $installPath = Join-Path $env:LOCALAPPDATA ("Programs\flutter_" + $release.version)
    try {
        Invoke-WebRequest -Uri ($releaseIndex.base_url.TrimEnd('/') + '/' + $release.archive) -OutFile $zipPath
        if ($release.sha256) {
            $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actualHash -ne $release.sha256.ToLowerInvariant()) {
                throw 'Flutter SDK download checksum did not match its release metadata.'
            }
        }
        Expand-Archive -LiteralPath $zipPath -DestinationPath $stagePath
        $stagedFlutter = Join-Path $stagePath 'flutter'
        if (-not (Test-Path (Join-Path $stagedFlutter 'bin\flutter.bat'))) {
            throw 'The downloaded Flutter archive did not contain bin\flutter.bat.'
        }
        if (-not (Test-Path $installPath)) {
            Move-Item -LiteralPath $stagedFlutter -Destination $installPath
        }
    } finally {
        Remove-Item -LiteralPath $downloadRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    $flutterBin = Join-Path $installPath 'bin'
    Add-UserPathEntry -Directory $flutterBin
    Write-Host "Installed Flutter $($release.version) at $installPath"
}

function Get-FlutterExecutable {
    $command = Get-Command flutter.bat -ErrorAction SilentlyContinue
    if (-not $command) { $command = Get-Command flutter -ErrorAction SilentlyContinue }
    if ($command -and $command.Source) { return $command.Source }
    return $null
}

function Get-VsWhere {
    $candidate = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $candidate) { return $candidate }
    return $null
}

function Test-VsCppToolchain {
    $vswhere = Get-VsWhere
    if (-not $vswhere) { return $false }
    $installations = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
    return [bool](@($installations | Where-Object { $_ -and (Test-Path $_) }).Count)
}

function Ensure-WindowsBuildTools {
    if ($Web -or (Test-VsCppToolchain)) { return }
    Write-Step 'Installing Visual Studio C++ build tools for the Windows Flutter app'
    $override = '--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended'
    Invoke-WingetInstall -PackageId 'Microsoft.VisualStudio.2022.BuildTools' -Override $override
    if (-not (Test-VsCppToolchain)) {
        throw 'The C++ toolchain is still missing. Install Visual Studio 2022 with the Desktop development with C++ workload, then rerun.'
    }
}

function Get-InstalledDistros {
    $raw = (& $WslExe --list --quiet 2>$null | Out-String) -replace [string][char]0, ''
    return @($raw -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Ensure-WslDistro {
    $distros = Get-InstalledDistros
    if ($distros -notcontains $Distro) {
        if ($CheckOnly) {
            throw "$Distro is not installed. Rerun without -CheckOnly to install WSL/Ubuntu, or install it manually."
        }
        Write-Step "Installing WSL distribution $Distro"
        Write-Host 'Windows may request administrator approval and a restart. After installation, open Ubuntu once, create its Linux username/password, then run this script again.' -ForegroundColor Yellow
        try {
            & $WslExe --install --distribution $Distro
            if ($LASTEXITCODE -ne 0) { throw "wsl --install returned $LASTEXITCODE" }
        } catch {
            Start-Process -FilePath $WslExe -ArgumentList @('--install', '--distribution', $Distro) -Verb RunAs -Wait
        }
        throw "Finish the WSL first-run setup for $Distro, restart Windows if requested, and rerun setup_and_run.cmd."
    }

    $verboseList = (& $WslExe --list --verbose 2>$null | Out-String) -replace [string][char]0, ''
    $escapedDistro = [regex]::Escape($Distro)
    $match = [regex]::Match($verboseList, "(?m)^\s*\*?\s*$escapedDistro\s+(Running|Stopped)\s+(\d+)\s*$")
    if ($match.Success -and $match.Groups[2].Value -eq '1') {
        if ($CheckOnly) { throw "$Distro is WSL 1; convert it to WSL 2 before using Gazebo." }
        Write-Step "Converting $Distro to WSL 2"
        & $WslExe --set-version $Distro 2
        if ($LASTEXITCODE -ne 0) { throw "Could not convert $Distro to WSL 2." }
    }
}

function Invoke-WslBash([string]$Command) {
    # Pass a base64 payload so PowerShell 5's native-argument quoting cannot
    # split embedded quotes, newlines, or bash operators in the setup script.
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Command))
    $bashCommand = "printf '%s' '$payload' | base64 -d | bash"
    & $WslExe -d $Distro --exec bash -lc $bashCommand 2>&1 | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) {
        throw "A WSL setup command failed with exit code $LASTEXITCODE. Fix the error above and rerun this script."
    }
}

function Test-ApiHealth {
    try {
        $health = Invoke-RestMethod -Uri 'http://127.0.0.1:8000/api/health' -TimeoutSec 3
        return ($health.status -eq 'ok' -and $health.database -eq $true)
    } catch {
        return $false
    }
}

if (-not (Test-Path (Join-Path $ProjectRoot 'scripts\setup_wsl.sh')) -or
    -not (Test-Path (Join-Path $ProjectRoot 'scripts\setup_database.sh')) -or
    -not (Test-Path (Join-Path $ProjectRoot 'flutter_app\pubspec.yaml'))) {
    throw 'This folder is missing project setup files. Extract the complete project ZIP, then run setup_and_run.cmd from the extracted project root.'
}
if (-not (Test-Path $WslExe)) { throw 'Windows Subsystem for Linux (wsl.exe) is not available. Enable WSL, restart, and rerun this script.' }

Ensure-WslDistro
if ($CheckOnly) {
    Write-Step 'Checking Windows tools'
    $flutter = Get-FlutterExecutable
    if (-not $flutter) { throw 'Flutter is not installed. Rerun without -CheckOnly to install Flutter stable.' }
    Write-Host "Flutter: $flutter"
    if (-not $Web -and -not (Test-VsCppToolchain)) { throw 'Visual Studio C++ tools are missing. Rerun without -CheckOnly to install them.' }
    $rosCheck = 'test -f /opt/ros/jazzy/setup.bash && command -v colcon >/dev/null && command -v psql >/dev/null'
    Invoke-WslBash $rosCheck
    Write-Host 'WSL ROS 2 / build / PostgreSQL prerequisites are present.' -ForegroundColor Green
    exit 0
}

if (-not (Get-Command flutter.bat -ErrorAction SilentlyContinue) -and -not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Install-FlutterStable
}
Ensure-Git
$FlutterExe = Get-FlutterExecutable
if (-not $FlutterExe) { throw 'Flutter was not found after installation. Reopen the terminal and rerun setup_and_run.cmd.' }

Write-Step "Preparing WSL dependencies in $Distro"
$wslRepoOutput = & $WslExe -d $Distro --exec wslpath -a $ProjectRoot 2>&1
if ($LASTEXITCODE -ne 0) { throw "WSL could not access the extracted project folder: $wslRepoOutput" }
$WslRepo = ($wslRepoOutput | Out-String).Trim()
$repoLiteral = ConvertTo-BashLiteral $WslRepo
$setupCommand = @'
set -euo pipefail
REPO=__REPO__
WORKSPACE="$HOME/surveillance_ws"

if [[ ! -f /opt/ros/jazzy/setup.bash ]]; then
  bash "$REPO/scripts/install_ros_jazzy.sh"
fi

expected="$(readlink -f "$REPO/ros_ws")"
actual="$(readlink -f "$WORKSPACE" 2>/dev/null || true)"
need_ros_setup=0
if [[ "$actual" != "$expected" || ! -f "$WORKSPACE/install/setup.bash" || ! -x "$WORKSPACE/.venv_yolo/bin/python" ]]; then
  need_ros_setup=1
fi
if [[ $need_ros_setup -eq 0 ]]; then
  set +u
  source /opt/ros/jazzy/setup.bash
  source "$WORKSPACE/install/setup.bash"
  set -u
  if ! ros2 pkg prefix custom_navigation >/dev/null 2>&1 || \
     ! ros2 pkg prefix surveillance_control >/dev/null 2>&1 || \
     ! "$WORKSPACE/.venv_yolo/bin/python" -c 'import cv_bridge, cv2, rclpy, torch, torchvision, ultralytics' >/dev/null 2>&1; then
    need_ros_setup=1
  fi
fi
if [[ $need_ros_setup -eq 1 ]]; then
  replace_args=()
  if [[ -e "$WORKSPACE" && "$actual" != "$expected" ]]; then replace_args+=(--replace-workspace); fi
  bash "$REPO/scripts/setup_wsl.sh" --apt "${replace_args[@]}"
else
  echo "ROS workspace, packages, and YOLO environment are ready."
fi

DB_CONFIG="$HOME/.config/surveillance/db.env"
if ! command -v psql >/dev/null 2>&1 || \
   ! command -v pg_isready >/dev/null 2>&1 || \
   [[ ! -x "$REPO/.venv_backend/bin/uvicorn" ]] || \
   [[ ! -f "$DB_CONFIG" ]]; then
  bash "$REPO/scripts/setup_database.sh" --apt
else
  set -a
  # shellcheck disable=SC1090
  source "$DB_CONFIG"
  set +a
  if ! pg_isready -q -h 127.0.0.1 -p 5432; then sudo service postgresql start; fi
  SURVEILLANCE_DB_URL="${SURVEILLANCE_DB_URL:-}" "$REPO/.venv_backend/bin/python" "$REPO/setup_local_db.py"
  echo "PostgreSQL and the analytics API environment are ready."
fi
'@
$setupCommand = $setupCommand.Replace('__REPO__', $repoLiteral)
Invoke-WslBash $setupCommand

Write-Step 'Resolving Flutter packages'
Push-Location (Join-Path $ProjectRoot 'flutter_app')
try {
    & $FlutterExe pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed with exit code $LASTEXITCODE." }
} finally {
    Pop-Location
}

if ($CheckOnly) { exit 0 }
if ($NoLaunch) {
    Write-Host "`nSetup is complete. Run .\setup_and_run.cmd to start the services and app." -ForegroundColor Green
    if (-not $Web -and -not (Test-VsCppToolchain)) {
        Write-Host 'Note: Visual Studio C++ tools are missing. The native Windows app run will install them when you launch without -NoLaunch.' -ForegroundColor Yellow
    }
    exit 0
}

if (-not $Web) { Ensure-WindowsBuildTools }

if (-not (Test-ApiHealth)) {
    Write-Step 'Starting the Analytics API in a separate terminal'
    $apiBash = 'cd ' + $repoLiteral + ' && bash scripts/run_api.sh'
    $apiPowerShell = '& wsl.exe -d ' + (ConvertTo-PowerShellLiteral $Distro) + ' --exec bash -lc ' + (ConvertTo-PowerShellLiteral $apiBash)
    $apiEncoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($apiPowerShell))
    $null = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoExit', '-EncodedCommand', $apiEncoded) -WindowStyle Normal
    $apiReady = $false
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        Start-Sleep -Seconds 2
        if (Test-ApiHealth) { $apiReady = $true; break }
    }
    if (-not $apiReady) { throw 'The API did not become healthy at http://127.0.0.1:8000/api/health. Check the API terminal for errors.' }
} else {
    Write-Host 'Analytics API and PostgreSQL are already healthy.' -ForegroundColor Green
}

if ($Web) {
    Write-Host "`nThe Web dashboard is monitor-only. Start Gazebo and ROS processes from the Windows app or WSL first." -ForegroundColor Yellow
    $runArgs = @('run', '-d', 'chrome', '--dart-define=ROSBRIDGE_URL=ws://127.0.0.1:9090', '--dart-define=API_BASE=http://127.0.0.1:8000/api', '--dart-define=AI_BASE=http://127.0.0.1:5050')
} else {
    $runArgs = @('run', '-d', 'windows', "--dart-define=WSL_DISTRO=$Distro", '--dart-define=API_BASE=http://127.0.0.1:8000/api', '--dart-define=ROSBRIDGE_URL=ws://127.0.0.1:9090', '--dart-define=AI_BASE=http://127.0.0.1:5050')
    Write-Host "`nThe control centre is starting. In Launcher, choose a mode and start Gazebo, AMCL, Navigation, then YOLO." -ForegroundColor Green
}
Push-Location (Join-Path $ProjectRoot 'flutter_app')
try {
    & $FlutterExe @runArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter run failed with exit code $LASTEXITCODE." }
} finally {
    Pop-Location
}
