"""Raw-audio analysis: BPM + musical key detection.

Tries Essentia first (RhythmExtractor2013 for BPM, KeyExtractor for key)
when the essentia-tensorflow package is installed - these are the same
class of algorithm professional tools like Mixed In Key are built on, and
are meaningfully more accurate than a from-scratch librosa implementation,
especially for key detection on tonally ambiguous electronic music.

Falls back to a librosa-based Krumhansl-Schmuckler approach when essentia
isn't installed (or fails on a particular file) - less accurate but
dependency-light, so the app still works without the extra install.

Note: this is only reached for tracks that don't already have BPM/key
tags written by a prior professional analysis - see metadata.py's
read_embedded_analysis and cli.py's handle_analyze, which prefer an
existing tag over re-detecting from scratch.
"""
from __future__ import annotations

import sys

import numpy as np

from .keys import from_note_name, to_camelot

# Krumhansl-Kessler key profiles (relative pitch strength for each key) -
# only used by the librosa fallback path.
_MAJOR_PROFILE = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
_MINOR_PROFILE = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])


def analyze_file(path: str) -> dict:
    """Returns {"bpm": float, "key": {...}, "duration_seconds": float}.

    Raises on unreadable/corrupt files — caller (cli.py) is responsible
    for catching and reporting per-file failures without aborting a whole
    batch.
    """
    try:
        return _analyze_with_essentia(path)
    except ImportError:
        return _analyze_with_librosa(path)
    except Exception as exc:  # noqa: BLE001 - one bad file shouldn't kill the batch
        print(f"warning: essentia analysis failed for {path}, falling back to librosa: {exc}", file=sys.stderr)
        return _analyze_with_librosa(path)


def _analyze_with_essentia(path: str) -> dict:
    import essentia.standard as es  # requires the essentia-tensorflow package

    loader = es.MonoLoader(filename=path)
    audio = loader()
    sample_rate = loader.paramValue("sampleRate")
    duration_seconds = len(audio) / sample_rate

    bpm, _beats, _confidence, _estimates, _intervals = es.RhythmExtractor2013(method="multifeature")(audio)

    key_name, scale, _strength = es.KeyExtractor()(audio)
    camelot = from_note_name(key_name, scale == "major")
    if camelot is None:
        raise ValueError(f"unrecognized key from essentia: {key_name} {scale}")

    return {
        "bpm": round(float(bpm), 2),
        "key": camelot,
        "duration_seconds": round(float(duration_seconds), 1),
    }


def _analyze_with_librosa(path: str) -> dict:
    import librosa  # imported lazily so essentia-only environments don't need it either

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
