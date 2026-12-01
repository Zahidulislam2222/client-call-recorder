# Manual test: does the client track catch sound that an app sends straight to a real speaker
# (WhatsApp picks "Speakers (Realtek)" itself, skipping the Windows default FxSound)?
# Plays ~2.5 s of 1 kHz tone to that speaker and ~2.5 s of noise to the Windows default,
# through the REAL Start/Stop scripts, then checks the newest call folder.
# It makes a short loud beep and hiss on the PC speakers. Close OBS first.
# -BorrowObs: open OBS on the user's own profile first, to test the "OBS already open" path.
# -MidCall: remove that speaker from OBS right after Start (as if switched on mid-call); the speaker
#           watch must add it back before the tone plays.
# -StaleCollection (with -BorrowObs): OBS opens on an old Call Recorder scene that still records
#           FxSound (as if OBS saved it during an earlier run); Start must remove that source.
# The Mic is muted while the test sounds play, so track 1 proves the speakers are on it (not the room).
param([string]$DirectSpeaker = 'Realtek', [switch]$KeepFolder, [switch]$BorrowObs, [switch]$MidCall, [switch]$StaleCollection)
$root = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $root 'scripts'
. "$scripts\lib.ps1"
$ErrorActionPreference = 'Stop'
if (Test-ObsRunning) { 'close OBS first'; exit 2 }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

Add-Type @'
using System; using System.Runtime.InteropServices; using System.Threading; using System.Collections.Generic;
public static class TonePlayer {
  [StructLayout(LayoutKind.Sequential)] struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }
  [StructLayout(LayoutKind.Sequential)] struct WAVEHDR { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext, reserved; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct WAVEOUTCAPS { public ushort wMid, wPid; public uint vDriverVersion; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname; public uint dwFormats; public ushort wChannels, wReserved1; public uint dwSupport; }
  [DllImport("winmm.dll")] static extern uint waveOutGetNumDevs();
  [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern int waveOutGetDevCapsW(UIntPtr id, ref WAVEOUTCAPS c, int size);
  [DllImport("winmm.dll")] static extern int waveOutOpen(out IntPtr h, UIntPtr id, ref WAVEFORMATEX f, IntPtr cb, IntPtr inst, int flags);
  [DllImport("winmm.dll")] static extern int waveOutPrepareHeader(IntPtr h, IntPtr hdr, int size);
  [DllImport("winmm.dll")] static extern int waveOutWrite(IntPtr h, IntPtr hdr, int size);
  [DllImport("winmm.dll")] static extern int waveOutUnprepareHeader(IntPtr h, IntPtr hdr, int size);
  [DllImport("winmm.dll")] static extern int waveOutClose(IntPtr h);
  public static List<string> Devices() {
    var r = new List<string>();
    for (uint i = 0; i < waveOutGetNumDevs(); i++) { var c = new WAVEOUTCAPS(); waveOutGetDevCapsW(new UIntPtr(i), ref c, Marshal.SizeOf(c)); r.Add(c.szPname); }
    return r;
  }
  public static short[] Tone(int rate, int n) { var s = new short[n]; for (int k = 0; k < n; k++) s[k] = (short)(9000 * Math.Sin(2 * Math.PI * 1000 * k / rate)); return s; }
  public static short[] Noise(int n) { var r = new Random(7); var s = new short[n]; for (int k = 0; k < n; k++) s[k] = (short)r.Next(-9000, 9000); return s; }
  public static void SaveWav(string path, short[] s, int rate) {
    using (var w = new System.IO.BinaryWriter(System.IO.File.Create(path))) {
      int bytes = s.Length * 2;
      w.Write(System.Text.Encoding.ASCII.GetBytes("RIFF")); w.Write(36 + bytes); w.Write(System.Text.Encoding.ASCII.GetBytes("WAVEfmt "));
      w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2); w.Write((short)2); w.Write((short)16);
      w.Write(System.Text.Encoding.ASCII.GetBytes("data")); w.Write(bytes); foreach (var v in s) w.Write(v);
    }
  }
  // device -1 = Windows default (WAVE_MAPPER)
  public static void Play(int device, short[] samples, int rate) {
    var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = (uint)rate, wBitsPerSample = 16, nBlockAlign = 2, nAvgBytesPerSec = (uint)rate * 2 };
    IntPtr h; UIntPtr id = device < 0 ? new UIntPtr(0xFFFFFFFFu) : new UIntPtr((uint)device);
    int rc = waveOutOpen(out h, id, ref fmt, IntPtr.Zero, IntPtr.Zero, 0); if (rc != 0) throw new Exception("waveOutOpen failed " + rc);
    var pin = GCHandle.Alloc(samples, GCHandleType.Pinned);
    var hdr = new WAVEHDR { lpData = pin.AddrOfPinnedObject(), dwBufferLength = (uint)(samples.Length * 2) };
    int size = Marshal.SizeOf(typeof(WAVEHDR)); IntPtr ph = Marshal.AllocHGlobal(size);
    try {
      Marshal.StructureToPtr(hdr, ph, false);
      waveOutPrepareHeader(h, ph, size); waveOutWrite(h, ph, size);
      for (int i = 0; i < 200; i++) { Thread.Sleep(50); if ((((WAVEHDR)Marshal.PtrToStructure(ph, typeof(WAVEHDR))).dwFlags & 1) != 0) break; }
      waveOutUnprepareHeader(h, ph, size);
    } finally { waveOutClose(h); Marshal.FreeHGlobal(ph); pin.Free(); }
  }
}
'@
$devices = [TonePlayer]::Devices()
$direct = -1
for ($i = 0; $i -lt $devices.Count; $i++) { if ($devices[$i] -like "*$DirectSpeaker*") { $direct = $i; break } }
if ($direct -lt 0) { "no playback device named like '$DirectSpeaker'. Devices: $($devices -join '; ')"; exit 2 }
"Direct speaker: $($devices[$direct])"
$rate = 48000; $n = [int]($rate * 2.5)
$tone = [TonePlayer]::Tone($rate, $n); $noise = [TonePlayer]::Noise($n)

if ($BorrowObs) {
  $defaultsBefore = Get-ObsDefaults
  $obsArgs = @('--minimize-to-tray')
  if ($StaleCollection) {
    $keep = $Cfg.audio.skipSpeakersNamed; $Cfg.audio.skipSpeakersNamed = @()
    "stale scene written with: $((Write-CallSceneCollection).Names -join ', ')"
    $Cfg.audio.skipSpeakersNamed = $keep
    $obsArgs += @('--collection', "`"$($Cfg.obsProfileName)`"")
  }
  Start-Process -FilePath $Cfg.obsExe -WorkingDirectory (Split-Path $Cfg.obsExe) -ArgumentList $obsArgs | Out-Null
  $ok = $false; for ($i = 0; $i -lt 30 -and -not $ok; $i++) { Start-Sleep 1; try { [void](Invoke-Obs 'GetRecordStatus'); $ok = $true } catch { } }
  "borrowing the user's OBS: profile $((Invoke-Obs 'GetProfileList').currentProfileName)"
}
function Get-DirectInput { @((Invoke-Obs 'GetInputList' @{ inputKind = 'wasapi_output_capture' }).inputs | Where-Object { $_.inputName -like "*$DirectSpeaker*" }) }
$fail = @()
$before = @(Get-ChildItem -LiteralPath $RecordingsRoot -Directory | Where-Object Name -notlike '_*' | ForEach-Object FullName)
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\start-call.ps1" -Quiet; "start exit $LASTEXITCODE : $(($o | Out-String).Trim() -replace "`r?`n", ' / ')"
if ($LASTEXITCODE -ne 0) { exit 1 }
if ($MidCall) {
  $victim = @(Get-DirectInput)
  if (-not $victim.Count) { $fail += 'no OBS source for the direct speaker to remove' }
  else {
    [void](Invoke-Obs 'RemoveInput' @{ inputName = $victim[0].inputName }); "removed '$($victim[0].inputName)' from OBS; waiting for the speaker watch"
    $back = $false
    $wait = [int]$Cfg.audio.speakerFullCheckSeconds + 10   # an OBS-side loss is repaired by the full check
    for ($i = 1; $i -le $wait -and -not $back; $i++) { Start-Sleep 1; $back = [bool](@(Get-DirectInput).Count) }
    "speaker watch added it back: $back (after about $($i - 1) s)"
    if (-not $back) { $fail += 'speaker watch did not add the speaker back' }
    else {
      $tr = (Invoke-Obs 'GetInputAudioTracks' @{ inputName = (Get-DirectInput)[0].inputName }).inputAudioTracks
      "re-added source tracks: 1=$($tr.'1') 2=$($tr.'2') 3=$($tr.'3')"
      if (-not ($tr.'1' -and -not $tr.'2' -and $tr.'3')) { $fail += 're-added source is on the wrong tracks' }
    }
  }
}
if ($StaleCollection) {
  $fx = @((Invoke-Obs 'GetInputList' @{ inputKind = 'wasapi_output_capture' }).inputs | Where-Object { $_.inputName -like '*FxSound*' })
  "FxSound sources left in OBS after Start: $($fx.Count)"
  if ($fx.Count) { $fail += 'stale FxSound source was not removed' }
}
[void](Invoke-Obs 'SetInputMute' @{ inputName = 'Mic'; inputMuted = $true })
try {
  Start-Sleep 2
  [TonePlayer]::Play($direct, $tone, $rate)     # like WhatsApp: straight to the real speaker
  Start-Sleep 1
  [TonePlayer]::Play(-1, $noise, $rate)         # like Chrome/Meet: Windows default device
  Start-Sleep 2
} finally { [void](Invoke-Obs 'SetInputMute' @{ inputName = 'Mic'; inputMuted = $false }) }
$o = & $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1" -Quiet; "stop exit $LASTEXITCODE : $(($o | Out-String).Trim() -replace "`r?`n", ' / ')"

Start-Sleep 3
$new = Get-ChildItem -LiteralPath $RecordingsRoot -Directory | Where-Object { $_.Name -notlike '_*' -and $before -notcontains $_.FullName } | Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $new) { 'no new call folder'; exit 1 }
"folder: $($new.Name)"
$wav = Join-Path $env:TEMP 'callrec-routes-track.wav'
$noiseRef = Join-Path $env:TEMP 'callrec-routes-noise.wav'
[TonePlayer]::SaveWav($noiseRef, $noise, $rate)
foreach ($t in @(@{ map = '0:a:2'; label = 'track 3 (client)'; extra = @() }, @{ map = '0:a:0'; label = 'track 1 (mixed)'; extra = @('--presence-only') })) {
  & (Get-ToolPath 'ffmpeg') -v error -y -i (Join-Path $new.FullName 'recording.mp4') -map $t.map -ac 1 -ar 48000 $wav
  "--- $($t.label)"
  & (Get-ToolPath 'python') -I "$PSScriptRoot\analyze_routes.py" --client $wav --noise-ref $noiseRef @($t.extra)
  if ($LASTEXITCODE -ne 0) { $fail += "$($t.label) check failed" }
}
Remove-Item -LiteralPath $wav, $noiseRef
"OBS running after Stop: $(Test-ObsRunning); state left: $(Test-Path $StateFile)"
if (Test-Path $StateFile) { $fail += 'state file left after Stop' }
if ($BorrowObs) {
  "user's OBS back on profile: $((Invoke-Obs 'GetProfileList').currentProfileName), collection: $((Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName)"
  [void](Close-Obs)
  if ($StaleCollection) { Set-ObsDefaults $defaultsBefore }   # this test opened OBS with --collection itself
  "default after closing: $((Get-ObsDefaults).Profile) (same as before: $((Get-ObsDefaults).Profile -eq $defaultsBefore.Profile))"
  if ((Get-ObsDefaults).Profile -ne $defaultsBefore.Profile) { $fail += 'user OBS default changed' }
} else {
  if (Test-ObsRunning) { $fail += 'OBS still running after Stop' }
  if (Test-IsOurs (Get-ObsDefaults)) { $fail += 'OBS default still points at the Call Recorder profile' }
}
# processing runs in its own window: let it finish before the folder goes
$plog = Join-Path $new.FullName 'processing-log.txt'
for ($i = 0; $i -lt 120; $i++) { if ((Test-Path -LiteralPath $plog) -and (Select-String -LiteralPath $plog -Pattern 'Summary:' -Quiet)) { break }; Start-Sleep 1 }
Start-Sleep 2
if (-not $KeepFolder) {
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($new.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin')
  'test folder moved to the Recycle Bin'
}
if ($fail) { 'FAILED: ' + ($fail -join '; '); exit 1 }
'ALL PASS'
exit 0
