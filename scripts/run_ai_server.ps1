# Start the AI Commander on Windows (port 5050), so /ai/listen can use the PC microphone.
#
#   powershell -ExecutionPolicy Bypass -File scripts\run_ai_server.ps1
#
# Put your Groq key in the GROQ_API_KEY user environment variable first
# (Settings > System > About > Advanced system settings > Environment Variables),
# or for this window only:  $env:GROQ_API_KEY = "gsk_..."
# Without a key, typed requests still work through keyword matching.
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
Set-Location $repo
$venv = Join-Path $repo ".venv_ai"
if (-not (Test-Path (Join-Path $venv "Scripts\python.exe"))) {
    py -3 -m venv $venv
}
$python = Join-Path $venv "Scripts\python.exe"
& $python -m pip install --upgrade pip -q
& $python -m pip install -q -r ai_backend\requirements.txt
try {
    & $python -m pip install -q sounddevice numpy
} catch {
    Write-Warning "Microphone packages failed to install; typed requests still work."
}
if (-not $env:GROQ_API_KEY) {
    Write-Warning "GROQ_API_KEY is not set: voice input is off and typed requests use keyword matching."
}
& $python -m uvicorn ai_backend.ai_server:app --host 127.0.0.1 --port 5050
