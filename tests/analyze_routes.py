"""Check one track of a speaker-routes test recording.

The test plays a 1 kHz tone straight to a real speaker (like WhatsApp does) and a known noise
burst to the Windows default device (like Chrome/Meet). It works even with other sound playing
(music, a video), because it looks for those exact signals:
- tone: a narrow 1 kHz peak far above that band's usual level;
- noise: cross-correlation with the exact noise samples (--noise-ref). One strong match means it
  was recorded; a second match a few ms away means it was recorded twice (from two devices).
"""
import argparse
import json
import sys
import wave

import numpy as np


def load(path):
    with wave.open(path) as w:
        rate = w.getframerate()
        data = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float64) / 32768
    return data, rate


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--client', required=True, help='16-bit mono WAV of the track to check')
    ap.add_argument('--noise-ref', required=True, help='16-bit mono WAV of the noise the test played')
    ap.add_argument('--min-seconds', type=float, default=1.5)
    ap.add_argument('--min-match', type=float, default=0.1, help='noise match strength needed (0-1)')
    ap.add_argument('--max-double', type=float, default=0.25, help='second match / first match allowed')
    ap.add_argument('--presence-only', action='store_true',
                    help='mixed track: the mic hears the speakers too, so only check that both sounds are there')
    a = ap.parse_args()

    x, rate = load(a.client)
    ref, ref_rate = load(a.noise_ref)
    if ref_rate != rate:
        sys.exit('sample rates differ')

    # ---- tone: 50 ms frames, 20 Hz bins; the 1 kHz bin must stand 20 dB above its usual level ----
    hop = rate // 20
    n = len(x) // hop
    frames = x[: n * hop].reshape(n, hop)
    spec = np.abs(np.fft.rfft(frames * np.hanning(hop), axis=1)) ** 2
    freqs = np.fft.rfftfreq(hop, 1 / rate)
    band_db = 10 * np.log10(spec[:, (freqs > 985) & (freqs < 1015)].sum(axis=1) + 1e-20)
    side_db = 10 * np.log10(spec[:, ((freqs > 700) & (freqs < 940)) | ((freqs > 1060) & (freqs < 1300))].mean(axis=1) + 1e-20)
    # loud, far above its usual level, and narrow (noise or speech lift the side bands too)
    is_tone = (band_db > np.median(band_db) + 20) & (band_db > 10 * np.log10(hop * hop * 1e-5)) & (band_db > side_db + 12)
    tone_seconds = float(is_tone.sum()) / 20

    # ---- noise: normalized cross-correlation with the exact samples ----
    size = 1 << int(np.ceil(np.log2(len(x) + len(ref))))
    xc = np.fft.irfft(np.fft.rfft(x, size) * np.conj(np.fft.rfft(ref, size)), size)[: len(x)]
    energy = np.concatenate(([0.0], np.cumsum(x ** 2)))
    idx = np.arange(len(x))
    win = np.maximum(energy[np.minimum(idx + len(ref), len(x))] - energy[idx], 0)
    ref_energy = np.sum(ref ** 2)
    # windows of (near) digital silence would divide by ~0: only score windows with real sound in them
    ncc = np.where(win > 1e-4 * ref_energy, np.abs(xc) / (np.sqrt(win * ref_energy) + 1e-20), 0.0)
    peak = int(np.argmax(ncc))
    match = float(ncc[peak])
    lo, hi = max(0, peak - int(0.4 * rate)), min(len(ncc), peak + int(0.4 * rate))
    near = ncc[lo:hi].copy()
    centre = peak - lo
    near[max(0, centre - int(0.002 * rate)): centre + int(0.002 * rate)] = 0
    second = float(near.max()) if len(near) else 0.0
    double_ratio = second / match if match > 0 else 0.0

    result = {
        'tone_seconds_from_real_speaker': round(tone_seconds, 2),
        'noise_match_strength': round(match, 3),
        'noise_second_copy_ratio': round(double_ratio, 3),
        'tone_pass': bool(tone_seconds >= a.min_seconds),
        'noise_pass': bool(match >= a.min_match),
    }
    if a.presence_only:
        result['PASS'] = bool(result['tone_pass'] and result['noise_pass'])
    else:
        result['no_double_pass'] = bool(double_ratio < a.max_double)
        result['PASS'] = bool(result['tone_pass'] and result['noise_pass'] and result['no_double_pass'])
    print(json.dumps(result, indent=1))
    sys.exit(0 if result['PASS'] else 1)


if __name__ == '__main__':
    main()
