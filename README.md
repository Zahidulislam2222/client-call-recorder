# Client Call Recorder

One click records a client call on a Windows PC: the screen, your microphone and the client's
voice, each on its own sound track. After you press Stop it checks the recording, adds a sound
track with both voices at the same loudness, writes a who-said-what transcript on the PC, and
prepares a summary of requests, promises and next steps.

Built for freelancers and small teams who take client calls in Google Meet or WhatsApp Desktop
and lose details afterwards. The audio and video never leave the PC; only the transcript text
is sent to Claude for the summary, and that step can be turned off.

## Daily use

1. **Tell the client the call is recorded** (the Start message reminds you every time). Many US
   states and the EU require every person's consent.
2. Double-click **Start Call Recording** on the desktop. OBS runs hidden next to the clock.
3. Take the call **on this PC** (Google Meet in a browser, or WhatsApp Desktop). A call answered
   on a phone is never on the PC, so it cannot be recorded.
4. After the call, double-click **Stop Call Recording**.
5. A minimized "Call Recorder - processing" window does the checks. When it finishes, the call
   folder opens and a message shows the result.

Shortcut keys: Start `Ctrl+Alt+F9`, Stop `Ctrl+Alt+F10` (set in `config.json`).

## What each call folder contains

`recordings\<date time> call\` inside the project folder:

| File | What it is |
|---|---|
| `recording.mp4` | Screen video plus 4 sound tracks: 1 both voices at the same loudness (plays by default), 2 the original mix, 3 you, 4 client |
| `CHECK.txt` | PASS / QUIET / FAIL for your voice and the client's voice, the screen picture, and how much each voice was turned up or down |
| `transcript.txt` | Who said what, with times |
| `summary.md` | Client requests, promises, open questions, next steps and a follow-up draft |
| `paste-into-claude-for-summary.txt` | Written instead when the automatic summary cannot run: paste it into Claude |
| `processing-log.txt` | What the processing step did |

`recordings\` is git-ignored: recordings are client data and stay on the PC.

## Safety built in

- **One button press at a time:** pressing Start twice, or Start and Stop together, is handled once.
- **OBS already open:** if OBS is recording, streaming or using its virtual camera, Start refuses
  and changes nothing. Otherwise it borrows OBS and Stop gives it back on your own profile.
- **Your own OBS recordings** are never stopped by the Stop button.
- **After a crash** the next Start or Stop puts your normal OBS profile back, and a half-finished
  recording still gets its own call folder.
- **The recording file is only replaced after the new one checks out:** the video and the three
  original sound tracks must hash identical to the original. A file with an unusual track layout
  is never rewritten, and a failed replace puts the original back.

## If something goes wrong

- **OBS shows "Crash Detected":** click **Run in Normal Mode**, then press Start again.
- **CHECK says your voice FAIL:** Windows Settings > Sound > Input: choose the right microphone
  and make sure it is not muted. In the call app, use the Windows default microphone.
- **CHECK says your voice QUIET:** your microphone records you much quieter than the client.
  Sound track 1 already turns you up, so the video is fine. To fix it at the source: Windows
  Settings > System > Sound > More sound settings > Recording > your microphone > Properties >
  Levels > Microphone Boost (+10 or +20 dB), or sit closer. Meet and WhatsApp boost your
  microphone for the other person, so they hear you well even when the raw microphone is quiet.
- **Balanced sound FAILED:** usually the video was open in a player during processing. Close the
  player and run `scripts\process-call.ps1 -CallFolder "<folder>"` again.
- **CHECK says client voice FAIL:** the recorder listens to every speaker that was on (and any that
  turns on during the call), except pass-through devices named in `skipSpeakersNamed` in
  `config.json` (such as FxSound). `logs\recorder.log` lists the speakers used.
- **You install another sound enhancer or virtual mixer** (Voicemeeter, SteelSeries Sonar and
  similar): add its name to `skipSpeakersNamed`, or every sound is recorded twice. Then run
  `tests\speaker-routes.ps1`: it fails when sound is doubled.
- **Stop showed an error:** the video is safe in `recordings\_incoming`. Pressing Stop again
  processes it.
- Headphones give the cleanest "who said what", because the microphone then does not pick up the client.

## Setup

Tested on Windows 11 with [OBS Studio](https://obsproject.com/) 33, `ffmpeg` 9 (8.0 or newer has
the `whisper` filter, if your build includes it), and Python 3.14 with `numpy`
(`pip install -r requirements.txt`). Summaries use the [Claude Code](https://claude.com/claude-code)
CLI and are optional.

1. Put a speech model in `models\` (from huggingface.co/ggerganov/whisper.cpp):
   `ggml-large-v3-turbo-q5_0.bin` (574 MB, best quality), `ggml-small.bin` or `ggml-base.bin`,
   plus the optional silence detector `ggml-silero-v5.1.2.bin`. Set the file name in `config.json`.
2. With OBS closed, run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\setup.ps1
   ```

   It creates the OBS "Call Recorder" profile, turns on OBS's password-protected local control
   channel, and puts the two buttons on the desktop. It never changes your other OBS profiles.
   Run it again after changing `config.json` or your monitor.

## How it works

- `start-call.ps1` starts OBS hidden with the **Call Recorder** profile (or borrows an open OBS).
  Track 2 records the default microphone; track 3 records every active speaker.
- `stop-call.ps1` stops OBS through its local control channel, gives OBS back, moves the file into
  a call folder and starts `process-call.ps1`.
- `process-call.ps1` splits your track and the client's track. `analyze_tracks.py` finds speech
  against each track's own background noise, measures each voice (your level only while the client
  is silent, so speaker echo does not count), and decides PASS / QUIET / FAIL and the gain for
  each side. ffmpeg adds the balanced track (noise reduction on a side boosted 6 dB or more, then a
  limiter) and copies the original tracks untouched. ffmpeg's built-in Whisper transcribes each side
  with the same gain, `merge_transcript.py` merges the two sides, and `claude -p` writes the
  summary with all tools disabled.
- `-KeepOriginal` writes `recording-fixed-sound.mp4` instead of replacing `recording.mp4`, for
  recordings made before the balanced track existed.
- Settings are in `config.json`, message wording in `messages.psd1`, and summary wording in
  `prompts\summary.md`.

## Tests

Automated (no OBS, no sound; also run in CI where marked):
- `python -m unittest discover -s tests -p "test_*.py"`: speech finding, echo, gains (CI).
- `tests\balance-track.ps1`: made-up calls in TEMP: quiet you and loud client, an even call, a file
  locked by a player, re-processing, `-KeepOriginal`, unusual track layouts and a failed fixed copy.
  Exit code = number of failed checks.
- `tests\scene-unit.ps1`: speaker list and OBS scene file checks.

On the PC with OBS (close OBS first; they launch it and play test sounds):
- `tests\fake-call.ps1`: real Start/Stop with a Windows voice playing the client.
- `tests\obs-already-open.ps1`: virtual-camera refusal, borrowing an open OBS and giving it back.
- `tests\edge-cases.ps1`: Stop with nothing running, two Starts at once, leftovers after a crash.
- `tests\speaker-routes.ps1`: a beep straight to one speaker (like WhatsApp) and a hiss to the
  default device (like Meet), each must land on the client track once. `-MidCall`, `-BorrowObs`.

## License

Apache-2.0. See [LICENSE](LICENSE). Security reports: [SECURITY.md](SECURITY.md).
