# Runs hidden during a call (start-call.ps1 starts it): every few seconds it lists the speakers and,
# only when that list changed (for example a headset switched on mid-call), updates OBS so the new
# speaker's sound reaches the client track. Every speakerFullCheckSeconds it also checks OBS itself
# (recording still on, speaker sources complete) and repairs it. It ends when this call's recording ends.
param([Parameter(Mandatory = $true)][string]$StartedAt)
. "$PSScriptRoot\lib.ps1"
$ErrorActionPreference = 'Continue'
$every = [Math]::Max(1, [int]$Cfg.audio.speakerWatchSeconds)
$fullCheckEvery = [Math]::Max(1, [int]([int]$Cfg.audio.speakerFullCheckSeconds / $every))
$synced = $null     # speaker ids OBS was last brought in line with; $null = sync on the first round (Start's own sync may have failed)
$round = 0
Write-Log 'speaker watch started'
while ($true) {
  Start-Sleep -Seconds $every
  $round++
  $st = Read-State
  if (-not $st -or [string]$st.startedAt -ne $StartedAt -or -not (Test-ObsRunning)) { break }
  $now = (@(Get-ActiveSpeakers | ForEach-Object Id) | Sort-Object) -join '|'
  $fullCheck = ($round % $fullCheckEvery) -eq 0
  if ($now -eq $synced -and -not $fullCheck) { continue }   # nothing changed: leave OBS alone
  if (-not (Enter-RecorderLock 1)) { continue }                  # Start or Stop is busy: try again next round
  try {
    $st = Read-State
    if (-not $st -or [string]$st.startedAt -ne $StartedAt) { break }
    if (-not (Invoke-Obs 'GetRecordStatus').outputActive) { break }
    if ((Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName -ne $Cfg.obsProfileName) { break }
    if ($now -ne $synced -or $fullCheck) {
      $added = @(Sync-SpeakerInputs)
      if ($added.Count) { Write-Log "speaker added during the call: $($added -join ', ')" }
      $synced = $now   # only after a sync that did not fail, so a failed one is tried again
    }
  } catch { Write-Log "speaker watch: $($_.Exception.Message)"; $synced = $null }   # try again next round, not in a minute
  finally { Exit-RecorderLock }
}
Write-Log 'speaker watch ended'
