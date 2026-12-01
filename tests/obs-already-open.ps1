# Manual test: OBS already open on the user's own profile.
#  - virtual camera on  -> Start refuses and changes nothing
#  - normal             -> Start borrows OBS, 2nd Start is harmless, Stop gives it back (still open)
$root = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $root 'scripts'
. "$scripts\lib.ps1"
$ErrorActionPreference = 'Continue'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
function Run($name, [string[]]$extra) { $o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\$name" -Quiet @extra; "  [$name exit $LASTEXITCODE] $(($o | Out-String).Trim() -replace "`r?`n", ' / ')" }
if (Test-ObsRunning) { 'close OBS first'; exit 1 }
$before = Get-ObsDefaults
"user default profile: $($before.Profile) / $($before.SceneCollection)"
Start-Process -FilePath $Cfg.obsExe -WorkingDirectory (Split-Path $Cfg.obsExe) -ArgumentList '--minimize-to-tray' | Out-Null
$ok = $false; for ($i = 0; $i -lt 30 -and -not $ok; $i++) { Start-Sleep 1; try { [void](Invoke-Obs 'GetRecordStatus'); $ok = $true } catch { } }
"OBS opened normally, control channel up: $ok, profile: $((Invoke-Obs 'GetProfileList').currentProfileName)"

'TEST A: virtual camera on'
[void](Invoke-Obs 'StartVirtualCam'); Start-Sleep 2
Run 'start-call.ps1'
"  profile still: $((Invoke-Obs 'GetProfileList').currentProfileName), recording: $((Invoke-Obs 'GetRecordStatus').outputActive), state file: $(Test-Path $StateFile)"
[void](Invoke-Obs 'StopVirtualCam'); Start-Sleep 2

'TEST B: borrow and give back'
Run 'start-call.ps1'
"  profile during call: $((Invoke-Obs 'GetProfileList').currentProfileName), recording: $((Invoke-Obs 'GetRecordStatus').outputActive)"
Run 'start-call.ps1'
Add-Type -AssemblyName System.Speech
(New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak('Second test. The client wants the logo in blue and the launch on Friday.')
Run 'stop-call.ps1'
"  OBS still open: $(Test-ObsRunning); profile now: $((Invoke-Obs 'GetProfileList').currentProfileName); collection now: $((Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName); state file: $(Test-Path $StateFile)"
[void](Close-Obs)
$after = Get-ObsDefaults
"after closing OBS, default profile: $($after.Profile) / $($after.SceneCollection)  (same as before: $($after.Profile -eq $before.Profile -and $after.SceneCollection -eq $before.SceneCollection))"
