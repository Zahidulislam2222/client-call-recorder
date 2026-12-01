# Manual test: Stop with nothing running; two Starts at the same moment; leftover state after a "crash".
$root = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $root 'scripts'
. "$scripts\lib.ps1"
$ErrorActionPreference = 'Continue'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (Test-ObsRunning) { 'close OBS first'; exit 1 }
$before = Get-ObsDefaults

'TEST C: Stop with nothing running'
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "  exit $LASTEXITCODE : $o"

'TEST D: two Start presses at the same moment'
$j = 1..2 | ForEach-Object { Start-Process $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$scripts\start-call.ps1`"", '-Quiet') -PassThru -WindowStyle Hidden }
$j | ForEach-Object { $_.WaitForExit(60000) | Out-Null }
"  OBS processes: $(@(Get-Process obs64 -ErrorAction SilentlyContinue).Count), recording: $((Invoke-Obs 'GetRecordStatus').outputActive), state launchedObs: $((Read-State).launchedObs), saved previous default: $((Read-State).previousDefaults.Profile)"
Start-Sleep 3
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "  stop exit $LASTEXITCODE : $(($o | Out-String).Trim())"
Start-Sleep 2
"  OBS running: $(Test-ObsRunning); state file: $(Test-Path $StateFile); default now: $((Get-ObsDefaults).Profile) (same as before: $((Get-ObsDefaults).Profile -eq $before.Profile))"

'TEST E: leftover state + OBS default stuck on the call profile (simulated crash)'
Save-State @{ launchedObs = $true; previousDefaults = $before; startedAt = (Get-Date).AddHours(-3).ToString('o') }
Set-ObsDefaults @{ Profile = $Cfg.obsProfileName; ProfileDir = $Cfg.obsProfileFolder; SceneCollection = $Cfg.obsProfileName; SceneCollectionFile = "$($Cfg.obsProfileFolder).json" }
"  simulated: default=$((Get-ObsDefaults).Profile), state file: $(Test-Path $StateFile)"
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "  stop exit $LASTEXITCODE : $(($o | Out-String).Trim())"
"  after Stop: default=$((Get-ObsDefaults).Profile) (restored: $((Get-ObsDefaults).Profile -eq $before.Profile)), state file: $(Test-Path $StateFile)"

'TEST F: a saved call folder that was never checked is picked up by the next Stop'
# its own small file (screen + 3 audio tracks), never a copy of a real call
Add-Type -AssemblyName Microsoft.VisualBasic
$orphan = Join-Path $RecordingsRoot '2000-01-01 0000 call'
if (Test-Path -LiteralPath $orphan) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($orphan, 'OnlyErrorDialogs', 'SendToRecycleBin') }
New-Item -ItemType Directory -Force $orphan | Out-Null
& (Get-ToolPath 'ffmpeg') -v error -y -f lavfi -i 'testsrc=size=320x180:rate=15:duration=6' -f lavfi -i 'sine=frequency=300:duration=6' `
  -f lavfi -i 'sine=frequency=500:duration=6' -f lavfi -i 'sine=frequency=700:duration=6' -map 0 -map 1 -map 2 -map 3 -c:v libx264 -c:a aac (Join-Path $orphan 'recording.mp4')
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "  stop exit $LASTEXITCODE : $(($o | Out-String).Trim() -replace "`r?`n", ' / ')"
for ($i = 0; $i -lt 60; $i++) { if (Select-String -LiteralPath (Join-Path $orphan 'processing-log.txt') -Pattern 'Summary:' -Quiet -ErrorAction SilentlyContinue) { break }; Start-Sleep 1 }
"  orphan folder now has CHECK.txt: $(Test-Path -LiteralPath (Join-Path $orphan 'CHECK.txt'))"
[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($orphan, 'OnlyErrorDialogs', 'SendToRecycleBin'); '  test folder moved to the Recycle Bin'

'TEST G: state left from an OLD OBS session must not be applied to the OBS the user reopened'
Start-Process -FilePath $Cfg.obsExe -WorkingDirectory (Split-Path $Cfg.obsExe) -ArgumentList '--minimize-to-tray' | Out-Null
$ok = $false; for ($i = 0; $i -lt 30 -and -not $ok; $i++) { Start-Sleep 1; try { [void](Invoke-Obs 'GetRecordStatus'); $ok = $true } catch { } }
Save-State @{ launchedObs = $true; obsPid = 4; previousDefaults = $before; startedAt = (Get-Date).AddHours(-1).ToString('o') }
[void](Invoke-Obs 'StartVirtualCam'); Start-Sleep 2
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\start-call.ps1" -Quiet; "  start exit $LASTEXITCODE : $(($o | Out-String).Trim() -replace "`r?`n", ' / ')"
"  profile still: $((Invoke-Obs 'GetProfileList').currentProfileName), recording: $((Invoke-Obs 'GetRecordStatus').outputActive), stale state removed: $(-not (Test-Path $StateFile))"
[void](Invoke-Obs 'StopVirtualCam'); Start-Sleep 2
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "  stop exit $LASTEXITCODE : $o ; user's OBS still open: $(Test-ObsRunning)"
[void](Close-Obs)
"  default after closing: $((Get-ObsDefaults).Profile) (same as before: $((Get-ObsDefaults).Profile -eq $before.Profile))"
