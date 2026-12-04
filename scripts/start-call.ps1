# "Start Call Recording" button: start OBS hidden in the tray with the Call Recorder profile and begin recording.
param([switch]$Quiet)   # -Quiet: no pop-ups (tests)
. "$PSScriptRoot\lib.ps1"
function Say([string]$Text, [int]$Seconds = 0, [string]$Kind = 'info') { Write-Output $Text; if (-not $Quiet) { Show-Popup $Text $Seconds $Kind } }

if (-not (Enter-RecorderLock)) { Say $Msg.Busy 5 'warn'; exit 1 }
$state = $null
$speakerSetup = $null
try {
  $state = Read-CurrentState
  if (-not (Test-ObsRunning)) {
    # Left over from a crash / reboot: put the user's OBS default back before starting fresh.
    if ($state) { [void](Restore-Obs $state); Clear-State; $state = $null }
    Restore-DefaultsIfOurs $null
  }

  if (Test-ObsRunning) {
    $status = $null
    try { $status = Invoke-Obs 'GetRecordStatus' } catch { }
    if (-not $status) { Say $Msg.CannotControl 0 'warn'; exit 1 }
    if ($status.outputActive) {
      if ($state) { Say $Msg.AlreadyRecording 4; exit 0 }
      Say $Msg.ObsRecordingOther 0 'warn'; exit 1
    }
    if (-not $state) {
      $busy = @()
      try { if ((Invoke-Obs 'GetVirtualCamStatus').outputActive) { $busy += 'virtual camera is on' } } catch { }
      try { if ((Invoke-Obs 'GetStreamStatus').outputActive) { $busy += 'streaming' } } catch { }
      if ($busy) { Say ($Msg.ObsOutputsBusy -f ($busy -join ', ')) 0 'warn'; exit 1 }
      # Remember how the user's OBS was set BEFORE changing anything.
      $state = @{ launchedObs = $false; startedAt = (Get-Date).ToString('o')
        previousProfile = (Invoke-Obs 'GetProfileList').currentProfileName
        previousCollection = (Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName
        previousDefaults = (Get-UserDefaults); obsPid = (Get-ObsProcess).Id }
      Save-State $state
    }
    if ((Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName -ne $Cfg.obsProfileName) {
      $speakerSetup = Write-CallSceneCollection   # OBS reads the file when switching to it
      Write-Log "recording computer sound from: $($speakerSetup.Names -join ', ')"
      [void](Invoke-Obs 'SetCurrentSceneCollection' @{ sceneCollectionName = $Cfg.obsProfileName })
    } else { Write-Log 'OBS was already on the Call Recorder scene; speakers are checked once recording starts' }
    if ((Invoke-Obs 'GetProfileList').currentProfileName -ne $Cfg.obsProfileName) { [void](Invoke-Obs 'SetCurrentProfile' @{ profileName = $Cfg.obsProfileName }) }
    Start-Sleep -Milliseconds 800
    [void](Invoke-Obs 'StartRecord')
  } else {
    $state = @{ launchedObs = $true; startedAt = (Get-Date).ToString('o'); previousDefaults = (Get-UserDefaults) }
    Save-State $state
    $speakerSetup = Write-CallSceneCollection
    Write-Log "recording computer sound from: $($speakerSetup.Names -join ', ')"
    $name = $Cfg.obsProfileName
    $obs = Start-Process -FilePath $Cfg.obsExe -WorkingDirectory (Split-Path $Cfg.obsExe) -PassThru -ArgumentList @(
      '--profile', "`"$name`"", '--collection', "`"$name`"", '--startrecording', '--minimize-to-tray', '--disable-shutdown-check')
    $state.obsPid = $obs.Id
    Save-State $state
  }

  if (Wait-ObsRecording $true ([int]$Cfg.startTimeoutSeconds)) {
    Write-Log 'recording started'
    # Catch speakers OBS does not have yet, now and for the rest of the call.
    try { $added = @(Sync-SpeakerInputs); if ($added.Count) { Write-Log "speakers added at start: $($added -join ', ')" } }
    catch { Write-Log "speaker check at start failed: $($_.Exception.Message)" }
    try {
      $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
      Start-Process -FilePath $ps -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
        '-File', "`"$PSScriptRoot\watch-speakers.ps1`"", '-StartedAt', "`"$($state.startedAt)`"") | Out-Null
    } catch { Write-Log "could not start the speaker watch: $($_.Exception.Message)" }
    # Warn when OBS ended up with no real speaker (only the Windows default), whatever the cause.
    $onlyDefault = $false
    if ($Cfg.audio.computerSound -ne 'default') { try { $onlyDefault = Test-OnlyDefaultSpeaker } catch { Write-Log "speaker check failed: $($_.Exception.Message)" } }
    if ($onlyDefault) { Write-Log 'WARNING: only the Windows default speaker is recorded' }
    Exit-RecorderLock   # never hold the lock while a message waits for a click
    $ai = if ($Cfg.summary.enabled) { $Msg.AiNotice } else { '' }
    $text = $Msg.Started -f $ai, $Cfg.desktopShortcuts.stop.hotkey
    if ($onlyDefault) { Say ($text + $Msg.SpeakerFallback) 0 'warn' } else { Say $text 5 }
    exit 0
  }
  Write-Log 'recording did not start in time'
  $restored = (-not $state) -or (Restore-Obs $state)
  if ($restored) { Clear-State }
  Exit-RecorderLock   # never hold the lock while a message waits for a click
  if (-not $restored) { Say $Msg.StartTimeoutObsStuck 0 'error'; exit 1 }
  Say $Msg.StartTimeout 0 'error'
  exit 1
} catch {
  Write-Log "start failed: $($_.Exception.Message)"
  if ($state) { try { if (Restore-Obs $state) { Clear-State } } catch { Write-Log "restore after failed start: $($_.Exception.Message)" } }
  Say ($Msg.StartFailed -f $_.Exception.Message) 0 'error'
  exit 1
} finally { Exit-RecorderLock }
