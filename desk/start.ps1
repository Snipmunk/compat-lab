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
foreach ($try in 1..6) {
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
    # Not too early: a question before the name exists makes the resolver remember "does not exist" for a while.
    Start-Sleep 20
    $name = $candidate -replace '^https://', ''
    foreach ($round in 1..8) {   # 401 from our own server through the public address: the whole way works
      $ip = $null; $code = 'no-address'
      foreach ($resolver in "https://1.1.1.1/dns-query?name=$name&type=A", "https://dns.google/resolve?name=$name&type=A") {
        try { $ip = (curl.exe -s -m 8 -H 'accept: application/dns-json' $resolver | ConvertFrom-Json).Answer | Where-Object type -EQ 1 | Select-Object -First 1 -ExpandProperty data } catch { }
        if ($ip) { break }
      }
      if ($ip) { $code = curl.exe -s -o NUL -m 10 -w '%{http_code}' --resolve "${name}:443:$ip" "$candidate/ping" }
      if ($code -eq '401') { $address = $candidate; break }
      Start-Sleep 8
    }
    # Connected, only the name is not known here yet: the operator's side asks again on its own.
    if (-not $address -and $code -eq 'no-address' -and (Select-String -Path $log -Pattern 'Registered tunnel connection' -Quiet)) {
      Write-Host 'tunnel is connected, its name does not resolve here yet'
      $address = $candidate
    }
  }
  if ($address) { break }
  Write-Host "tunnel attempt $try failed (last code $code)"
  Stop-Process -Id $tunnel -Force -ErrorAction SilentlyContinue
  Start-Sleep (5 * $try)
}
if (-not $address) {
  Get-Content "$work\server.log" -Tail 15 -ErrorAction SilentlyContinue
  (Get-Content $log -Tail 15 -ErrorAction SilentlyContinue) -replace 'https://[a-z0-9-]+\.trycloudflare\.com', '(address)'
  throw 'no working tunnel'
}
$address | Set-Content url.txt
Write-Host "desk is up, tunnel attempt $try"
