# "Stop Call Recording" button: stop OBS, give OBS back to the user, put each recording in its own call folder,
# then check / transcribe / summarize them (one after another, in one minimized window).
param([switch]$Quiet)   # -Quiet: no pop-ups / Explorer (tests)
. "$PSScriptRoot\lib.ps1"
function Say([string]$Text, [int]$Seconds = 0, [string]$Kind = 'info') { Write-Output $Text; if (-not $Quiet) { Show-Popup $Text $Seconds $Kind } }

function Test-FileFree([string]$Path) {
  try { $s = [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None'); $s.Close(); return $true } catch { return $false }
}

function Move-ToCallFolder([string]$File) {
  $stamp = if ((Split-Path $File -Leaf) -match '(\d{4}-\d{2}-\d{2}) (\d{2})-(\d{2})') { "$($Matches[1]) $($Matches[2])$($Matches[3])" } else { Get-Date -Format 'yyyy-MM-dd HHmm' }
  $folder = Join-Path $RecordingsRoot "$stamp call"
  $n = 2
  while (Test-Path -LiteralPath $folder) { $folder = Join-Path $RecordingsRoot "$stamp call ($n)"; $n++ }
  $deadline = (Get-Date).AddSeconds([int]$Cfg.fileMoveRetrySeconds)
  while (-not (Test-FileFree $File)) {   # OBS may hold the file for a moment after stopping
    if ((Get-Date) -gt $deadline) { throw "still in use: $(Split-Path $File -Leaf)" }
    Start-Sleep -Milliseconds 500
  }
  New-Item -ItemType Directory $folder | Out-Null
  Move-Item -LiteralPath $File -Destination (Join-Path $folder 'recording.mp4')
  return $folder
}

if (-not (Enter-RecorderLock)) { Say $Msg.Busy 5 'warn'; exit 1 }
$folders = @()
try {
  $state = Read-CurrentState
  $problems = @()
  $note = ''

  # 1. Stop the recording, but only if it is ours.
  if (Test-ObsRunning) {
    $st = $null
    try { $st = Invoke-Obs 'GetRecordStatus' } catch { $problems += "OBS did not answer: $($_.Exception.Message)" }
    if ($st -and $st.outputActive) {
      $ours = [bool]$state
      if (-not $ours) { try { $ours = (Invoke-Obs 'GetProfileList').currentProfileName -eq $Cfg.obsProfileName } catch { } }
      if ($ours) {
        $saved = (Invoke-Obs 'StopRecord' @{} ([int]$Cfg.obsControl.stopRequestTimeoutMs)).outputPath
        Write-Log "recording stopped: $saved"
        [void](Wait-ObsRecording $false ([int]$Cfg.stopTimeoutSeconds))
        if (-not $state) { $state = @{ launchedObs = $true; previousDefaults = $null } }   # state was lost: close OBS, fall back to setup's defaults
      } else {
        $note = $Msg.ForeignRecording -f ''
        Write-Log 'left a non-call OBS recording alone'
      }
    }
  }

  # 2. Give OBS back (kept in state.json until it really is back, so a later press can finish the job).
  if ($state) {
    if (Restore-Obs $state) { Clear-State } else { $problems += $Msg.ObsNotRestored }
  } elseif (-not (Test-ObsRunning)) {
    Restore-DefaultsIfOurs $null
  }

  # 3. Every finished recording waiting in _incoming (this call, plus any cut off by a crash) gets its own folder.
  $left = @()
  foreach ($f in @(Get-ChildItem -LiteralPath $IncomingDir -Filter '*.mp4' -ErrorAction SilentlyContinue | Where-Object Length -gt 0 | Sort-Object LastWriteTime)) {
    try { $folders += Move-ToCallFolder $f.FullName; Write-Log "saved to $($folders[-1])" }
    catch { $left += $f.Name; Write-Log "could not move $($f.Name): $($_.Exception.Message)" }
  }
  if ($left) { $problems += ($Msg.FilesStillIncoming -f $IncomingDir, ($left -join "`n")) }
  # Call folders that were saved but never checked (e.g. processing could not be started last time).
  foreach ($d in @(Get-ChildItem -LiteralPath $RecordingsRoot -Directory | Where-Object { $_.Name -notlike '_*' })) {
    $hasVideo = Test-Path -LiteralPath (Join-Path $d.FullName 'recording.mp4')
    $started = (Test-Path -LiteralPath (Join-Path $d.FullName 'processing-log.txt')) -or (Test-Path -LiteralPath (Join-Path $d.FullName 'CHECK.txt'))
    if ($hasVideo -and -not $started -and $folders -notcontains $d.FullName) { $folders += $d.FullName }
  }

  if ($folders) {
    $queue = Join-Path $RecorderRoot ("logs\queue-{0:yyyyMMdd-HHmmss}.json" -f (Get-Date))
    Write-TextFile $queue (ConvertTo-Json @($folders))
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSScriptRoot\process-call.ps1`"", '-QueueFile', "`"$queue`"")
    if ($Quiet) { $psArgs += '-Quiet' }
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Minimized -ArgumentList $psArgs | Out-Null
  }

  if ($problems) {
    Say ($Msg.StopProblem -f ($problems -join "`n`n"), $(if ($folders) { $Msg.Saved -f '' } else { '' })) 0 'warn'
  } elseif ($folders) {
    $extra = $(if ($Cfg.transcription.enabled) { $Msg.SavedExtraTranscript }) + $(if ($Cfg.summary.enabled) { $Msg.SavedExtraSummary })
    Say (($Msg.Saved -f $extra) + $note) 5
  } else {
    Say ($(if ($note) { $note.Trim() } else { $Msg.NothingToStop })) 4 'warn'
  }
  exit 0
} catch {
  Write-Log "stop failed: $($_.Exception.Message)"
  $where = if ($folders) { $Msg.StopNotProcessed -f ($folders -join "`n") } else { $Msg.FilesStillIncoming -f $IncomingDir, '' }
  Say ($Msg.StopProblem -f $_.Exception.Message, $where) 0 'error'
  exit 1
} finally { Exit-RecorderLock }
