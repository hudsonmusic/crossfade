"""'Vibe' feature extraction.

This is the fuzziest, least certain part of the system, and the piece
most likely to need real-world calibration against your own ears. It
currently produces four hand-picked DSP descriptors rather than a genre
classifier — the goal isn't to *label* a track ("afro house"), it's to
place it in a continuous space where genre-adjacent tracks land close
together, so the sequencer can avoid jarring vibe jumps without needing
to know genre names at all.

Descriptors (each normalized-ish to roughly 0..1 via heuristics that will
need real tuning against a real library):

- energy: overall loudness/dynamic intensity (RMS-based)
- percussiveness: how much of the signal is percussive vs. tonal/harmonic
  (via harmonic-percussive source separation), plus onset density
- density: how "full"/layered the arrangement is — proxied by spectral
  flatness/bandwidth; low density reads as more minimal/stripped-back
- brightness: spectral centroid — low = dark/deep, high = bright/airy

Next step once this is being used for real: have the app let you tag
a handful of tracks with genre labels you actually use, then check
whether tracks with the same label cluster together in this feature
space. If they don't, this is the file to revisit — likely by adding an
embedding-based similarity (CLAP/MusicNN) alongside or instead of these
hand-picked features.
"""
from __future__ import annotations

import numpy as np


def _normalize(value: float, low: float, high: float) -> float:
    if high <= low:
        return 0.5
    return float(np.clip((value - low) / (high - low), 0.0, 1.0))


def extract_vibe(path: str) -> dict:
    """Returns {"energy": float, "percussiveness": float, "density": float, "brightness": float}."""
    import librosa

    y, sr = librosa.load(path, sr=22050, mono=True)

    rms = librosa.feature.rms(y=y)[0]
    energy = _normalize(float(np.mean(rms)), 0.0, 0.35)

    y_harmonic, y_percussive = librosa.effects.hpss(y)
    percussive_ratio = float(np.sum(y_percussive**2) / (np.sum(y**2) + 1e-9))
    onset_env = librosa.onset.onset_strength(y=y, sr=sr)
    onset_rate = float(np.mean(onset_env))
    percussiveness = _normalize(0.6 * percussive_ratio + 0.4 * _normalize(onset_rate, 0.0, 3.0), 0.0, 1.0)

    flatness = float(np.mean(librosa.feature.spectral_flatness(y=y)))
    density = _normalize(flatness, 0.0, 0.15)

    centroid = float(np.mean(librosa.feature.spectral_centroid(y=y, sr=sr)))
    brightness = _normalize(centroid, 800.0, 5000.0)

    return {
        "energy": round(energy, 3),
        "percussiveness": round(percussiveness, 3),
        "density": round(density, 3),
        "brightness": round(brightness, 3),
    }
