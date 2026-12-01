# Shared helpers for the call recorder. Dot-source from the other scripts:  . "$PSScriptRoot\lib.ps1"
# Windows PowerShell 5.1 compatible (that is what desktop shortcuts start).
$ErrorActionPreference = 'Stop'
$RecorderRoot = Split-Path -Parent $PSScriptRoot
$ObsAppData = Join-Path $env:APPDATA 'obs-studio'
$StateFile = Join-Path $RecorderRoot 'state.json'
$LogFile = Join-Path $RecorderRoot 'logs\recorder.log'
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

$Cfg = Get-Content (Join-Path $RecorderRoot 'config.json') -Raw | ConvertFrom-Json
$Msg = Import-PowerShellDataFile (Join-Path $RecorderRoot 'messages.psd1')
$SetupDefaultsFile = Join-Path $RecorderRoot 'backup\obs-defaults-at-setup.json'

function Resolve-RecorderPath([string]$Path) {
  if ([IO.Path]::IsPathRooted($Path)) { return $Path }
  return (Join-Path $RecorderRoot $Path)
}
$RecordingsRoot = Resolve-RecorderPath $Cfg.recordingsRoot   # relative = inside the project folder
$IncomingDir = Join-Path $RecordingsRoot $Cfg.incomingFolderName

function Write-Log([string]$Message) {
  New-Item -ItemType Directory -Force (Split-Path $LogFile) | Out-Null
  Add-Content -Path $LogFile -Encoding UTF8 -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message)
}

function Show-Popup([string]$Text, [int]$Seconds = 0, [ValidateSet('info', 'warn', 'error')][string]$Kind = 'info') {
  $icon = @{ info = 64; warn = 48; error = 16 }[$Kind]
  # 4096 = keep the message above other windows (calls are usually full screen)
  $null = (New-Object -ComObject WScript.Shell).Popup($Text, $Seconds, 'Call Recorder', $icon + 4096)
}

function Write-TextFile([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }

# ---------- OBS control channel (obs-websocket v5) ----------
function Invoke-Obs([string]$RequestType, [hashtable]$Data = @{}, [int]$TimeoutMs = $Cfg.obsControl.requestTimeoutMs) {
  $wsCfg = Get-Content (Join-Path $ObsAppData 'plugin_config\obs-websocket\config.json') -Raw | ConvertFrom-Json
  $client = New-Object System.Net.WebSockets.ClientWebSocket
  $ct = [Threading.CancellationToken]::None
  try {
    try { [void]$client.ConnectAsync([Uri]"ws://127.0.0.1:$($wsCfg.server_port)", $ct).Wait([int]$Cfg.obsControl.connectTimeoutMs) } catch { }
    if ($client.State -ne 'Open') { throw 'OBS control channel is not reachable (OBS closed, Safe Mode, or control channel off).' }
    $buf = New-Object byte[] 65536
    $receive = {
      $sb = New-Object System.Text.StringBuilder
      do {
        $task = $client.ReceiveAsync((New-Object 'System.ArraySegment[byte]' (, $buf)), $ct)
        if (-not $task.Wait($TimeoutMs)) { throw "OBS did not answer $RequestType in time." }
        $r = $task.Result
        [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $r.Count))
      } until ($r.EndOfMessage)
      $sb.ToString() | ConvertFrom-Json
    }
    $send = {
      param($obj)
      $bytes = [Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 8 -Compress))
      [void]$client.SendAsync((New-Object 'System.ArraySegment[byte]' (, $bytes)), 'Text', $true, $ct).Wait([int]$Cfg.obsControl.connectTimeoutMs)
    }
    $sha = { param([string]$s) [Convert]::ToBase64String([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($s))) }

    $hello = & $receive
    $identify = @{ rpcVersion = 1; eventSubscriptions = 0 }
    if ($hello.d.authentication) {
      $secret = & $sha ($wsCfg.server_password + $hello.d.authentication.salt)
      $identify.authentication = & $sha ($secret + $hello.d.authentication.challenge)
    }
    & $send @{ op = 1; d = $identify }
    $ident = & $receive
    if ($ident.op -ne 2) { throw 'OBS refused the control-channel login (password mismatch?).' }
    $id = [guid]::NewGuid().ToString()
    & $send @{ op = 6; d = @{ requestType = $RequestType; requestId = $id; requestData = $Data } }
    do { $resp = & $receive } until ($resp.op -eq 7 -and $resp.d.requestId -eq $id)
    if (-not $resp.d.requestStatus.result) {
      throw "OBS $RequestType failed: $($resp.d.requestStatus.code) $($resp.d.requestStatus.comment)"
    }
    return $resp.d.responseData
  } finally {
    # close politely: an abrupt drop makes OBS log every connection as an error (1006)
    if ($client.State -eq 'Open') { try { [void]$client.CloseAsync('NormalClosure', '', $ct).Wait(1000) } catch { } }
    $client.Dispose()
  }
}

function Test-ObsRunning { return [bool](Get-Process obs64 -ErrorAction SilentlyContinue) }

function Wait-ObsRecording([bool]$Active, [int]$TimeoutSeconds) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    try { if ([bool](Invoke-Obs 'GetRecordStatus').outputActive -eq $Active) { return $true } } catch { }
    Start-Sleep -Milliseconds 700
  }
  return $false
}

Add-Type -ErrorAction SilentlyContinue @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class CallRecWin {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  public static int CloseObsWindows(uint pid) {
    int n = 0;
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) { var sb = new StringBuilder(256); GetWindowText(h, sb, 256);
        if (sb.ToString().StartsWith("OBS ")) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); n++; } }
      return true; }, IntPtr.Zero);
    return n;
  }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct DISPLAY_DEVICE { public int cb;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string DeviceName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceString;
    public int StateFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceID;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceKey; }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, uint i, ref DISPLAY_DEVICE dd, uint flags);
  // OBS display-capture id of the primary monitor, e.g. \\?\DISPLAY#ABC1234#...#{e6f07b5f-...}
  public static string PrimaryMonitorId() {
    for (uint a = 0; ; a++) {
      var ad = new DISPLAY_DEVICE(); ad.cb = Marshal.SizeOf(ad);
      if (!EnumDisplayDevices(null, a, ref ad, 0)) return null;
      if ((ad.StateFlags & 4) == 0) continue;            // DISPLAY_DEVICE_PRIMARY_DEVICE
      var mon = new DISPLAY_DEVICE(); mon.cb = Marshal.SizeOf(mon);
      if (EnumDisplayDevices(ad.DeviceName, 0, ref mon, 1)) return mon.DeviceID;  // EDD_GET_DEVICE_INTERFACE_NAME
      return null;
    }
  }
}
"@

# ---------- what OBS records: screen, microphone, and the sound of every real speaker ----------
# Call apps may pick their own speaker (WhatsApp uses "Speakers (Realtek)" directly, skipping the
# Windows default FxSound), so the client track listens to every active speaker, not only the default.
# Pass-through devices such as FxSound are skipped: their sound already ends up on a real speaker,
# and recording both would put every sound on the track twice.
Add-Type -ErrorAction SilentlyContinue @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ICallRecDeviceEnumerator { [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out ICallRecDeviceCollection devices); }
[ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ICallRecDeviceCollection { [PreserveSig] int GetCount(out int count); [PreserveSig] int Item(int index, out ICallRecDevice device); }
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ICallRecDevice {
  [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
  [PreserveSig] int OpenPropertyStore(int access, out ICallRecPropertyStore store);
  [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id); }
[ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ICallRecPropertyStore { [PreserveSig] int GetCount(out int c); [PreserveSig] int GetAt(int i, out CallRecPropKey k); [PreserveSig] int GetValue(ref CallRecPropKey k, out CallRecPropVariant v); }
[StructLayout(LayoutKind.Sequential)] struct CallRecPropKey { public Guid fmtid; public int pid; }
[StructLayout(LayoutKind.Sequential)] struct CallRecPropVariant { public short vt; short r1, r2, r3; public IntPtr p; public IntPtr p2; }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class CallRecMMDeviceEnumerator { }
public static class CallRecAudio {
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref CallRecPropVariant v);
  // Active playback devices as "endpoint id <TAB> friendly name" (the id is what OBS calls device_id).
  public static string[] ActiveSpeakers() {
    var result = new List<string>();
    var en = (ICallRecDeviceEnumerator)new CallRecMMDeviceEnumerator();
    ICallRecDeviceCollection col;
    Marshal.ThrowExceptionForHR(en.EnumAudioEndpoints(0 /* render */, 1 /* active */, out col));
    int n; Marshal.ThrowExceptionForHR(col.GetCount(out n));
    var nameKey = new CallRecPropKey { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
    for (int i = 0; i < n; i++) {
      // a device that vanishes or misbehaves is skipped; it must not cost the other speakers
      ICallRecDevice d; if (col.Item(i, out d) != 0 || d == null) continue;
      string id; if (d.GetId(out id) != 0 || string.IsNullOrEmpty(id)) continue;
      string name = id;
      ICallRecPropertyStore ps;
      if (d.OpenPropertyStore(0, out ps) == 0) {
        CallRecPropVariant v;
        if (ps.GetValue(ref nameKey, out v) == 0) { if (v.vt == 31 && v.p != IntPtr.Zero) name = Marshal.PtrToStringUni(v.p); PropVariantClear(ref v); }
      }
      result.Add(id + "\t" + name);
    }
    return result.ToArray();
  }
}
"@

function Get-ActiveSpeakers {
  try {
    return @([CallRecAudio]::ActiveSpeakers() | ForEach-Object { $p = $_ -split "`t", 2; [pscustomobject]@{ Id = $p[0]; Name = $p[1] } })
  } catch { Write-Log "could not list the speakers: $($_.Exception.Message)"; return @() }
}

# Speakers whose name contains any of $SkipNamed (case-insensitive) are left out.
function Select-RecordedSpeakers($Speakers, $SkipNamed) {
  return @($Speakers | Where-Object {
      $name = $_.Name
      @($SkipNamed | Where-Object { $_ -and $name -like ('*' + [Management.Automation.WildcardPattern]::Escape($_) + '*') }).Count -eq 0
    })
}

function New-ObsSource($Name, $Id, $Settings, $Mixers) {
  [ordered]@{ name = $Name; id = $Id; versioned_id = $Id; settings = $Settings; mixers = $Mixers; volume = 1.0; muted = $false
    enabled = $true; flags = 0; sync = 0; balance = 0.5; monitoring_type = 0 }
}

# Writes the "Call Recorder" scene collection: screen, mic (tracks 1+2), each recorded speaker (tracks 1+3).
# Run before OBS loads the collection (Start does this every time, so newly connected speakers are included).
# Returns the names of the speakers whose sound is recorded.
function Write-CallSceneCollection {
  $file = Join-Path $ObsAppData "basic\scenes\$($Cfg.obsProfileFolder).json"
  $monitorId = [CallRecWin]::PrimaryMonitorId()
  if (-not $monitorId -and (Test-Path $file)) {   # keep the last known monitor rather than failing the recording
    try { $monitorId = @((Get-Content $file -Raw | ConvertFrom-Json).sources | Where-Object name -eq 'Screen')[0].settings.monitor_id } catch { }
    Write-Log "primary monitor not found; using the saved one"
  }
  if (-not $monitorId) { throw 'Could not find the screen to record (no primary monitor id). Run setup.ps1 again.' }
  $speakers = @()
  if ($Cfg.audio.computerSound -notin 'allSpeakers', 'default') { Write-Log "config audio.computerSound '$($Cfg.audio.computerSound)' is not allSpeakers or default; recording the Windows default speaker" }
  if ($Cfg.audio.computerSound -eq 'allSpeakers') {
    # @() matters: PowerShell 5.1 unrolls a one-item result, and a single object has no .Count
    $all = @(Get-ActiveSpeakers)
    $speakers = @(Select-RecordedSpeakers $all $Cfg.audio.skipSpeakersNamed)
    if ($all.Count -and -not $speakers.Count) { Write-Log 'every speaker is in skipSpeakersNamed; recording the Windows default instead' }
  }
  $sources = @(
    (New-ObsSource 'Screen' 'monitor_capture' @{ monitor_id = $monitorId; capture_cursor = $true } 0),
    (New-ObsSource 'Mic' 'wasapi_input_capture' @{ device_id = $Cfg.audio.micDevice; use_device_timing = $false } 3)
  )
  $recorded = @()
  if ($speakers.Count) {
    foreach ($s in $speakers) {
      $name = $Msg.SpeakerSourceName -f $s.Name; $k = 2
      while ($recorded -contains $name) { $name = ($Msg.SpeakerSourceName -f $s.Name) + " ($k)"; $k++ }
      $recorded += $name
      $sources += New-ObsSource $name 'wasapi_output_capture' @{ device_id = $s.Id } 5
    }
  } else {
    $recorded += $Msg.DefaultSpeakerSourceName
    $sources += New-ObsSource $recorded[0] 'wasapi_output_capture' @{ device_id = 'default' } 5
  }
  $i = 0
  $items = foreach ($s in $sources) { $i++; [ordered]@{ name = $s.name; id = $i; visible = $true; locked = $true
      pos = @{ x = 0.0; y = 0.0 }; scale = @{ x = 1.0; y = 1.0 }; rot = 0.0; align = 5; bounds_type = 0; bounds_align = 0; bounds = @{ x = 0.0; y = 0.0 } } }
  $scene = New-ObsSource 'Call' 'scene' ([ordered]@{ items = @($items); id_counter = $i; custom_size = $false }) 0
  $collection = [ordered]@{ name = $Cfg.obsProfileName; current_scene = 'Call'; current_program_scene = 'Call'
    scene_order = @(@{ name = 'Call' }); sources = @($scene) + $sources; groups = @(); transitions = @()
    current_transition = 'Fade'; transition_duration = 300; quick_transitions = @(); saved_projectors = @(); preview_locked = $false; modules = @{} }
  New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
  Write-TextFile $file ($collection | ConvertTo-Json -Depth 12)
  $fallback = ($Cfg.audio.computerSound -eq 'allSpeakers') -and -not $speakers.Count
  return [pscustomobject]@{ Names = $recorded; Fallback = [bool]$fallback }
}

# While recording: add any speaker that is not in OBS yet (a headset switched on mid-call, or a
# collection OBS loaded from its own saved copy). New sources go to tracks 1 and 3 only; they are
# created hidden and shown after their tracks are set, so they never leak onto the mic track.
# If real speakers get added, the Windows-default fallback source is removed (it would double them).
# Call only while holding the recorder lock and while OBS is on the Call Recorder collection.
function Sync-SpeakerInputs {
  if ($Cfg.audio.computerSound -ne 'allSpeakers') { return @() }
  $active = @(Get-ActiveSpeakers)
  $speakers = @(Select-RecordedSpeakers $active $Cfg.audio.skipSpeakersNamed)
  if (-not $speakers.Count) { return @() }
  $wantIds = @($speakers | ForEach-Object Id)
  $skippedIds = @($active | Where-Object { $wantIds -notcontains $_.Id } | ForEach-Object Id)
  $allInputs = @((Invoke-Obs 'GetInputList').inputs)
  $names = @($allInputs | ForEach-Object { $_.inputName })
  $have = @{}   # healthy speaker sources only: name -> device id
  $removed = @()
  foreach ($in in @($allInputs | Where-Object { $_.inputKind -eq 'wasapi_output_capture' })) {
    $dev = [string](Invoke-Obs 'GetInputSettings' @{ inputName = $in.inputName }).inputSettings.device_id
    if ($skippedIds -contains $dev) {   # e.g. FxSound left in a collection OBS saved earlier: it would double every sound
      [void](Invoke-Obs 'RemoveInput' @{ inputName = $in.inputName }); Write-Log "removed '$($in.inputName)' (skipped device)"; $removed += $in.inputName; continue
    }
    if ($wantIds -contains $dev) {      # a half-added source (hidden, or on the wrong tracks) is removed so it gets added again
      $tr = (Invoke-Obs 'GetInputAudioTracks' @{ inputName = $in.inputName }).inputAudioTracks
      $shown = $false
      try {
        $itemId = (Invoke-Obs 'GetSceneItemId' @{ sceneName = 'Call'; sourceName = $in.inputName }).sceneItemId
        $shown = (Invoke-Obs 'GetSceneItemEnabled' @{ sceneName = 'Call'; sceneItemId = $itemId }).sceneItemEnabled
      } catch { if ($_.Exception.Message -notmatch 'failed: 600 ') { throw } }   # 600 = not in the Call scene: re-add it; any other error (e.g. a timeout) must not remove a working source
      if (-not ($tr.'1' -and -not $tr.'2' -and $tr.'3' -and $shown)) {
        [void](Invoke-Obs 'RemoveInput' @{ inputName = $in.inputName }); Write-Log "removed '$($in.inputName)' (not set up fully; adding it again)"; $removed += $in.inputName; continue
      }
    }
    $have[$in.inputName] = $dev
  }
  $names = @($names | Where-Object { $removed -notcontains $_ })
  $added = @()
  foreach ($s in $speakers) {
    if ($have.Values -contains $s.Id) { continue }
    $name = $Msg.SpeakerSourceName -f $s.Name; $k = 2
    while ($names -contains $name) { $name = ($Msg.SpeakerSourceName -f $s.Name) + " ($k)"; $k++ }
    $item = Invoke-Obs 'CreateInput' @{ sceneName = 'Call'; inputName = $name; inputKind = 'wasapi_output_capture'; inputSettings = @{ device_id = $s.Id }; sceneItemEnabled = $false }
    try {
      [void](Invoke-Obs 'SetInputAudioTracks' @{ inputName = $name; inputAudioTracks = @{ '1' = $true; '2' = $false; '3' = $true; '4' = $false; '5' = $false; '6' = $false } })
      [void](Invoke-Obs 'SetSceneItemEnabled' @{ sceneName = 'Call'; sceneItemId = $item.sceneItemId; sceneItemEnabled = $true })
    } catch {   # never leave a hidden half-made source behind; the next round tries again
      try { [void](Invoke-Obs 'RemoveInput' @{ inputName = $name }) } catch { }
      throw
    }
    $names += $name; $added += $name
  }
  if ($added.Count) {
    foreach ($n in @($have.Keys | Where-Object { $have[$_] -eq 'default' })) { [void](Invoke-Obs 'RemoveInput' @{ inputName = $n }); Write-Log "removed '$n' (real speakers are recorded now)" }
  }
  return $added
}

# True when OBS's client track has no real speaker, only the Windows-default fallback (or nothing).
function Test-OnlyDefaultSpeaker {
  foreach ($in in @((Invoke-Obs 'GetInputList' @{ inputKind = 'wasapi_output_capture' }).inputs)) {
    if ([string](Invoke-Obs 'GetInputSettings' @{ inputName = $in.inputName }).inputSettings.device_id -ne 'default') { return $false }
  }
  return $true
}

function Close-Obs([int]$TimeoutSeconds = $Cfg.obsControl.closeTimeoutSeconds) {
  foreach ($p in Get-Process obs64 -ErrorAction SilentlyContinue) {
    [void][CallRecWin]::CloseObsWindows([uint32]$p.Id)
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) { Write-Log "OBS pid $($p.Id) did not close in time"; return $false }
  }
  return $true
}

# ---------- OBS default profile (OBS remembers the last one used) ----------
$UserIni = Join-Path $ObsAppData 'user.ini'
$ProfileKeys = 'Profile', 'ProfileDir', 'SceneCollection', 'SceneCollectionFile'
function Get-ObsDefaults {
  $text = Get-Content $UserIni -Raw
  $d = @{}
  foreach ($k in $ProfileKeys) { if ($text -match "(?m)^$k=(.*?)\r?$") { $d[$k] = $Matches[1] } }
  return $d
}
function Set-ObsDefaults($Defaults) {
  if (-not $Defaults) { return }
  $text = Get-Content $UserIni -Raw
  foreach ($k in $ProfileKeys) {
    $v = $Defaults.$k
    if ($null -ne $v) { $text = [regex]::Replace($text, "(?m)^$k=.*?(\r?)$", { param($m) "$k=$v$($m.Groups[1].Value)" }) }
  }
  [IO.File]::WriteAllText($UserIni, $text, (New-Object System.Text.UTF8Encoding $true))
}

# ---------- state between Start and Stop ----------
function Save-State($State) { Write-TextFile $StateFile ($State | ConvertTo-Json -Depth 5) }
function Read-State { if (Test-Path $StateFile) { return (Get-Content $StateFile -Raw | ConvertFrom-Json) } return $null }
function Clear-State { if (Test-Path $StateFile) { Remove-Item -LiteralPath $StateFile } }
function Get-ObsProcess { return (Get-Process obs64 -ErrorAction SilentlyContinue | Select-Object -First 1) }
function Read-CurrentState {
  # The saved state, but only if it belongs to the OBS that is running now (or OBS is closed).
  # State from an earlier OBS session that the user since reopened is stale: put the defaults back and drop it.
  $s = Read-State
  if (-not $s) { return $null }
  $p = Get-ObsProcess
  if ($p -and $s.obsPid -and $p.Id -ne [int]$s.obsPid) {
    Write-Log "stale state (OBS pid $($s.obsPid) gone, now $($p.Id)); not applying it to the user's OBS"
    Clear-State
    return $null
  }
  return $s
}

function Get-ToolPath([string]$Name) {
  # Applications only: npm-style installs also put a .ps1 shim on PATH that Start-Process cannot run.
  $c = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
    Sort-Object { if ($_.Source -match '\.(exe|cmd|bat)$') { 0 } else { 1 } } | Select-Object -First 1
  if ($c) { return $c.Source }
  return $null
}

# ---------- one button press at a time ----------
function Enter-RecorderLock([int]$TimeoutSeconds = $Cfg.lockTimeoutSeconds) {
  $script:RecorderMutex = New-Object System.Threading.Mutex($false, 'Local\CallRecorderButtons')
  try { return $script:RecorderMutex.WaitOne($TimeoutSeconds * 1000) }
  catch [System.Threading.AbandonedMutexException] { return $true }   # previous run crashed while holding it
}
function Exit-RecorderLock { if ($script:RecorderMutex) { try { $script:RecorderMutex.ReleaseMutex() } catch { }; $script:RecorderMutex.Dispose(); $script:RecorderMutex = $null } }

# ---------- put OBS back the way the user had it ----------
function Test-IsOurs($Defaults) {
  return ($Defaults -and ($Defaults.Profile -eq $Cfg.obsProfileName -or $Defaults.SceneCollection -eq $Cfg.obsProfileName))
}
function Get-UserDefaults {
  # The user's own OBS default profile right now; if OBS currently remembers OUR profile, fall back to setup's record.
  $d = Get-ObsDefaults
  if (-not (Test-IsOurs $d)) { return $d }
  if (Test-Path $SetupDefaultsFile) { return (Get-Content $SetupDefaultsFile -Raw | ConvertFrom-Json) }
  return $null
}
function Restore-DefaultsIfOurs($Preferred) {
  # Only rewrites user.ini when OBS would otherwise open on the call profile next time.
  if (-not (Test-IsOurs (Get-ObsDefaults))) { return }
  $target = if ($Preferred -and -not (Test-IsOurs $Preferred)) { $Preferred } elseif (Test-Path $SetupDefaultsFile) { Get-Content $SetupDefaultsFile -Raw | ConvertFrom-Json } else { $null }
  if ($target) { Set-ObsDefaults $target; Write-Log "OBS default profile restored to $($target.Profile)" }
}
function Restore-Obs($State) {
  # Returns $true when OBS is back to how the user had it (state can then be cleared).
  if ($State.launchedObs) {
    if ((Test-ObsRunning) -and -not (Close-Obs)) { return $false }
    Restore-DefaultsIfOurs $State.previousDefaults
    return $true
  }
  if (Test-ObsRunning) {
    try {
      $curCollection = (Invoke-Obs 'GetSceneCollectionList').currentSceneCollectionName
      $curProfile = (Invoke-Obs 'GetProfileList').currentProfileName
      if ($curCollection -eq $Cfg.obsProfileName -and $State.previousCollection -and $State.previousCollection -ne $Cfg.obsProfileName) {
        [void](Invoke-Obs 'SetCurrentSceneCollection' @{ sceneCollectionName = $State.previousCollection })
      }
      if ($curProfile -eq $Cfg.obsProfileName -and $State.previousProfile -and $State.previousProfile -ne $Cfg.obsProfileName) {
        [void](Invoke-Obs 'SetCurrentProfile' @{ profileName = $State.previousProfile })
      }
      return $true
    } catch { Write-Log "could not switch OBS back: $($_.Exception.Message)"; return $false }
  }
  Restore-DefaultsIfOurs $State.previousDefaults   # user closed OBS while it was on the call profile
  return $true
}

function Format-Duration([double]$Seconds) {
  $t = [TimeSpan]::FromSeconds([math]::Round($Seconds))
  if ($t.TotalHours -ge 1) { return '{0}:{1:mm\:ss}' -f [int][math]::Floor($t.TotalHours), $t }
  return '{0:mm\:ss}' -f $t
}

function ConvertTo-FilterPath([string]$Path) {
  # A path as an ffmpeg filter option value: forward slashes, quoted, drive colon escaped.
  if ($Path.Contains("'")) { throw "Paths with an apostrophe are not supported by the ffmpeg filter: $Path" }
  return "'" + ($Path -replace '\\', '/' -replace ':', '\:') + "'"
}
