# CLAUDE.md — Client Call Recorder

Windows tool that records the owner's client calls (OBS + ffmpeg + Python) and turns them into a checked
recording, transcript and summary. Usage is in `README.md`. Public repo: github.com/Zahidulislam2222/client-call-recorder.

Layout: code at the project root; client recordings in `recordings\` (git-ignored, never committed;
a pre-commit hook and CI refuse media, transcripts, summaries and credentials).
`AGENTS.md` holds the same rules for other agents; keep the two in sync.

## Commands
- Setup or re-apply config (OBS must be closed): `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\setup.ps1`
- Edge cases (run with OBS closed): `powershell -NoProfile -ExecutionPolicy Bypass -File tests\edge-cases.ps1`
- Fake end-to-end call: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\fake-call.ps1`
- OBS-already-open check: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\obs-already-open.ps1`
- Speaker capture (plays a beep and hiss; OBS closed): `powershell -NoProfile -ExecutionPolicy Bypass -File tests\speaker-routes.ps1` (also `-MidCall`, `-BorrowObs`)
- Speaker/scene unit checks (OBS closed): `powershell -NoProfile -ExecutionPolicy Bypass -File tests\scene-unit.ps1`
- Balanced sound + checks on made-up calls (no OBS, no sound): `powershell -NoProfile -ExecutionPolicy Bypass -File tests\balance-track.ps1` and `python -m unittest discover -s tests -p "test_*.py"`
- Add the balanced track to an old call without touching its file: `scripts\process-call.ps1 -CallFolder "<folder>" -KeepOriginal`
- Re-process one call without pop-ups: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\process-call.ps1 -CallFolder "<folder>" -Quiet`
- Security: `bandit -q -ll -r scripts tests` and `gitleaks git .` (pre-commit runs both; CI adds Semgrep)
- Hooks once per clone: `pre-commit install`

## Rules
- Target Windows PowerShell 5.1, because desktop shortcuts start it. Avoid the variable `$args`,
  empty native arguments, try-as-expression and BOMs in OBS JSON files. Use `Write-TextFile`.
- Python uses only the standard library plus numpy. Shell out to ffmpeg from PowerShell, not
  from Python; the global security hook blocks `subprocess`.
- Every changeable value belongs in `config.json`, pop-up wording in `messages.psd1`, and summary
  wording in `prompts\summary.md`.
- Start and Stop hold the `Local\CallRecorderButtons` lock and save `state.json` BEFORE changing
  OBS. Clear the state only when `Restore-Obs` confirms OBS is back.
- Re-run the NON-quiet Start/Stop path (`tests\fake-call.ps1`) after every change; `-Quiet` exists for tests only.
- The client track records every active speaker except pass-through devices in `skipSpeakersNamed`;
  `watch-speakers.ps1` adds speakers that appear mid-call. Single results from functions must be
  wrapped in `@()` before `.Count` (PowerShell 5.1 unrolls them).
- Never print or log the obs-websocket password. It lives in OBS's config and in the git-ignored
  `CREDENTIALS.md`.
- Never change the owner's other OBS profiles. Restore `user.ini` defaults after any test that
  launches OBS with `--profile`.
- Never force-kill OBS. That triggers its "Crash Detected" prompt on the next start. Use `Close-Obs`.
- Recordings are client data: they stay in `recordings\`, out of git, and only leave the PC as a
  transcript sent to Claude when the summary is enabled. Never name a client or quote a call in
  code, commits, tests or public documents.
- Ask the owner before downloading models, enabling paid features or changing firewall rules
  (global Rules 5/22).

## Project documents (global Rule 25)
| Role | Owner |
|---|---|
| Requirements | `PROJECT-DOSSIER.md` section 2 |
| Architecture | `PROJECT-DOSSIER.md` section 3 |
| Design | Not applicable: no app UI; the only screens are Windows message boxes, worded in `messages.psd1` |
| Memory | `memory/` |
| Rules | this file and `AGENTS.md` |
| Tracker | `TASKS.md` |

Private and git-ignored: `memory/`, `study/`, `PROJECT-DOSSIER.md`, `TASKS.md`, `CREDENTIALS.md`,
`my-project-view/` (public Google Doc source and PDF; locked unless the owner asks for a Doc update).
