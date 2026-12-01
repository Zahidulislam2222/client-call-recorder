# After a call: check the recording (PASS/QUIET/FAIL), add a sound track with both voices at the same loudness,
# transcribe each side, ask Claude for a summary, report.
# Use -CallFolder for one folder, or -QueueFile (JSON list written by stop-call.ps1) for several, one after another.
# -KeepOriginal: write the balanced video as a separate file (balance.fixedCopyName) and leave recording.mp4 untouched.
# -SkipTranscript: tests only; no transcript and no summary.
param([string]$CallFolder, [string]$QueueFile, [switch]$Quiet, [switch]$KeepOriginal, [switch]$SkipTranscript)
. "$PSScriptRoot\lib.ps1"
$ErrorActionPreference = 'Continue'
try { $Host.UI.RawUI.WindowTitle = 'Call Recorder - processing' } catch { }
$ffmpeg = Get-ToolPath 'ffmpeg'; $ffprobe = Get-ToolPath 'ffprobe'; $python = Get-ToolPath 'python'
$Inv = [Globalization.CultureInfo]::InvariantCulture

function Get-MediaInfo([string]$Path) {
  # Duration, audio track titles and video stream count of an mp4.
  $p = (& $ffprobe -v error -show_entries 'format=duration:stream=codec_type:stream_tags=title,name,handler_name' -of json $Path) -join "`n" | ConvertFrom-Json
  $audio = @($p.streams | Where-Object codec_type -eq 'audio')
  # MP4 reads a track title back as "name" (ffmpeg writes it from "title"); players often show handler_name.
  return [pscustomobject]@{
    Duration = [double]$p.format.duration
    AudioTitles = @($audio | ForEach-Object { if (-not $_.tags) { '' } elseif ($_.tags.title) { [string]$_.tags.title } elseif ($_.tags.name) { [string]$_.tags.name } else { [string]$_.tags.handler_name } })
    VideoCount = @($p.streams | Where-Object codec_type -eq 'video').Count
  }
}

function Get-TrackLayout($Info) {
  # Only two layouts are known: OBS's 3 tracks (mix, me, client), or a processed file with the balanced track first.
  # Anything else is analysed the old way but never rewritten, so a track can never be dropped by guessing.
  $n = $Info.AudioTitles.Count
  if ($n -eq 3) { return [pscustomobject]@{ Offset = 0; Known = $true } }
  if ($n -eq 4 -and $Info.AudioTitles[0] -eq $Cfg.balance.trackTitles.balanced) { return [pscustomobject]@{ Offset = 1; Known = $true } }
  return [pscustomobject]@{ Offset = 0; Known = $false }
}

function Get-SideFilter([double]$GainDb) {
  # Filters for one side: noise reduction only when the side is turned up a lot (boosting raises the hiss too).
  $b = $Cfg.balance
  $f = @()
  if ($GainDb -ge $b.denoiseWhenGainOverDb) { $f += [string]::Format($Inv, 'highpass=f={0},afftdn=nr={1}:tn=1', $b.highpassHz, $b.denoiseReductionDb) }
  $f += [string]::Format($Inv, 'volume={0}dB', $GainDb)
  return ($f -join ',')
}

function Get-LimiterFilter { return [string]::Format($Inv, 'alimiter=limit={0}:level=disabled:latency=1', $Cfg.balance.limiter) }

function Get-StreamHashes([string]$File, [string[]]$Maps) {
  # SHA-256 of each stream's packets, so "copied untouched" is proven before the only copy is replaced.
  $a = @('-v', 'error', '-i', $File)
  foreach ($m in $Maps) { $a += @('-map', $m) }
  $a += @('-c', 'copy', '-f', 'streamhash', '-hash', 'sha256', '-')
  $lines = @(& $ffmpeg @a 2>&1 | ForEach-Object { [string]$_ })
  if ($LASTEXITCODE -ne 0 -or $lines.Count -ne $Maps.Count) { return '' }
  return (($lines | ForEach-Object { ($_ -split '=', 2)[1] }) -join '|')
}

function New-BalancedVideo([string]$Video, [string]$Dest, [string]$Work, [int]$Offset, [double]$MeGain, [double]$ClientGain) {
  # Writes Dest = same video + "Both voices (balanced)" as the first (default) sound track + the 3 original tracks copied untouched.
  # Builds in _work first; replaces Dest only after the new file's copied streams hash the same as the source's.
  # Returns '' on success, else the reason. Never leaves an existing Dest missing; never keeps a new file that failed its checks.
  # Sets $script:BalanceRestoreFailed when the original could not be put back (the CHECK text then says where it is).
  $script:BalanceRestoreFailed = $null
  $b = $Cfg.balance; $t = $b.trackTitles
  $destExisted = Test-Path -LiteralPath $Dest
  $tmp = Join-Path $Work "balanced.$PID.tmp.mp4"
  $bak = Join-Path $Work "recording.before-balance.$PID.mp4"
  foreach ($f in $tmp, $bak) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f } }
  $iMe = 1 + $Offset; $iCl = 2 + $Offset
  $graph = "[0:a:$iMe]$(Get-SideFilter $MeGain)[m];[0:a:$iCl]$(Get-SideFilter $ClientGain)[c];[m][c]amix=inputs=2:normalize=0:duration=longest,$(Get-LimiterFilter)[b]"
  $out = & $ffmpeg -v error -y -i $Video -filter_complex $graph -map 0:v -map '[b]' -map "0:a:$Offset" -map "0:a:$iMe" -map "0:a:$iCl" `
    -map_metadata 0 -c:v copy -c:a copy -c:a:0 aac -b:a:0 "$($Cfg.audio.mixedKbps)k" `
    -metadata:s:a:0 "title=$($t.balanced)" -metadata:s:a:1 "title=$($t.mixed)" -metadata:s:a:2 "title=$($t.me)" -metadata:s:a:3 "title=$($t.client)" `
    -metadata:s:a:0 "handler_name=$($t.balanced)" -metadata:s:a:1 "handler_name=$($t.mixed)" -metadata:s:a:2 "handler_name=$($t.me)" -metadata:s:a:3 "handler_name=$($t.client)" `
    -disposition:a:0 default -disposition:a:1 0 -disposition:a:2 0 -disposition:a:3 0 $tmp 2>&1
  $why = ''
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmp)) { $why = $Msg.BalanceWhyFfmpeg -f $LASTEXITCODE, (($out | Select-Object -First 3) -join ' ') }
  else {
    $src = Get-MediaInfo $Video; $new = Get-MediaInfo $tmp
    $srcHash = Get-StreamHashes $Video @('0:v', "0:a:$Offset", "0:a:$iMe", "0:a:$iCl")
    $newHash = Get-StreamHashes $tmp @('0:v', '0:a:1', '0:a:2', '0:a:3')
    if ($new.AudioTitles.Count -ne 4 -or $new.AudioTitles[0] -ne $t.balanced -or $new.VideoCount -ne $src.VideoCount) { $why = $Msg.BalanceWhyLayout -f $new.VideoCount, $new.AudioTitles.Count }
    elseif ([math]::Abs($new.Duration - $src.Duration) -gt $b.durationToleranceSeconds) { $why = $Msg.BalanceWhyLength -f $src.Duration, $new.Duration }
    elseif (-not $srcHash -or $srcHash -ne $newHash) { $why = $Msg.BalanceWhyCopy }
  }
  $replaced = $false; $replaceTried = $false
  if (-not $why) {
    $replaceTried = $true   # only reached when the new file passed every check above
    try {
      if (Test-Path -LiteralPath $Dest) { [IO.File]::Replace($tmp, $Dest, $bak); $replaced = $true }
      else { Move-Item -LiteralPath $tmp -Destination $Dest -ErrorAction Stop; $replaced = $true }
    } catch { $why = $Msg.BalanceWhyReplace -f $_.Exception.Message }
  }
  # A half-done Windows replace can leave Dest missing: put the original back or, without a backup, the checked new file
  # (it holds the original tracks bit-for-bit, so that counts as done).
  if ($destExisted -and -not (Test-Path -LiteralPath $Dest)) {
    $back = $(if (Test-Path -LiteralPath $bak) { $bak } elseif ($replaceTried -and (Test-Path -LiteralPath $tmp)) { $tmp } else { $null })
    if ($back) {
      try {
        Move-Item -LiteralPath $back -Destination $Dest -ErrorAction Stop; Write-Log "restored $Dest from $back after a failed replace"
        if ($back -eq $tmp) { $why = ''; $replaced = $true }
      } catch { Write-Log "could not restore ${Dest}: $($_.Exception.Message)"; $script:BalanceRestoreFailed = $back; return $_.Exception.Message }
    }
  }
  if (-not $destExisted -and -not $replaced -and (Test-Path -LiteralPath $Dest)) { Remove-Item -LiteralPath $Dest -ErrorAction SilentlyContinue }
  if ((Test-Path -LiteralPath $Dest) -or -not $destExisted) {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    if ($replaced -and (Test-Path -LiteralPath $bak)) { Remove-Item -LiteralPath $bak -ErrorAction SilentlyContinue }
  }
  return $why
}

function Invoke-OneCall([string]$Folder) {
  $video = Join-Path $Folder 'recording.mp4'
  $work = Join-Path $Folder '_work'
  New-Item -ItemType Directory -Force $work | Out-Null
  $plog = Join-Path $Folder 'processing-log.txt'
  function Step([string]$m) { $line = "{0:HH:mm:ss}  {1}" -f (Get-Date), $m; Write-Host $line; Add-Content -LiteralPath $plog -Value $line -Encoding UTF8 }

  Step "Processing $Folder"
  # ---------- 1. what is in the file ----------
  $info = Get-MediaInfo $video
  $duration = $info.Duration
  # A file processed before already starts with the balanced track: the original tracks then sit one place later.
  $layout = Get-TrackLayout $info
  $offset = $layout.Offset
  Step ("Length {0}, audio tracks: {1}{2}" -f (Format-Duration $duration), $info.AudioTitles.Count, $(if ($offset) { ' (balanced track already there; it is rebuilt)' }))

  # ---------- 2. split the two sides (original tracks: mix, me, client) ----------
  $me = Join-Path $work 'me.wav'; $client = Join-Path $work 'client.wav'
  & $ffmpeg -v error -y -i $video -map "0:a:$(1 + $offset)" -ac 1 -ar 16000 $me
  & $ffmpeg -v error -y -i $video -map "0:a:$(2 + $offset)" -ac 1 -ar 16000 $client

  # ---------- 3. checks ----------
  $checkJson = Join-Path $work 'check.json'
  $c = $Cfg.checks; $b = $Cfg.balance
  & $python "$PSScriptRoot\analyze_tracks.py" --me $me --client $client --speech-db $c.speechDb --speech-floor-db $c.speechFloorDb `
    --above-noise $c.aboveNoiseDb --noise-percentile $c.noisePercentile --min-speech $c.minSpeechSeconds `
    --band-low $c.voiceBandHz[0] --band-high $c.voiceBandHz[1] --voice-ratio $c.voiceRatio `
    --echo-overlap $c.echoOverlap --echo-min-client $c.echoMinClientSeconds `
    --target-db $b.targetSpeechDb --max-gain-db $b.maxGainDb --quiet-db $c.quietSpeechDb --balance-warn-db $c.balanceWarnDb --out $checkJson | Out-Null
  $check = Get-Content $checkJson -Raw | ConvertFrom-Json
  $bright = foreach ($frac in 0.2, 0.5, 0.8) {
    $line = (& $ffmpeg -v error -ss ([math]::Round($duration * $frac, 1)) -i $video -frames:v 1 -vf 'signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-' -f null - 2>&1) -join ' '
    if ($line -match 'YAVG=([\d.]+)') { [double]$Matches[1] }
  }
  $videoOk = (@($bright | Where-Object { $_ -ge $c.minVideoBrightness }).Count -gt 0)

  # ---------- 3b. balanced sound track (before the slow transcript, so the video is fixed even if that is cut off) ----------
  $balanceOk = $true
  $gainText = { param($g) ([double]$g).ToString('+0.0;-0.0;0', $Inv) }
  if (-not $b.enabled) { $balanceStatus = $Msg.BalanceOff }
  elseif (-not $layout.Known) { $balanceOk = $false; $balanceStatus = $Msg.BalanceUnknownLayout -f $info.AudioTitles.Count }
  else {
    Step 'Making the balanced sound track ...'
    $dest = $(if ($KeepOriginal) { Join-Path $Folder $b.fixedCopyName } else { $video })
    $why = New-BalancedVideo $video $dest $work $offset ([double]$check.me.gain_db) ([double]$check.client.gain_db)
    if ($script:BalanceRestoreFailed) { $balanceOk = $false; $balanceStatus = $Msg.BalanceRestoreFailed -f $script:BalanceRestoreFailed, $dest }
    elseif ($why) { $balanceOk = $false; $balanceStatus = $Msg.BalanceFailed -f $why }
    elseif ($KeepOriginal) { $balanceStatus = $Msg.BalanceDoneCopy -f (& $gainText $check.me.gain_db), (& $gainText $check.client.gain_db), $b.fixedCopyName }
    else { $balanceStatus = $Msg.BalanceDone -f (& $gainText $check.me.gain_db), (& $gainText $check.client.gain_db) }
  }

  $sideStatus = { param($s) if (-not $s.pass) { 'FAIL ' } elseif ($s.quiet) { 'QUIET' } else { 'PASS ' } }
  $sideLine = { param($label, $s)
    $level = $(if ($null -ne $s.speech_level_db) { [string]::Format($Inv, ', speech level {0} dB', $s.speech_level_db) } else { '' })
    [string]::Format($Inv, '{0}{1} - speech heard for {2}{3}, loudest {4} dB', $label, (& $sideStatus $s), (Format-Duration $s.speech_seconds), $level, $s.loudest_db) }
  $lines = @(
    "CALL RECORDING CHECK  -  $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
    "Length: $(Format-Duration $duration)",
    '',
    (& $sideLine 'Your voice (microphone):     ' $check.me),
    (& $sideLine 'Client voice (computer):     ' $check.client),
    ("Screen video:                {0}  - brightness {1}" -f $(if ($videoOk) { 'PASS' } else { 'FAIL (black picture)' }), (($bright | ForEach-Object { [math]::Round($_) }) -join ', ')),
    "Balanced sound:              $balanceStatus"
  )
  if ($check.echo_warning) { $lines += '', $Msg.CheckEcho }
  if (-not $check.me.pass) { $lines += '', $Msg.CheckMeMissing }
  if (-not $check.client.pass) { $lines += '', $Msg.CheckClientMissing }
  if ($check.me.quiet) { $lines += '', $Msg.CheckMeQuiet }
  if ($check.client.quiet) { $lines += '', $Msg.CheckClientQuiet }
  $checkTxt = Join-Path $Folder 'CHECK.txt'
  Write-TextFile $checkTxt (($lines -join "`r`n") + "`r`n")
  $lines | ForEach-Object { Step $_ }

  # ---------- 4. transcript (only if the speech model has been downloaded) ----------
  $transcript = Join-Path $Folder 'transcript.txt'
  $model = Resolve-RecorderPath $Cfg.transcription.model
  $vad = Resolve-RecorderPath $Cfg.transcription.vadModel
  $transcriptStatus = 'skipped (turned off in config.json)'
  if ($SkipTranscript) { $transcriptStatus = 'skipped (-SkipTranscript)' }
  elseif ($Cfg.transcription.enabled) {
    if (-not (Test-Path $model)) {
      $transcriptStatus = 'skipped (speech model not downloaded yet)'
    } else {
      if (Test-Path $transcript) { Remove-Item -LiteralPath $transcript }   # never report an old transcript as new
      $limit = Get-LimiterFilter
      $opts = "model=$(ConvertTo-FilterPath $model):language=$($Cfg.transcription.language):queue=$($Cfg.transcription.queueSeconds):format=json"
      if (Test-Path $vad) { $opts += ":vad_model=$(ConvertTo-FilterPath $vad)" }
      foreach ($side in 'me', 'client') {
        Step "Transcribing $side ..."
        $t0 = Get-Date
        $dest = Join-Path $work "$side.json"
        if (Test-Path $dest) { Remove-Item -LiteralPath $dest }
        # same gain as the balanced track, so a quiet side is not missed by the speech finder
        $level = "$(Get-SideFilter ([double]$check.$side.gain_db)),$limit"
        & $ffmpeg -v error -y -i (Join-Path $work "$side.wav") -af "$level,whisper=${opts}:destination=$(ConvertTo-FilterPath $dest)" -f null - 2>&1 | ForEach-Object { Step "  $_" }
        Step ("  done in {0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)
      }
      & $python "$PSScriptRoot\merge_transcript.py" --me (Join-Path $work 'me.json') --client (Join-Path $work 'client.json') --out $transcript 2>&1 | ForEach-Object { Step "  $_" }
      $transcriptStatus = switch ($LASTEXITCODE) { 0 { 'done' } 3 { 'done (no speech found)' } default { "FAILED (merge exit $LASTEXITCODE, see processing-log.txt)" } }
    }
  }
  Step "Transcript: $transcriptStatus"

  # ---------- 5. summary by Claude (transcript text only; audio never leaves the PC) ----------
  $summaryStatus = 'skipped'
  $out = Join-Path $Folder 'summary.md'
  if ($Cfg.summary.enabled -and -not $SkipTranscript -and (Test-Path $transcript)) {
    $claude = Get-ToolPath $Cfg.summary.claudeCommand
    if (-not $claude) { $summaryStatus = 'skipped (claude command not found)' }
    else {
      Step 'Asking Claude for the summary ...'
      $prompt = Get-Content (Resolve-RecorderPath $Cfg.summary.promptFile) -Raw -Encoding UTF8
      $stdin = Join-Path $work 'summary-input.txt'
      Write-TextFile $stdin ($prompt + "`n`n<transcript>`n" + (Get-Content $transcript -Raw -Encoding UTF8) + "`n</transcript>`n")
      $err = Join-Path $work 'summary-errors.txt'
      if (Test-Path $out) { Remove-Item -LiteralPath $out }
      $claudeArgs = @('-p', '"Follow the instructions in the input and summarize the call transcript."', '--output-format', 'text', '--no-session-persistence', '--tools=')
      if ($Cfg.summary.model) { $claudeArgs += @('--model', $Cfg.summary.model) }
      try {
        $p = Start-Process -FilePath $claude -ArgumentList $claudeArgs -RedirectStandardInput $stdin -RedirectStandardOutput $out -RedirectStandardError $err -WorkingDirectory $work -WindowStyle Hidden -PassThru -ErrorAction Stop
        $null = $p.Handle   # keeps the exit code readable after the process ends
        if (-not $p.WaitForExit([int]$Cfg.summary.timeoutSeconds * 1000)) {
          & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null   # claude.cmd starts node: end the whole tree
          [void]$p.WaitForExit(10000)
          $summaryStatus = 'FAILED (timed out)'
        } elseif ($p.ExitCode -ne 0 -or (Get-Item $out).Length -lt 50) {
          $why = ((Get-Content $out -Raw -Encoding UTF8) + ' ' + (Get-Content $err -Raw -Encoding UTF8)).Trim()
          if ($why.Length -gt 300) { $why = $why.Substring(0, 300) + '...' }
          $summaryStatus = "FAILED: $why"
        } else { $summaryStatus = 'done' }
      } catch { $summaryStatus = "FAILED ($($_.Exception.Message))" }
      if ($summaryStatus -ne 'done') {
        for ($i = 0; $i -lt 10 -and (Test-Path $out); $i++) { try { Remove-Item -LiteralPath $out -ErrorAction Stop } catch { Start-Sleep 1 } }
        Copy-Item $stdin (Join-Path $Folder 'paste-into-claude-for-summary.txt')
        $summaryStatus += "`n(Open paste-into-claude-for-summary.txt and paste it into Claude to get the summary.)"
      }
    }
  }
  Step "Summary: $summaryStatus"

  # ---------- 6. tidy up and tell the user ----------
  Get-ChildItem -LiteralPath $work -Filter '*.wav' | Remove-Item
  $allPass = $check.me.pass -and $check.client.pass -and $videoOk -and $balanceOk -and -not $check.me.quiet -and -not $check.client.quiet
  $msgText = ((Get-Content $checkTxt) -join "`n") + "`n`nTranscript: $transcriptStatus`nSummary: $summaryStatus`n`nSaved in:`n$Folder"
  Write-Log "processed $Folder (all pass: $allPass, transcript: $transcriptStatus, summary: $($summaryStatus.Split("`n")[0]))"
  if (-not $Quiet) { Start-Process explorer.exe -ArgumentList "`"$Folder`"" }
  return [pscustomobject]@{ Text = $msgText; AllPass = [bool]$allPass }
}

$folders = @()
if ($CallFolder) { $folders += $CallFolder }
if ($QueueFile) { $folders += @(Get-Content $QueueFile -Raw | ConvertFrom-Json); Remove-Item -LiteralPath $QueueFile }
# Process every call first, then show ONE message, so a pop-up never holds up the next call.
$results = foreach ($f in $folders) {
  try { Invoke-OneCall $f | Where-Object { $_ -is [pscustomobject] -and $_.PSObject.Properties['AllPass'] } }
  catch { Write-Log "processing failed for ${f}: $($_.Exception.Message)"; [pscustomobject]@{ Text = ($Msg.ProcessingFailed -f $f, $_.Exception.Message); AllPass = $false } }
}
$text = ($results | ForEach-Object Text) -join "`n`n--------------------`n`n"
if ($Quiet) { $text } elseif ($results) { Show-Popup $text 0 $(if (@($results | Where-Object { -not $_.AllPass }).Count) { 'warn' } else { 'info' }) }
