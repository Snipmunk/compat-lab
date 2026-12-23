# Starts the control server and the tunnel on a Windows runner; leaves the address in url.txt.
# Both are created through WMI: a runner step takes every process it started down with it.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $env:RUNNER_TEMP 'desk'
New-Item -ItemType Directory -Force $work | Out-Null
$python = (Get-Command python).Source
& $python -m pip install --quiet --disable-pip-version-check pillow uiautomation
Invoke-WebRequest 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -OutFile "$work\cloudflared.exe"

function Start-Detached($command, $environment) {
  $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0; EnvironmentVariables = [string[]]$environment }
  $made = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $command; CurrentDirectory = "$PWD"; ProcessStartupInformation = $startup }
  if ($made.ReturnValue -ne 0) { throw "process not created: $($made.ReturnValue)" }
  $made.ProcessId
}
$all = Get-ChildItem Env: | Where-Object { $_.Name -notmatch '^(ACTIONS_|GITHUB_TOKEN)' } | ForEach-Object { "$($_.Name)=$($_.Value)" }
$server = Start-Detached "cmd.exe /d /c `"`"$python`" -X utf8 `"$PWD\desk\server.py`" > `"$work\server.log`" 2>&1`"" $all
Remove-Item Env:LAB_TOKEN
$bare = $all | Where-Object { $_ -notmatch '^LAB_TOKEN=' }

$address = $null
foreach ($try in 1..12) {
  $log = "$work\tunnel-$try.log"
  $tunnel = Start-Detached "`"$work\cloudflared.exe`" tunnel --no-autoupdate --protocol http2 --logfile `"$log`" --url http://127.0.0.1:8765" $bare
  $found = $null
  foreach ($second in 1..40) {
    Start-Sleep 1
    $found = Select-String -Path $log -Pattern 'https://[a-z0-9-]+\.trycloudflare\.com' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { break }
  }
  if ($found) {
    $candidate = $found.Matches[0].Value
    # Every quick tunnel sits on the same two Cloudflare addresses, so no resolver is asked: they remember "no such name"
    # for minutes. 401 = our own server answered through the public address, 530 = no DNS record (yet).
    $name = $candidate -replace '^https://', ''
    foreach ($round in 1..15) {   # some tunnels never get their DNS record: after a minute only another tunnel helps
      Start-Sleep 4
      foreach ($edge in '104.16.230.132', '104.16.231.132') {
        $code = curl.exe -s -o NUL -m 10 -w '%{http_code}' --resolve "${name}:443:$edge" "$candidate/ping"
        if ($code -ne '000') { break }
      }
      if ($code -eq '401') { $address = $candidate; break }
    }
  }
  if ($address) { break }
  Write-Host "tunnel attempt $try failed (last code $code)"
  Stop-Process -Id $tunnel -Force -ErrorAction SilentlyContinue
  Start-Sleep ([Math]::Min(3 * $try, 15))
}
if (-not $address) {
  Get-Content "$work\server.log" -Tail 15 -ErrorAction SilentlyContinue
  (Get-Content $log -Tail 15 -ErrorAction SilentlyContinue) -replace 'https://[a-z0-9-]+\.trycloudflare\.com', '(address)'
  throw 'no working tunnel'
}
$address | Set-Content url.txt
Write-Host "desk is up, tunnel attempt $try"
