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


_SAMPLE_RATE = 22050
_SEGMENT_SECONDS = 20.0
_SEGMENT_POSITIONS = (0.2, 0.5, 0.8)

# Fast harmonic/percussive separation settings and calibration - see
# _percussive_ratio. Calibrated against librosa.effects.hpss (defaults)
# on 29 real library tracks: Pearson 0.97, mean abs error 0.016.
_HPSS_N_FFT = 1024
_HPSS_HOP = 1024
_HPSS_KERNEL = 15
_HPSS_CAL_SLOPE = 1.061
_HPSS_CAL_INTERCEPT = -0.032


def _load_body(path: str):
    """Mono audio at _SAMPLE_RATE: three 20s segments (at 20% / 50% / 80%
    of the track) instead of the whole file, or the whole file for short
    tracks (< ~90s). Describes the body of the track rather than its
    quiet mix-in/mix-out sections; measured against full-track analysis
    on a real library, mean difference 0.02-0.07 per descriptor.

    SPEED: reads the segments with soundfile directly (seek + read, ~0.05s)
    and resamples with soxr medium quality (~4ms). librosa.load's default
    high-quality resampler was ~0.5s/track on its own. (soxr quick/low
    quality were no faster but let aliasing through, inflating density by
    ~0.16 and brightness by ~0.06 - medium matches the original closely.)
    """
    import librosa
    import soundfile as sf

    try:
        f = sf.SoundFile(path)
    except Exception:
        # soundfile can't decode AAC/M4A, or a file whose extension lies
        # about its format (e.g. an M4A named .mp3). Essentia's decoder
        # sniffs the real format.
        return _load_body_fallback(path)
    with f:
        native_sr = f.samplerate
        total = f.frames
        seg = int(_SEGMENT_SECONDS * native_sr)
        if total <= len(_SEGMENT_POSITIONS) * seg * 1.5:
            y = f.read(dtype="float32", always_2d=True)
        else:
            parts = []
            for pos in _SEGMENT_POSITIONS:
                f.seek(max(0, int(total * pos) - seg // 2))
                parts.append(f.read(seg, dtype="float32", always_2d=True))
            y = np.concatenate(parts)
    y = y.mean(axis=1)
    if native_sr != _SAMPLE_RATE:
        y = librosa.resample(y, orig_sr=native_sr, target_sr=_SAMPLE_RATE, res_type="soxr_mq")
    return y, _SAMPLE_RATE


def _load_body_fallback(path: str):
    """Same segments as _load_body, decoded with Essentia (ffmpeg)."""
    import librosa
    import essentia.standard as es

    audio, native_sr, *_ = es.AudioLoader(filename=path)()
    native_sr = int(native_sr)
    y = np.asarray(audio, dtype=np.float32).mean(axis=1)
    total = len(y)
    seg = int(_SEGMENT_SECONDS * native_sr)
    if total > len(_SEGMENT_POSITIONS) * seg * 1.5:
        parts = []
        for pos in _SEGMENT_POSITIONS:
            start = max(0, int(total * pos) - seg // 2)
            parts.append(y[start:start + seg])
        y = np.concatenate(parts)
    if native_sr != _SAMPLE_RATE:
        y = librosa.resample(y, orig_sr=native_sr, target_sr=_SAMPLE_RATE, res_type="soxr_mq")
    return y, _SAMPLE_RATE


def _percussive_ratio(y) -> float:
    """Share of spectral energy that's percussive (harmonic/percussive
    source separation, soft masks, power 2 - same method as
    librosa.effects.hpss).

    SPEED: this was ~1.8s of the ~2s per track. librosa.effects.hpss
    median-filters a 2048-point/512-hop spectrogram with 31-wide kernels
    and then inverts both halves back to audio. Here: the energy ratio is
    taken straight from the masked magnitude spectrogram (no inverse
    STFT), on a coarser 1024/1024 spectrogram with 15-wide kernels (same
    time span) - ~8x faster. The coarser grid reads systematically higher,
    so it's linearly calibrated back onto the original scale.
    """
    import librosa
    import scipy.ndimage as nd

    S = np.abs(librosa.stft(y, n_fft=_HPSS_N_FFT, hop_length=_HPSS_HOP)).astype(np.float32)
    harmonic = nd.median_filter(S, size=(1, _HPSS_KERNEL), mode="reflect")
    percussive = nd.median_filter(S, size=(_HPSS_KERNEL, 1), mode="reflect")
    mask = percussive**2 / (harmonic**2 + percussive**2 + 1e-12)
    raw = float(np.sum((S * mask) ** 2) / (np.sum(S**2) + 1e-12))
    return float(np.clip(_HPSS_CAL_SLOPE * raw + _HPSS_CAL_INTERCEPT, 0.0, 1.0))


def extract_vibe(path: str) -> dict:
    """Returns {"energy": float, "percussiveness": float, "density": float, "brightness": float}."""
    y, sr = _load_body(path)
    return _vibe_from_audio(y, sr)


def _analyze_audio(y, sr: int, with_embedding: bool):
    """(vibe, embedding-or-None) from one decode of the track body."""
    vibe = _vibe_from_audio(y, sr)
    embedding = None
    if with_embedding:
        from . import similarity

        try:
            embedding = similarity.embed(y, sr)
        except Exception as exc:  # noqa: BLE001 - vibe is still useful on its own
            import sys

            print(f"warning: embedding failed: {exc}", file=sys.stderr)
    return vibe, embedding


def _vibe_from_audio(y, sr: int) -> dict:
    import librosa

    rms = librosa.feature.rms(y=y)[0]
    energy = _normalize(float(np.mean(rms)), 0.0, 0.35)

    percussive_ratio = _percussive_ratio(y)
    onset_env = librosa.onset.onset_strength(y=y, sr=sr)
    onset_rate = float(np.mean(onset_env))
    percussiveness = _normalize(0.6 * percussive_ratio + 0.4 * _normalize(onset_rate, 0.0, 3.0), 0.0, 1.0)

    flatness = float(np.mean(librosa.feature.spectral_flatness(y=y)))
    density = _normalize(flatness, 0.0, 0.15)

    centroid = float(np.mean(librosa.feature.spectral_centroid(y=y, sr=sr)))
    brightness = _normalize(centroid, 800.0, 5000.0)

    return _rounded(energy, percussiveness, density, brightness)


def _load_via_afconvert(path: str):
    """Fallback decoder for files libsndfile can't open (seen on real
    libraries: some MP3s fail with "bad data offset", typically odd ID3
    tags). macOS's own decoder (afconvert, always present) is much more
    forgiving: decode to a temp mono WAV at the analysis rate, then load
    the same sections from that."""
    import os
    import subprocess
    import tempfile

    fd, wav = tempfile.mkstemp(prefix="crossfade-", suffix=".wav")
    os.close(fd)
    try:
        subprocess.run(
            ["/usr/bin/afconvert", "-f", "WAVE", "-d", f"LEI16@{_SAMPLE_RATE}", "-c", "1", path, wav],
            check=True,
            capture_output=True,
            timeout=120,
        )
        return _load_body(wav)
    finally:
        os.unlink(wav)


def analyze_track_safe(path: str, with_embedding: bool = True, with_vibe: bool = True):
    """(path, vibe, embedding, error) - for process pools, where one
    undecodable file must not take down the whole batch."""
    try:
        try:
            y, sr = _load_body(path)
        except Exception as first:  # noqa: BLE001
            try:
                y, sr = _load_via_afconvert(path)
            except Exception:  # noqa: BLE001 - report the original decode error
                raise first from None
        if with_vibe:
            vibe, embedding = _analyze_audio(y, sr, with_embedding)
        else:
            from . import similarity

            vibe, embedding = None, similarity.embed(y, sr) if with_embedding else None
        return path, vibe, embedding, None
    except Exception as exc:  # noqa: BLE001
        return path, None, None, f"{type(exc).__name__}: {exc}"


def _rounded(energy: float, percussiveness: float, density: float, brightness: float) -> dict:
    return {
        "energy": round(energy, 3),
        "percussiveness": round(percussiveness, 3),
        "density": round(density, 3),
        "brightness": round(brightness, 3),
    }
