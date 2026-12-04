# One-time (re-runnable) setup: OBS "Call Recorder" profile + scene, OBS control channel, desktop buttons.
# Never touches the user's other OBS profiles. Run again after changing config.json or the monitor.
. "$PSScriptRoot\lib.ps1"

if (Test-ObsRunning) { throw 'Close OBS first, then run setup again.' }
if (-not (Test-Path $Cfg.obsExe)) { throw "OBS not found at $($Cfg.obsExe)" }
foreach ($t in 'ffmpeg', 'ffprobe', 'python') { if (-not (Get-ToolPath $t)) { throw "$t is not on PATH" } }

New-Item -ItemType Directory -Force $RecordingsRoot, $IncomingDir, (Join-Path $RecorderRoot 'backup'), (Join-Path $RecorderRoot 'models') | Out-Null

# ---- the user's own OBS default profile, kept as the fallback for "put OBS back" ----
$current = Get-ObsDefaults
if (-not (Test-IsOurs $current)) { Write-TextFile $SetupDefaultsFile ($current | ConvertTo-Json) }
elseif (-not (Test-Path $SetupDefaultsFile)) { Write-Warning 'OBS currently defaults to the Call Recorder profile; open OBS once on your own profile and run setup again.' }

# ---- screen size (real pixels, not Windows-scaled) and monitor id ----
Add-Type -Name Dpi -Namespace CallRec -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][CallRec.Dpi]::SetProcessDPIAware()
Add-Type -AssemblyName System.Windows.Forms
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$monitorId = [CallRecWin]::PrimaryMonitorId()
if (-not $monitorId) { throw 'Could not find the primary monitor id.' }
$outW = [Math]::Min($screen.Width, [int]$Cfg.video.maxWidth)
$outH = [int]([Math]::Round($screen.Height * $outW / $screen.Width / 2) * 2)

# ---- OBS profile ----
$profDir = Join-Path $ObsAppData "basic\profiles\$($Cfg.obsProfileFolder)"
New-Item -ItemType Directory -Force $profDir | Out-Null
$recPath = $IncomingDir.Replace('\', '\\')   # OBS ini files escape backslashes
$ini = @"
[General]
Name=$($Cfg.obsProfileName)

[Output]
Mode=Advanced
FilenameFormatting=Call %CCYY-%MM-%DD %hh-%mm-%ss

[AdvOut]
RecType=Standard
RecFilePath=$recPath
RecFormat2=hybrid_mp4
RecEncoder=$($Cfg.video.encoder)
RecTracks=7
RecAudioEncoder=ffmpeg_aac
Track1Bitrate=$($Cfg.audio.mixedKbps)
Track2Bitrate=$($Cfg.audio.trackKbps)
Track3Bitrate=$($Cfg.audio.trackKbps)
Track1Name=Mixed
Track2Name=Me (microphone)
Track3Name=Client (computer sound)

[Video]
BaseCX=$($screen.Width)
BaseCY=$($screen.Height)
OutputCX=$outW
OutputCY=$outH
FPSType=1
FPSInt=$($Cfg.video.fps)
ScaleType=bicubic
ColorFormat=NV12

[Audio]
SampleRate=48000
ChannelSetup=Stereo
"@
Write-TextFile (Join-Path $profDir 'basic.ini') $ini
# Encoder settings differ per encoder (x264 presets are not AMF presets), so they come from config as-is.
if (-not $Cfg.video.encoderSettings) { throw 'config.json video.encoderSettings is missing; it must match video.encoder (x264 and AMF use different presets).' }
$encSettings = @{}
foreach ($p in $Cfg.video.encoderSettings.PSObject.Properties) { $encSettings[$p.Name] = $p.Value }
$encSettings.bitrate = [int]$Cfg.video.bitrateKbps
Write-TextFile (Join-Path $profDir 'recordEncoder.json') ($encSettings | ConvertTo-Json -Compress)
Write-TextFile (Join-Path $profDir 'service.json') (@{ type = 'rtmp_custom'; settings = @{ server = ''; key = '' } } | ConvertTo-Json -Compress)

# ---- OBS scene collection (Start rewrites it each time, so new speakers are picked up) ----
$recordedSpeakers = (Write-CallSceneCollection).Names

# ---- OBS control channel (password-protected; OBS only runs during calls) ----
$wsPath = Join-Path $ObsAppData 'plugin_config\obs-websocket\config.json'
$backup = Join-Path $RecorderRoot 'backup\obs-websocket-config.before-setup.json'
if ((Test-Path $wsPath) -and -not (Test-Path $backup)) { Copy-Item $wsPath $backup }
if (Test-Path $wsPath) { $ws = Get-Content $wsPath -Raw | ConvertFrom-Json }
else {   # fresh OBS install: OBS creates this file on first run, so write the same shape
  New-Item -ItemType Directory -Force (Split-Path $wsPath) | Out-Null
  $ws = [pscustomobject]@{ alerts_enabled = $false; auth_required = $true; first_load = $false; server_enabled = $false; server_password = ''; server_port = 4455 }
}
if (-not $ws.server_password) {   # keep any existing password (other tools such as a Stream Deck may use it)
  $chars = [char[]]'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $b = New-Object byte[] 24; $rng.GetBytes($b)
  $ws.server_password = -join ($b | ForEach-Object { $chars[$_ % $chars.Length] })
}
if ($ws.server_password.Length -lt 16) { Write-Warning 'The OBS control-channel password is shorter than 16 characters; consider generating a new one in OBS (Tools > WebSocket Server Settings).' }
$ws.server_enabled = $true
$ws.auth_required = $true
Write-TextFile $wsPath ($ws | ConvertTo-Json)

# ---- private credentials file (never printed, git-ignored) ----
$credFile = Join-Path $RecorderRoot 'CREDENTIALS.md'
$history = ''
if (Test-Path $credFile) {
  $old = Get-Content $credFile -Raw -Encoding UTF8
  if ($old -match '(?ms)^## Previous values\r?\n(.*)$') { $history = $Matches[1].TrimEnd() }
  if ($old -match '(?m)^\| Password \| (.+?) \|\s*$' -and $Matches[1] -ne $ws.server_password) {
    $history = ($history + "`n| Password (replaced $(Get-Date -Format yyyy-MM-dd), no longer valid) | $($Matches[1]) |").Trim()
  }
}
if (-not $history) { $history = '| Key | Value |' + "`n" + '|---|---|' }
$warn = ' ' + [char]0x26A0 + [char]0xFE0F   # built from code points: PowerShell 5.1 reads this BOM-less script as ANSI
$cred = @"
#$warn NEVER commit this file. It is in .gitignore.
# Last updated: $(Get-Date -Format yyyy-MM-dd)

## OBS control channel (obs-websocket)
| Key | Value |
|---|---|
| Where it is stored | $wsPath |
| Address | ws://127.0.0.1:$($ws.server_port) (OBS listens on all interfaces while OBS is open) |
| Password | $($ws.server_password) |
| Rotation | OBS > Tools > WebSocket Server Settings > Generate Password; the recorder reads it from OBS each time |
| Previous setting backup | $backup |

## Previous values
$history
"@
Write-TextFile $credFile $cred

# ---- desktop buttons ----
$desktop = [Environment]::GetFolderPath('Desktop')
$shell = New-Object -ComObject WScript.Shell
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
foreach ($kind in 'start', 'stop') {
  $sc = $Cfg.desktopShortcuts.$kind
  $lnk = $shell.CreateShortcut((Join-Path $desktop "$($sc.name).lnk"))
  $lnk.TargetPath = $ps
  $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSScriptRoot\$kind-call.ps1`""
  $lnk.WorkingDirectory = $PSScriptRoot
  $lnk.WindowStyle = 7
  $lnk.Hotkey = $sc.hotkey
  $lnk.IconLocation = if ($kind -eq 'start') { "$($Cfg.obsExe),0" } else { "$env:SystemRoot\System32\imageres.dll,100" }
  $lnk.Description = "Call Recorder: $kind recording"
  $lnk.Save()
}

Write-Log "setup done: monitor $monitorId, screen $($screen.Width)x$($screen.Height) -> $outW x $outH"
"Setup complete."
"  OBS profile     : $($Cfg.obsProfileName)  ($profDir)"
"  Screen          : $($screen.Width)x$($screen.Height) recorded at ${outW}x$outH, $($Cfg.video.fps) fps"
"  Monitor id      : $monitorId"
"  Computer sound  : $($recordedSpeakers -join ', ')"
"  Recordings      : $($RecordingsRoot)"
"  Desktop buttons : $($Cfg.desktopShortcuts.start.name) ($($Cfg.desktopShortcuts.start.hotkey)), $($Cfg.desktopShortcuts.stop.name) ($($Cfg.desktopShortcuts.stop.hotkey))"
"  Control channel : enabled, password required (stored in CREDENTIALS.md)"
