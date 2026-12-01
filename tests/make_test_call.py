"""Test helper (no real calls): make fake call sound, or measure the two voices in a balanced track.

make:     python make_test_call.py make --out-dir D --me-db -42 --me-floor -58 --client-db -16 --seconds 20
          writes me.wav, client.wav, mix.wav (48 kHz mono). Every 2 s: "me" talks 0.0-0.9 s, "client" 1.0-1.9 s.
measure:  python make_test_call.py measure --wav balanced.wav
          prints {"me_db": .., "client_db": ..}: median loudness of the middle of each talker's turns.
"""
import argparse
import json
import os
import wave

import numpy as np

SR = 48000
PERIOD = 2.0
RNG = np.random.default_rng(11)


def voice_band_noise(n, rms_db):
    spec = np.fft.rfft(RNG.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / SR)
    spec[(f < 300) | (f > 3000)] = 0
    x = np.fft.irfft(spec, n)
    return x / np.sqrt(np.mean(x ** 2)) * 10 ** (rms_db / 20)


def turns(seconds, start, length, rms_db):
    x = np.zeros(int(seconds * SR))
    t = 0.0
    while t + PERIOD <= seconds + 1e-9:
        a, b = int((t + start) * SR), int((t + start + length) * SR)
        x[a:b] += voice_band_noise(b - a, rms_db)
        t += PERIOD
    return x


def write(path, x):
    pcm = (np.clip(x, -1, 1) * 32767).astype(np.int16)
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())


def make(a):
    me = turns(a.seconds, 0.0, 0.9, a.me_db)
    if a.me_floor is not None:
        me += RNG.standard_normal(len(me)) * 10 ** (a.me_floor / 20)
    cl = turns(a.seconds, 1.0, 0.9, a.client_db)
    os.makedirs(a.out_dir, exist_ok=True)
    write(os.path.join(a.out_dir, "me.wav"), me)
    write(os.path.join(a.out_dir, "client.wav"), cl)
    write(os.path.join(a.out_dir, "mix.wav"), me + cl)


def measure(a):
    with wave.open(a.wav, "rb") as w:
        sr, ch = w.getframerate(), w.getnchannels()
        x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
    x = x[::ch]
    seconds = len(x) / sr

    def level(start):
        vals = []
        t = 0.0
        while t + PERIOD <= seconds + 1e-9:
            seg = x[int((t + start + 0.2) * sr):int((t + start + 0.7) * sr)]
            if len(seg):
                vals.append(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-9))
            t += PERIOD
        return round(float(np.median(vals)), 1)

    print(json.dumps({"me_db": level(0.0), "client_db": level(1.0)}))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("make")
    m.add_argument("--out-dir", required=True)
    m.add_argument("--me-db", type=float, required=True)
    m.add_argument("--me-floor", type=float)
    m.add_argument("--client-db", type=float, required=True)
    m.add_argument("--seconds", type=float, default=20)
    s = sub.add_parser("measure")
    s.add_argument("--wav", required=True)
    a = ap.parse_args()
    make(a) if a.cmd == "make" else measure(a)


if __name__ == "__main__":
    main()
