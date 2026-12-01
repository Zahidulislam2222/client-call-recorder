"""Unit checks for scripts/analyze_tracks.py on made-up signals (no real calls).

Run:  python -m unittest discover -s tests -p "test_*.py"   (from the project folder)
"""
import json
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))
import analyze_tracks as at  # noqa: E402

SR = 16000
RNG = np.random.default_rng(7)

# Read from config.json, so the tests check the real settings.
with open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "config.json"), encoding="utf-8") as _f:
    _C = json.load(_f)
_ch, _b = _C["checks"], _C["balance"]
CFG = dict(speech_db=_ch["speechDb"], speech_floor_db=_ch["speechFloorDb"], above_noise_db=_ch["aboveNoiseDb"],
           noise_percentile=_ch["noisePercentile"], min_speech=_ch["minSpeechSeconds"],
           band_low=_ch["voiceBandHz"][0], band_high=_ch["voiceBandHz"][1], voice_ratio=_ch["voiceRatio"])
BAL = dict(target_db=_b["targetSpeechDb"], max_gain_db=_b["maxGainDb"], quiet_db=_ch["quietSpeechDb"],
           balance_warn_db=_ch["balanceWarnDb"])


def db_to_amp(db):
    return 10 ** (db / 20)


def voice_band_noise(seconds, rms_db):
    """Noise filtered to 300-3000 Hz: looks like talking to the voice-band test."""
    n = int(seconds * SR)
    spec = np.fft.rfft(RNG.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / SR)
    spec[(f < 300) | (f > 3000)] = 0
    x = np.fft.irfft(spec, n)
    return x / np.sqrt(np.mean(x ** 2)) * db_to_amp(rms_db)


def white(seconds, rms_db):
    return RNG.standard_normal(int(seconds * SR)) * db_to_amp(rms_db)


def talk(seconds, speech_db, floor_db, on=1.0, off=1.0):
    """Bursts of 'speech' (on s talking, off s pause) over a constant noise floor."""
    x = white(seconds, floor_db) if floor_db is not None else np.zeros(int(seconds * SR))
    period = on + off
    t = 0.0
    while t + on <= seconds:
        a, b = int(t * SR), int((t + on) * SR)
        x[a:b] += voice_band_noise(on, speech_db)
        t += period
    return x.astype(np.float32)


def analyze(x):
    return at.side(at.windows(x, SR, CFG["band_low"], CFG["band_high"]), CFG["speech_db"],
                   CFG["speech_floor_db"], CFG["above_noise_db"], CFG["noise_percentile"], CFG["min_speech"],
                   CFG["voice_ratio"])


class SpeechDetection(unittest.TestCase):
    def test_quiet_mic_speech_is_heard(self):
        # The real 2 Dec call: voice around -42 dB over a -58 dB mic hiss. The old -45 dB rule missed most of it.
        s = analyze(talk(60, -42, -58))
        self.assertGreaterEqual(s["speech_seconds"], 25)
        self.assertTrue(s["pass"])

    def test_loud_speech_still_heard(self):
        s = analyze(talk(30, -16, None))
        self.assertGreaterEqual(s["speech_seconds"], 13)

    def test_nonstop_talking_is_not_mistaken_for_noise(self):
        # Noise floor estimate = the talking itself; the threshold must still sit below it.
        s = analyze(talk(30, -20, None, on=30, off=0))
        self.assertGreaterEqual(s["speech_seconds"], 28)

    def test_digital_silence_fails(self):
        s = analyze(np.zeros(30 * SR, dtype=np.float32))
        self.assertEqual(s["speech_seconds"], 0)
        self.assertFalse(s["pass"])

    def test_steady_fan_noise_is_not_speech(self):
        s = analyze(white(30, -40).astype(np.float32))
        self.assertLess(s["speech_seconds"], CFG["min_speech"])
        self.assertFalse(s["pass"])

    def test_hiss_only_mic_fails(self):
        s = analyze(white(30, -58).astype(np.float32))
        self.assertFalse(s["pass"])

    def test_speech_level_reported(self):
        s = analyze(talk(30, -30, -60))
        self.assertAlmostEqual(s["speech_level_db"], -30, delta=2)


class EchoLeftOut(unittest.TestCase):
    def test_client_echo_on_mic_does_not_set_my_level(self):
        # Mic: my voice at -42 dB on even seconds, client echo at -30 dB on odd seconds (speakers).
        mine = talk(60, -42, -58)
        echo = np.roll(talk(60, -30, None), SR)          # echo sits in my pauses
        cl = analyze(np.roll(talk(60, -16, None), SR))   # client talks in my pauses
        me = analyze((mine + echo).astype(np.float32))
        at.own_level(me, cl, CFG["min_speech"])
        self.assertAlmostEqual(me["speech_level_db"], -42, delta=2)


class Balance(unittest.TestCase):
    def bal(self, me, cl):
        at.balance(me, cl, **BAL)
        return me, cl

    def test_quiet_me_gets_boosted_and_flagged(self):
        me, cl = self.bal(analyze(talk(60, -42, -58)), analyze(talk(60, -16, None)))
        self.assertAlmostEqual(me["gain_db"], 22, delta=2.5)
        self.assertAlmostEqual(cl["gain_db"], -4, delta=2.5)   # a loud side is turned down a little
        self.assertTrue(me["quiet"])
        self.assertFalse(cl["quiet"])

    def test_even_call_is_not_flagged(self):
        me, cl = self.bal(analyze(talk(30, -22, -65)), analyze(talk(30, -18, None)))
        self.assertFalse(me["quiet"])
        self.assertFalse(cl["quiet"])
        self.assertLess(abs((me["speech_level_db"] + me["gain_db"]) - (cl["speech_level_db"] + cl["gain_db"])), 1)

    def test_gain_is_capped(self):
        me, _ = self.bal(analyze(talk(30, -55, -75)), analyze(talk(30, -16, None)))
        self.assertLessEqual(me["gain_db"], BAL["max_gain_db"])

    def test_missing_side_gets_no_gain(self):
        me, cl = self.bal(analyze(talk(30, -20, -65)), analyze(np.zeros(30 * SR, dtype=np.float32)))
        self.assertEqual(cl["gain_db"], 0)
        self.assertFalse(cl["quiet"])   # missing is reported as FAIL, not as quiet
        self.assertFalse(me["quiet"])   # no client voice to compare with


if __name__ == "__main__":
    unittest.main()
