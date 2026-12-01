# Automated check of the balanced sound track, on made-up calls in the TEMP folder (never a real call).
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\balance-track.ps1      Exit code = number of failed checks.
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'scripts\lib.ps1')
$ErrorActionPreference = 'Continue'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$ffmpeg = Get-ToolPath 'ffmpeg'; $ffprobe = Get-ToolPath 'ffprobe'; $python = Get-ToolPath 'python'
$helper = Join-Path $PSScriptRoot 'make_test_call.py'
$process = Join-Path $root 'scripts\process-call.ps1'
$base = Join-Path ([IO.Path]::GetTempPath()) 'callrec-balance-test'
$titles = $Cfg.balance.trackTitles
$script:failed = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
  if (-not $Ok) { $script:failed++ }
  "  {0}  {1}{2}" -f $(if ($Ok) { 'ok  ' } else { 'FAIL' }), $Name, $(if ($Detail) { "  ($Detail)" })
}
function New-TestCall([string]$Name, [double]$MeDb, [double]$MeFloor, [double]$ClientDb) {
  $dir = Join-Path $base $Name
  if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
  $src = Join-Path $dir 'src'
  & $python $helper make --out-dir $src --me-db $MeDb --me-floor $MeFloor --client-db $ClientDb --seconds 20
  # same layout as OBS: video, then 3 stereo AAC tracks: mix, me, client
  & $ffmpeg -v error -y -f lavfi -i 'testsrc=size=320x180:rate=15:duration=20' -i (Join-Path $src 'mix.wav') -i (Join-Path $src 'me.wav') -i (Join-Path $src 'client.wav') `
    -map 0 -map 1 -map 2 -map 3 -c:v libx264 -c:a aac -ac 2 -ar 48000 (Join-Path $dir 'recording.mp4')
  Remove-Item -LiteralPath $src -Recurse -Force
  return $dir
}
function Get-Titles([string]$File) {
  $p = (& $ffprobe -v error -show_entries 'stream=codec_type:stream_tags=name,handler_name:stream_disposition=default' -of json $File) -join "`n" | ConvertFrom-Json
  return @($p.streams | Where-Object codec_type -eq 'audio' | ForEach-Object { [pscustomobject]@{ title = [string]$_.tags.name; handler = [string]$_.tags.handler_name; default = [int]$_.disposition.default } })
}
function Get-TrackHash([string]$File, [int]$Index) { return ((& $ffmpeg -v error -i $File -map "0:a:$Index" -c copy -f hash -hash sha256 -) -join '') }
function Measure-Balanced([string]$File) {
  $wav = Join-Path (Split-Path $File) 'measure.wav'
  & $ffmpeg -v error -y -i $File -map 0:a:0 -ac 1 $wav
  $m = (& $python $helper measure --wav $wav) | ConvertFrom-Json
  Remove-Item -LiteralPath $wav
  return $m
}
function Invoke-Process([string]$Dir, [string[]]$Extra = @()) {
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $process, '-CallFolder', $Dir, '-Quiet', '-SkipTranscript') + $Extra
  return (& $ps @a | Out-String)
}

'TEST 1: quiet microphone (-42 dB over -58 dB hiss), loud client (-16 dB)'
$d = New-TestCall 'quiet-me' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$before = 0..2 | ForEach-Object { Get-TrackHash $f $_ }
$out = Invoke-Process $d
$tr = Get-Titles $f
Check '4 sound tracks' ($tr.Count -eq 4) "$($tr.Count)"
Check 'track 1 is the balanced one and plays by default' ($tr[0].title -eq $titles.balanced -and $tr[0].default -eq 1)
Check 'tracks 2-4 titled mix / me / client' (($tr[1].title -eq $titles.mixed) -and ($tr[2].title -eq $titles.me) -and ($tr[3].title -eq $titles.client))
Check 'players see the same names (handler_name)' ($tr[0].handler -eq $titles.balanced -and $tr[2].handler -eq $titles.me)
Check 'only track 1 is default' (@($tr | Where-Object { $_.default -eq 1 }).Count -eq 1)
$after = 1..3 | ForEach-Object { Get-TrackHash $f $_ }
Check 'original 3 tracks copied bit-for-bit' (($before -join '|') -eq ($after -join '|'))
$m = Measure-Balanced $f
Check 'you and the client within 3 dB in the balanced track' ([math]::Abs($m.me_db - $m.client_db) -le 3) "me $($m.me_db) dB, client $($m.client_db) dB"
$chk = Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw
Check 'CHECK says your voice is QUIET' ($chk -match 'Your voice \(microphone\):\s+QUIET')
Check 'CHECK says how to raise Microphone Boost' ($chk -match 'Microphone Boost')
Check 'CHECK says balanced sound done' ($chk -match 'Balanced sound:\s+done - you \+2\d\.\d dB')
Check 'no temp file left' (-not (Test-Path -Path (Join-Path $d '_work\*.mp4')))
$size1 = (Get-Item -LiteralPath $f).Length

'TEST 2: processing the same folder again does not stack a second balanced track'
$out = Invoke-Process $d
$tr = Get-Titles $f
Check 'still 4 sound tracks' ($tr.Count -eq 4) "$($tr.Count)"
$after2 = 1..3 | ForEach-Object { Get-TrackHash $f $_ }
Check 'original 3 tracks still bit-for-bit' (($before -join '|') -eq ($after2 -join '|'))
$chk2 = Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw
$g1 = [string](($chk -split "`n") | Select-String 'Balanced sound' | Select-Object -First 1); $g2 = [string](($chk2 -split "`n") | Select-String 'Balanced sound' | Select-Object -First 1)
Check 'same gains read from the shifted tracks' ($g1 -eq $g2 -and $g1 -match 'done') "$g2".Trim()
Check 'file size about the same' ([math]::Abs((Get-Item -LiteralPath $f).Length - $size1) -lt 50000)

'TEST 3: -KeepOriginal writes a separate fixed copy and leaves recording.mp4 alone'
$d = New-TestCall 'keep-original' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$h0 = (Get-FileHash -LiteralPath $f).Hash
$out = Invoke-Process $d @('-KeepOriginal')
$copy = Join-Path $d $Cfg.balance.fixedCopyName
Check 'recording.mp4 unchanged' ((Get-FileHash -LiteralPath $f).Hash -eq $h0)
Check 'fixed copy exists with 4 sound tracks' ((Test-Path -LiteralPath $copy) -and (Get-Titles $copy).Count -eq 4)
Check 'CHECK names the copy' ((Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw) -match [regex]::Escape($Cfg.balance.fixedCopyName))

'TEST 4: if the file cannot be replaced (open in a player), the original stays as it was'
$d = New-TestCall 'locked' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$h0 = (Get-FileHash -LiteralPath $f).Hash
$lock = [IO.File]::Open($f, 'Open', 'Read', 'Read')   # like a video player: others may read, nobody may replace
try { $out = Invoke-Process $d } finally { $lock.Dispose() }
Check 'recording.mp4 unchanged' ((Get-FileHash -LiteralPath $f).Hash -eq $h0)
Check 'CHECK says balanced sound FAILED' ((Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw) -match 'Balanced sound:\s+FAILED')
Check 'no temp file left' (-not (Test-Path -Path (Join-Path $d '_work\*.mp4')))

'TEST 5: an even call is not flagged'
$d = New-TestCall 'even' -22 -65 -18
$out = Invoke-Process $d
$chk = Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw
Check 'both voices PASS' (($chk -match 'Your voice \(microphone\):\s+PASS') -and ($chk -match 'Client voice \(computer\):\s+PASS'))
Check 'no QUIET advice' ($chk -notmatch 'Microphone Boost')

'TEST 6: an unexpected track layout is never rewritten (review finding: a guessed layout dropped the client track)'
$d = New-TestCall 'retitled' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$null = Invoke-Process $d
# rename the balanced track, as an edit of trackTitles in config.json would make old files look
$r = Join-Path $d 'retitled.mp4'
& $ffmpeg -v error -y -i $f -map 0 -c copy -metadata:s:a:0 'title=Both voices' -metadata:s:a:0 'handler_name=Both voices' $r
Move-Item -LiteralPath $r -Destination $f -Force
$h0 = (Get-FileHash -LiteralPath $f).Hash
$null = Invoke-Process $d
$chk = Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw
Check 'file left exactly as it was' ((Get-FileHash -LiteralPath $f).Hash -eq $h0)
Check 'CHECK says NOT DONE' ($chk -match 'Balanced sound:\s+NOT DONE')
$d = New-TestCall 'five-tracks' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$r = Join-Path $d 'five.mp4'
& $ffmpeg -v error -y -i $f -map 0:v -map 0:a -map 0:a:1 -map 0:a:2 -c copy $r
Move-Item -LiteralPath $r -Destination $f -Force
$h0 = (Get-FileHash -LiteralPath $f).Hash
$null = Invoke-Process $d
Check '5 sound tracks: file left exactly as it was' ((Get-FileHash -LiteralPath $f).Hash -eq $h0)
Check 'no temp or backup file left anywhere' (@(Get-ChildItem -LiteralPath $base -Recurse -Filter '*.mp4' | Where-Object { $_.Name -ne 'recording.mp4' -and $_.Name -ne $Cfg.balance.fixedCopyName }).Count -eq 0)

Check '5 sound tracks: CHECK warns the voice lines may be wrong' ((Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw) -match 'may be wrong')

'TEST 7: -KeepOriginal never keeps a fixed copy that failed its checks (review finding)'
$d = New-TestCall 'keep-fail' -42 -58 -16
$f = Join-Path $d 'recording.mp4'
$h0 = (Get-FileHash -LiteralPath $f).Hash
# A copy of the recorder in TEMP with the length check forced to fail (as a damaged or cut-short new file would);
# the real config.json is never touched, so a real call ending meanwhile is not affected.
$copy = Join-Path $base 'recorder-copy'
New-Item -ItemType Directory -Force $copy | Out-Null
foreach ($item in 'scripts', 'prompts', 'messages.psd1') { Copy-Item -LiteralPath (Join-Path $root $item) -Destination $copy -Recurse }
$cfgText = [IO.File]::ReadAllText((Join-Path $root 'config.json'))
[IO.File]::WriteAllText((Join-Path $copy 'config.json'), ($cfgText -replace '"durationToleranceSeconds": [0-9.]+', '"durationToleranceSeconds": -1'), (New-Object System.Text.UTF8Encoding $false))
$null = & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $copy 'scripts\process-call.ps1') -CallFolder $d -Quiet -SkipTranscript -KeepOriginal
Check 'real config.json untouched' ([IO.File]::ReadAllText((Join-Path $root 'config.json')) -eq $cfgText)
Check 'no fixed copy kept' (-not (Test-Path -LiteralPath (Join-Path $d $Cfg.balance.fixedCopyName)))
Check 'recording.mp4 unchanged' ((Get-FileHash -LiteralPath $f).Hash -eq $h0)
Check 'CHECK says FAILED' ((Get-Content -LiteralPath (Join-Path $d 'CHECK.txt') -Raw) -match 'Balanced sound:\s+FAILED')
Check 'no temp file left' (-not (Test-Path -Path (Join-Path $d '_work\*.mp4')))

Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
"`n$script:failed check(s) failed"
exit $script:failed
