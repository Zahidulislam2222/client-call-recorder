"""Merge the two whisper outputs (me / client) into one time-ordered transcript with speaker labels.

ffmpeg's whisper filter (format=json) writes one JSON object per segment per line:
{"start": <ms>, "end": <ms>, "text": "..."}. A JSON array of such objects is accepted as well.
"""
import argparse
import json
import os
import re
import sys

LINE_RE = re.compile(r'^\{\s*"start"\s*:\s*(\d+)\s*,\s*"end"\s*:\s*(\d+)\s*,\s*"text"\s*:\s*"(.*)"\s*\}\s*,?$')


def read_segments(path, speaker):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8", errors="replace") as f:
        raw = f.read().strip()
    if not raw:
        return []
    items = []
    if raw.startswith("["):
        try:
            items = json.loads(raw)
        except ValueError:
            items = []
    if not items:
        for line in raw.splitlines():
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                items.append(json.loads(line))
            except ValueError:
                m = LINE_RE.match(line)   # text with unescaped quotes: take what is between the markers
                if m:
                    items.append({"start": m.group(1), "text": m.group(3)})
                else:
                    print(f"skipped unreadable line in {os.path.basename(path)}: {line[:80]}")
    segs = []
    for it in items:
        text = str(it.get("text", "")).strip()
        if text:
            segs.append((float(it.get("start", 0)), speaker, text))
    return segs


def stamp(ms):
    s = int(ms // 1000)
    return f"{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60:02d}:{s % 60:02d}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--me", required=True)
    ap.add_argument("--client", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    segs = sorted(read_segments(a.me, "Me") + read_segments(a.client, "Client"), key=lambda s: s[0])
    if not segs:
        print("no speech segments found")
        sys.exit(3)
    lines, last = [], None
    for start, who, text in segs:
        if who == last:
            lines[-1] += " " + text   # same speaker keeps talking: one paragraph
        else:
            lines.append(f"[{stamp(start)}] {who}: {text}")
            last = who
    with open(a.out, "w", encoding="utf-8") as f:
        f.write("\n\n".join(lines) + "\n")
    print(f"{len(segs)} segments -> {a.out}")


if __name__ == "__main__":
    main()
