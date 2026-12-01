"""Decide PASS/FAIL for each side of a call from 16 kHz mono WAV tracks, and how much to turn each side up or down.

A 0.5 s window counts as speech when more than --voice-ratio of its energy sits in the voice band
(--band-low..--band-high Hz), so steady hum or fan noise is not talking, AND it is louder than a threshold.
The threshold is --above-noise dB over the track's own background (its quietest --noise-percentile %), but never lower
than --speech-floor-db and never higher than --speech-db. So a quiet microphone still counts, and the
rule is never stricter than the old fixed --speech-db.
Your speech level is measured only while the client is silent, so client echo picked up by the
microphone (speakers, not headphones) does not count as your voice.

Balance: each side that has speech gets a gain that brings its typical speech level to --target-db
(at most --max-gain-db either way). A side is "quiet" when its speech is below --quiet-db, or more than
--balance-warn-db below the other side.
"""
import argparse
import json
import wave

import numpy as np

WIN = 0.5


def load(path):
    with wave.open(path, "rb") as w:
        sr = w.getframerate()
        x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
    return x, sr


def windows(x, sr, band_low, band_high):
    n = int(sr * WIN)
    freqs = np.fft.rfftfreq(n, 1 / sr)
    band = (freqs >= band_low) & (freqs <= band_high)
    out = []
    for k in range(0, len(x) - n + 1, n):
        seg = x[k:k + n]
        db = float(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-9))
        spec = np.abs(np.fft.rfft(seg * np.hanning(n))) ** 2
        voice_ratio = float(spec[band].sum() / (spec.sum() + 1e-12))
        out.append((db, voice_ratio))
    return out


def side(cells, speech_db, speech_floor_db, above_noise_db, noise_percentile, min_speech, voice_ratio):
    dbs = [db for db, _ in cells]
    noise_db = float(np.percentile(dbs, noise_percentile)) if dbs else -180.0
    threshold = min(speech_db, max(speech_floor_db, noise_db + above_noise_db))
    speech = [db > threshold and ratio > voice_ratio for db, ratio in cells]
    secs = sum(speech) * WIN
    talking = [db for db, s in zip(dbs, speech) if s]
    passed = secs >= min_speech
    return {
        "speech_seconds": float(secs),
        "loudest_db": round(max(dbs, default=-90.0), 1),
        "speech_level_db": round(float(np.median(talking)), 1) if passed else None,
        "noise_db": round(max(noise_db, -120.0), 1),
        "threshold_db": round(threshold, 1),
        "pass": passed,
        "speech": speech,
        "dbs": dbs,
    }


def own_level(s, other, min_speech):
    """Speech level from the windows where only this side talks (echo of the other side left out)."""
    alone = [db for db, me_on, other_on in zip(s["dbs"], s["speech"], other["speech"]) if me_on and not other_on]
    if s["pass"] and len(alone) * WIN >= min_speech:
        s["speech_level_db"] = round(float(np.median(alone)), 1)


def balance(me, cl, target_db, max_gain_db, quiet_db, balance_warn_db):
    """Adds gain_db and quiet to both sides (in place)."""
    for s, other in ((me, cl), (cl, me)):
        level = s["speech_level_db"]
        if level is None:
            s["gain_db"], s["quiet"] = 0.0, False
            continue
        s["gain_db"] = round(float(np.clip(target_db - level, -max_gain_db, max_gain_db)), 1)
        far_below = other["speech_level_db"] is not None and other["speech_level_db"] - level > balance_warn_db
        s["quiet"] = bool(level < quiet_db or far_below)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--me", required=True)
    ap.add_argument("--client", required=True)
    for name in ("--speech-db", "--speech-floor-db", "--above-noise", "--noise-percentile", "--min-speech", "--band-low", "--band-high",
                 "--voice-ratio", "--echo-overlap", "--echo-min-client",
                 "--target-db", "--max-gain-db", "--quiet-db", "--balance-warn-db"):
        ap.add_argument(name, type=float, required=True)   # values come from config.json
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    me_x, sr = load(a.me)
    cl_x, sr2 = load(a.client)
    rule = (a.speech_db, a.speech_floor_db, a.above_noise, a.noise_percentile, a.min_speech, a.voice_ratio)
    me = side(windows(me_x, sr, a.band_low, a.band_high), *rule)
    cl = side(windows(cl_x, sr2, a.band_low, a.band_high), *rule)
    own_level(me, cl, a.min_speech)
    balance(me, cl, a.target_db, a.max_gain_db, a.quiet_db, a.balance_warn_db)

    # Echo: when the client talks, does the mic track also light up most of the time?
    both = sum(1 for m, c in zip(me["speech"], cl["speech"]) if m and c)
    client_talk = sum(cl["speech"])
    echo = client_talk > 0 and client_talk * WIN >= a.echo_min_client and both / client_talk > a.echo_overlap

    for s in (me, cl):
        del s["speech"], s["dbs"]
    result = {"me": me, "client": cl, "echo_warning": bool(echo)}
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1)
    print(json.dumps(result))


if __name__ == "__main__":
    main()
