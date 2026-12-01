#!/usr/bin/env python3
"""Check the real recorded files, not just the recorder's return status."""
import array
import json
import math
import pathlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
results = {}
for suffix in ("wav", "mkv"):
    for mode in ("mono", "stereo"):
        path = root / f"{mode}.{suffix}"
        assert path.is_file(), f"Missing recording: {path}"
        meta = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
            "stream=channels,sample_rate,codec_name", "-of", "json", str(path)
        ]))["streams"][0]
        channels = meta["channels"]
        assert channels == (2 if mode == "stereo" else 1), (path, meta)
        raw = subprocess.check_output([
            "ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0",
            "-ar", "8000", "-f", "f32le", "-"
        ])
        samples = array.array("f", raw)
        duration = len(samples) / (8000 * channels)
        print(f"{path.name}: {duration:.3f}s, {channels} channel(s), {meta}", flush=True)
        assert len(samples) >= 8000 * channels * 3, f"Recording too short: {path} ({duration:.3f}s)"
        # Discard startup and stop transients; inspect three seconds of stable audio.
        samples = samples[4000*channels:28000*channels]
        def amplitude(x, hz):
            n = len(x)
            real = sum(v * math.cos(2 * math.pi * hz * i / 8000) for i, v in enumerate(x))
            imag = sum(v * math.sin(2 * math.pi * hz * i / 8000) for i, v in enumerate(x))
            return 2 * math.hypot(real, imag) / n
        values = [[amplitude(samples[c::channels], hz) for hz in (400, 900)] for c in range(channels)]
        if mode == "stereo":
            assert values[0][0] > 0.005 and values[1][1] > 0.005, (path, values)
            left = 20 * math.log10(values[0][0] / max(values[0][1], 1e-10))
            right = 20 * math.log10(values[1][1] / max(values[1][0], 1e-10))
            assert min(left, right) >= 10, (path, left, right, values)
            meta["isolation_dB"] = [round(left, 2), round(right, 2)]
        else:
            assert min(values[0]) > 0.005, (path, values)
        meta["tone_amplitudes_400_900_Hz"] = values
        results[path.name] = meta
print(json.dumps(results, indent=2))
(root / "audio-verification.json").write_text(json.dumps(results, indent=2) + "\n")
