# Manual test: run Start, speak a fake "client" through the speakers with the Windows voice, run Stop.
param([int]$Repeat = 2)
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$t = Get-Date
& $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\start-call.ps1"
"start exit $LASTEXITCODE after {0:N1}s" -f ((Get-Date) - $t).TotalSeconds
Add-Type -AssemblyName System.Speech
$voice = New-Object System.Speech.Synthesis.SpeechSynthesizer
$voice.Rate = 0
$text = "Hi, this is a test client. We need a booking page for our clinic by the fifteenth of January. " +
        "The budget is about two thousand dollars, and please send me the first draft next Monday. "
for ($i = 0; $i -lt $Repeat; $i++) { $voice.Speak($text) }
Start-Sleep -Seconds 2
$t = Get-Date
& $ps -NoProfile -ExecutionPolicy Bypass -File "$scripts\stop-call.ps1"
"stop exit $LASTEXITCODE after {0:N1}s" -f ((Get-Date) - $t).TotalSeconds
