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
Set-Content "$work\box.py" 'import hashlib, hmac, os
for purpose in ("desk", "sign"): print("lab" + hmac.new(os.environ["LAB_TOKEN"].encode(), (purpose + ":" + os.environ["DESK_NAME"]).encode(), hashlib.sha256).hexdigest()[:40])'
$box = & $python "$work\box.py"   # where it leaves new addresses, see tunnel.py
Remove-Item Env:LAB_TOKEN
$bare = @($all | Where-Object { $_ -notmatch '^LAB_TOKEN=' }) + "DESK_BOX=$($box[0])" + "DESK_SIGN=$($box[1])"

Start-Detached "cmd.exe /d /c `"`"$python`" -X utf8 `"$PWD\desk\tunnel.py`" `"$work`" > `"$work\tunnel.log`" 2>&1`"" $bare | Out-Null
$first = 0
foreach ($second in 1..420) {
  Start-Sleep 1
  $ways = @(Select-String -Path "$work\urls.json" -Pattern 'https://[a-z0-9.-]+' -AllMatches -ErrorAction SilentlyContinue | ForEach-Object { $_.Matches.Value })
  if (-not $ways.Count) { continue }
  if (-not $first) { $first = $second }
  if ($ways -match 'srv\.us' -or $second - $first -ge 20) { break }   # that address stays, the others change
}
if (-not $ways.Count) {
  Get-Content "$work\server.log" -Tail 15 -ErrorAction SilentlyContinue
  Get-Content "$work\tunnel.log" -Tail 25 -ErrorAction SilentlyContinue
  throw 'no working tunnel'
}
$ways | Set-Content url.txt
Write-Host "desk is up, $($ways.Count) tunnels after $second s"
