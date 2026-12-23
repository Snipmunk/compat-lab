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
$ssh = (Get-Command ssh.exe -ErrorAction SilentlyContinue).Source
if (-not $ssh) { $ssh = 'C:\Program Files\Git\usr\bin\ssh.exe' }
foreach ($try in 1..12) {
  $log = "$work\tunnel-$try.log"
  if ($try % 2) {
    $tunnel = Start-Detached "`"$work\cloudflared.exe`" tunnel --no-autoupdate --protocol http2 --logfile `"$log`" --url http://127.0.0.1:8765" $bare
    $pattern = 'https://[a-z0-9-]+\.trycloudflare\.com'
  } else {   # for hours at a time Cloudflare hands out tunnels without a name; this way needs no account either
    $options = "-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=known_hosts -o ServerAliveInterval=30 -o ExitOnForwardFailure=yes"
    $tunnel = Start-Detached "cmd.exe /d /c `"`"$ssh`" $options -R 80:127.0.0.1:8765 nokey@localhost.run > `"$log`" 2>&1 < NUL`"" $bare
    $pattern = 'https://[a-z0-9]+\.lhr\.life'
  }
  $found = $null
  foreach ($second in 1..30) {
    Start-Sleep 1
    $found = Select-String -Path $log -Pattern $pattern -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { break }
  }
  $code = 'no-tunnel'
  if ($found) {
    $candidate = $found.Matches[0].Value
    # 401 = our own server answered through the public address: the whole way works. Every Cloudflare quick tunnel sits on
    # the same two addresses, so no resolver is asked there: they remember "no such name" for minutes. 530 = no DNS record.
    $name = $candidate -replace '^https://', ''
    foreach ($round in 1..8) {   # a tunnel without a name does not get one later (measured: none in four minutes)
      Start-Sleep 3
      if ($name -like '*.lhr.life') { $code = curl.exe -s -o NUL -m 10 -w '%{http_code}' "$candidate/ping" }
      else {
        foreach ($edge in '104.16.230.132', '104.16.231.132') {
          $code = curl.exe -s -o NUL -m 10 -w '%{http_code}' --resolve "${name}:443:$edge" "$candidate/ping"
          if ($code -ne '000') { break }
        }
      }
      if ($code -eq '401') { $address = $candidate; break }
    }
  }
  if ($address) { break }
  Write-Host "tunnel attempt $try failed (last code $code)"
  try { taskkill.exe /T /F /PID $tunnel *> $null } catch { }
  Start-Sleep ([Math]::Min(2 * $try, 15))
}
if (-not $address) {
  Get-Content "$work\server.log" -Tail 15 -ErrorAction SilentlyContinue
  (Get-Content $log -Tail 15 -ErrorAction SilentlyContinue) -replace 'https://[a-z0-9-]+\.(trycloudflare\.com|lhr\.life)', '(address)'
  throw 'no working tunnel'
}
$address | Set-Content url.txt
Write-Host "desk is up, tunnel attempt $try"
