# Security Policy

## Reporting a vulnerability

Please report security issues privately through GitHub's **"Report a vulnerability"** button
(Security tab). Do not open a public issue.

Include what you found, how to reproduce it and the impact you expect. You will receive an
acknowledgement within 5 business days and a status update within 14 days.

## Scope

In scope: the scripts, configuration, tests and documentation in this repository.
Out of scope: OBS Studio, ffmpeg, Whisper models and the Claude Code CLI themselves (report those
to their maintainers), and any third-party call application.

## Supported versions

Only the latest commit on `main` is supported.

## How this repository protects client data and secrets

- Recordings, transcripts and summaries are client data. They are written to `recordings\`, which
  is git-ignored, and a pre-commit hook plus a CI check refuse any media file, transcript, summary
  or credentials file.
- Audio and video never leave the PC. Only the transcript text is sent to Claude for the summary,
  with all of the CLI's tools disabled; the summary can be turned off in `config.json`.
- OBS's local control channel (obs-websocket) is password-protected. The recorder reads the
  password from OBS's own config each time and never prints or logs it. OBS listens on every
  network interface while it is open, so it runs only during a call; a firewall rule blocking
  inbound TCP 4455 is recommended on untrusted networks.
- gitleaks and bandit run before every commit; gitleaks, bandit and Semgrep run in CI.
- Recording laws differ: tell every person on the call that it is recorded.
