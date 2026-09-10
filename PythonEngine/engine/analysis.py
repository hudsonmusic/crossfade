"""Raw-audio analysis: BPM + musical key detection.

Uses librosa for beat tracking and a Krumhansl-Schmuckler-style key
detection over the chroma profile. This is the fallback path used when a
track isn't already analyzed in Rekordbox (see rekordbox_import.py) or
when the user points the app straight at a folder of files.

These are well-established, reasonably reliable techniques — expect BPM to
be very accurate and key detection to be right most but not all of the
time (key detection from raw audio is inherently a bit fuzzy, especially
for tracks with ambiguous tonality — a lot of minimal/tech house is close
to atonal). Cross-checking against Rekordbox/Mixed In Key's own analysis
where available is worth doing before fully trusting this on its own.
"""
from __future__ import annotations

import numpy as np

from .keys import to_camelot

# Krumhansl-Kessler key profiles (relative pitch strength for each key).
_MAJOR_PROFILE = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
_MINOR_PROFILE = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])


def analyze_file(path: str) -> dict:
    """Returns {"bpm": float, "key": {...}, "duration_seconds": float}.

    Raises on unreadable/corrupt files — caller (cli.py) is responsible
    for catching and reporting per-file failures without aborting a whole
    batch.
    """
    import librosa  # imported lazily so `cli.py --help`-style usage doesn't require it

    y, sr = librosa.load(path, sr=22050, mono=True)
    duration_seconds = float(librosa.get_duration(y=y, sr=sr))

    tempo, _ = librosa.beat.beat_track(y=y, sr=sr)
    bpm = float(tempo) if np.isscalar(tempo) else float(tempo[0])

    chroma = librosa.feature.chroma_cqt(y=y, sr=sr)
    chroma_mean = chroma.mean(axis=1)
    chroma_mean = chroma_mean / (chroma_mean.sum() + 1e-9)

    best_score = -np.inf
    best_pitch_class = 0
    best_is_major = True
    for shift in range(12):
        major_corr = np.corrcoef(np.roll(chroma_mean, shift), _MAJOR_PROFILE)[0, 1]
        minor_corr = np.corrcoef(np.roll(chroma_mean, shift), _MINOR_PROFILE)[0, 1]
        if major_corr > best_score:
            best_score, best_pitch_class, best_is_major = major_corr, shift, True
        if minor_corr > best_score:
            best_score, best_pitch_class, best_is_major = minor_corr, shift, False

    return {
        "bpm": round(bpm, 2),
        "key": to_camelot(best_pitch_class, best_is_major),
        "duration_seconds": round(duration_seconds, 1),
    }
