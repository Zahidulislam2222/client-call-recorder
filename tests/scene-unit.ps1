# Unit checks for the speaker list and the scene file (no OBS, no sound). Close OBS first:
# it rewrites the Call Recorder scene file and puts the real one back at the end.
$root = Split-Path -Parent $PSScriptRoot
. "$root\scripts\lib.ps1"
$ErrorActionPreference = 'Stop'
if (Test-ObsRunning) { 'close OBS first'; exit 2 }
$file = Join-Path $ObsAppData "basic\scenes\$($Cfg.obsProfileFolder).json"
$fail = @()
function Check([string]$Name, [bool]$Ok) { "{0}  {1}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name; if (-not $Ok) { $script:fail += $Name } }
function Outputs { @((Get-Content $file -Raw | ConvertFrom-Json).sources | Where-Object id -eq 'wasapi_output_capture') }

$a = [pscustomobject]@{ Id = 'a'; Name = 'FxSound Speakers' }; $b = [pscustomobject]@{ Id = 'b'; Name = 'Speakers [Realtek]' }
Check 'skip list drops a matching name, case-insensitive' (@(Select-RecordedSpeakers @($a, $b) @('fxsound')).Count -eq 1)
Check 'one result still has a Count (PS 5.1 unrolling)' (@(Select-RecordedSpeakers @($b) @()).Count -eq 1)
Check 'empty or missing skip list keeps all' ((@(Select-RecordedSpeakers @($a, $b) $null).Count -eq 2) -and (@(Select-RecordedSpeakers @($a, $b) @('')).Count -eq 2))
Check 'brackets in a skip name are literal, not wildcards' (@(Select-RecordedSpeakers @($a, $b) @('[Realtek]')).Count -eq 1)
Check 'no speakers -> empty' (@(Select-RecordedSpeakers @() @('x')).Count -eq 0)

$real = @(Get-ActiveSpeakers)
Check "speakers can be listed ($($real.Count): $(($real | ForEach-Object Name) -join '; '))" ($real.Count -gt 0)

$saved = $Cfg.audio.skipSpeakersNamed
try {
  $r = Write-CallSceneCollection
  Check "real config records real speakers, no FxSound ($($r.Names -join '; '))" (-not $r.Fallback -and @(Outputs).Count -ge 1 -and -not @(Outputs | Where-Object { $_.name -like '*FxSound*' }).Count -and -not @(Outputs | Where-Object { $_.settings.device_id -eq 'default' }).Count)
  Check 'speaker sources go to tracks 1+3 only' (@(Outputs | Where-Object { $_.mixers -ne 5 }).Count -eq 0)
  Check 'mic source unchanged (default mic, tracks 1+2)' (@((Get-Content $file -Raw | ConvertFrom-Json).sources | Where-Object { $_.id -eq 'wasapi_input_capture' -and $_.mixers -eq 3 -and $_.settings.device_id -eq $Cfg.audio.micDevice }).Count -eq 1)

  $Cfg.audio.skipSpeakersNamed = @($real | ForEach-Object Name)
  $r = Write-CallSceneCollection
  Check 'every speaker skipped -> falls back to the Windows default and says so' ($r.Fallback -and @(Outputs).Count -eq 1 -and @(Outputs)[0].settings.device_id -eq 'default')
  $Cfg.audio.skipSpeakersNamed = $saved

  $Cfg.audio.computerSound = 'default'
  $r = Write-CallSceneCollection
  Check 'computerSound=default -> only the default speaker, no warning' (-not $r.Fallback -and @(Outputs).Count -eq 1 -and @(Outputs)[0].settings.device_id -eq 'default')
  $Cfg.audio.computerSound = 'allSpeekers'
  $pattern = "allSpeekers' is not allSpeakers"
  $before = @(Select-String -LiteralPath $LogFile -Pattern $pattern).Count
  $r = Write-CallSceneCollection
  $logged = @(Select-String -LiteralPath $LogFile -Pattern $pattern).Count -eq $before + 1   # a NEW line, not an old one
  Check 'a typo in computerSound is logged' $logged
} finally {
  $Cfg = Get-Content (Join-Path $RecorderRoot 'config.json') -Raw | ConvertFrom-Json
  $r = Write-CallSceneCollection
  "scene file restored with: $($r.Names -join '; ')"
}
if ($fail) { "FAILED: $($fail -join '; ')"; exit 1 }
'ALL PASS'
