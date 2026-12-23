# Starts the control server and the tunnel on a Windows runner; leaves the address in url.txt.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $env:RUNNER_TEMP 'desk'
New-Item -ItemType Directory -Force $work | Out-Null
python -m pip install --quiet --disable-pip-version-check pillow uiautomation
$server = Start-Process python -ArgumentList '-X', 'utf8', "$PWD\desk\server.py" -PassThru -WindowStyle Hidden `
  -RedirectStandardOutput "$work\server.out" -RedirectStandardError "$work\server.err"
Remove-Item Env:LAB_TOKEN
Invoke-WebRequest 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -OutFile "$work\cloudflared.exe"
foreach ($try in 1..6) {
  $log = "$work\tunnel-$try.log"
  $tunnel = Start-Process "$work\cloudflared.exe" -ArgumentList 'tunnel', '--no-autoupdate', '--protocol', 'http2', '--url', 'http://127.0.0.1:8765' `
    -PassThru -WindowStyle Hidden -RedirectStandardError $log -RedirectStandardOutput "$work\tunnel.out"
  foreach ($second in 1..40) {
    Start-Sleep 1
    $found = Select-String -Path $log -Pattern 'https://[a-z0-9-]+\.trycloudflare\.com' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { break }
  }
  if ($found) { break }
  Stop-Process -Id $tunnel.Id -Force -ErrorAction SilentlyContinue
  Start-Sleep (5 * $try)
}
if (-not $found) { Get-Content $log -Tail 20; throw 'no tunnel' }
if ($server.HasExited) { Get-Content "$work\server.err" -Tail 20; throw 'server ended' }
$found.Matches[0].Value | Set-Content url.txt
Write-Host 'desk is up'
