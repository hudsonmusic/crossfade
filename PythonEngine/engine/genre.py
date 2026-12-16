"""Genre/style detection via Essentia's pretrained Discogs-EffNet
embedding model + the genre_discogs400 classification head - a real
genre classifier (400 Discogs-style genre/subgenre labels, e.g.
"Electronic---Deep House", "Electronic---Minimal", trained on ~2M
Discogs-tagged tracks), not a hand-picked heuristic like vibe.py's
4-number vibe vector.

Model files are NOT bundled with the app (they're tens of MB) - they're
downloaded once into PythonEngine/models/ the first time genre detection
runs, then reused from disk on every run after that, fully offline from
that point on. Per-track analysis itself never makes a network call -
only the one-time model download does, and if that fails (no internet on
first run, or the essentia-tensorflow package isn't installed) genre
detection is skipped for that track rather than blocking the import.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.request
from pathlib import Path


def _models_dir() -> Path:
    """Dev: PythonEngine/models. Bundled app (PyInstaller onefile): the
    code runs from a temp folder that's deleted after every run, so models
    there would be re-downloaded each time - keep them in Application
    Support instead."""
    if getattr(sys, "frozen", False):
        # Shipped inside the app (build_engine.sh copies them next to the
        # engine): no download, works offline and behind networks where
        # the download hangs. Application Support is the fallback for
        # builds without them.
        bundled = Path(sys.executable).resolve().parent / "models"
        if (bundled / "discogs-effnet-bs64-1.pb").exists():
            return bundled
        return Path.home() / "Library" / "Application Support" / "Crossfade" / "models"
    return Path(__file__).resolve().parent.parent / "models"


_MODELS_DIR = _models_dir()
_EMBEDDING_MODEL = _MODELS_DIR / "discogs-effnet-bs64-1.pb"
_GENRE_MODEL = _MODELS_DIR / "genre_discogs400-discogs-effnet-1.pb"
_GENRE_LABELS = _MODELS_DIR / "genre_discogs400-discogs-effnet-1.json"

_MODEL_BASE_URL = "https://essentia.upf.edu/models"
_DOWNLOADS = {
    _EMBEDDING_MODEL: f"{_MODEL_BASE_URL}/feature-extractors/discogs-effnet/discogs-effnet-bs64-1.pb",
    _GENRE_MODEL: f"{_MODEL_BASE_URL}/classification-heads/genre_discogs400/genre_discogs400-discogs-effnet-1.pb",
    _GENRE_LABELS: f"{_MODEL_BASE_URL}/classification-heads/genre_discogs400/genre_discogs400-discogs-effnet-1.json",
}

_labels_cache: list[str] | None = None

# Public aliases for similarity.py, which uses the same embedding model.
EMBEDDING_MODEL = _EMBEDDING_MODEL


def _download(dest: Path) -> None:
    """Atomic download: a half-written or concurrently written model file
    must never be visible under the real name (TensorFlow would fail to
    parse it on every later run)."""
    _MODELS_DIR.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.{os.getpid()}.part")
    try:
        urllib.request.urlretrieve(_DOWNLOADS[dest], tmp)
        os.replace(tmp, dest)
    finally:
        tmp.unlink(missing_ok=True)


def ensure_embedding_model() -> bool:
    """Makes sure just the EffNet embedding model is on disk (one-time
    download, like the genre models). Returns False if unavailable.
    Call it once in the parent before starting worker processes."""
    if _EMBEDDING_MODEL.exists():
        return True
    try:
        print(f"downloading embedding model: {_EMBEDDING_MODEL.name} (one-time, ~18 MB)", file=sys.stderr)
        _download(_EMBEDDING_MODEL)
        return True
    except Exception as exc:  # noqa: BLE001
        print(f"warning: couldn't download {_EMBEDDING_MODEL.name}: {exc}", file=sys.stderr)
        return False


def _ensure_models() -> bool:
    """Downloads any missing model files. Returns False (and prints a
    warning) if that isn't possible - caller should treat genre
    detection as unavailable for this run rather than crashing the batch.
    """
    for dest in _DOWNLOADS:
        if dest.exists():
            continue
        try:
            print(f"downloading genre model: {dest.name} (one-time, ~tens of MB)", file=sys.stderr)
            _download(dest)
        except Exception as exc:  # noqa: BLE001
            print(f"warning: couldn't download {dest.name}, genre detection disabled this run: {exc}", file=sys.stderr)
            return False
    return True


def detect_genre(path: str) -> dict | None:
    """Returns {"label": str, "confidence": float} for the single
    highest-confidence genre/style, or None if genre detection isn't
    available (missing essentia-tensorflow, or models couldn't be
    downloaded/loaded).
    """
    try:
        import essentia.standard as es  # requires the essentia-tensorflow package
        import numpy as np
    except ImportError:
        return None

    if not _ensure_models():
        return None

    global _labels_cache
    if _labels_cache is None:
        try:
            metadata = json.loads(_GENRE_LABELS.read_text())
            _labels_cache = metadata["classes"]
        except Exception as exc:  # noqa: BLE001
            print(f"warning: couldn't read genre labels: {exc}", file=sys.stderr)
            return None

    try:
        audio = es.MonoLoader(filename=path, sampleRate=16000, resampleQuality=4)()
        embeddings = es.TensorflowPredictEffnetDiscogs(
            graphFilename=str(_EMBEDDING_MODEL), output="PartitionedCall:1"
        )(audio)
        predictions = es.TensorflowPredict2D(
            graphFilename=str(_GENRE_MODEL),
            input="serving_default_model_Placeholder",
            output="PartitionedCall:0",
        )(embeddings)
    except Exception as exc:  # noqa: BLE001
        print(f"warning: genre detection failed for {path}: {exc}", file=sys.stderr)
        return None

    mean_activations = np.mean(predictions, axis=0)
    best_index = int(np.argmax(mean_activations))
    label = _labels_cache[best_index] if best_index < len(_labels_cache) else f"class_{best_index}"
    confidence = float(mean_activations[best_index])
    return {"label": label.replace("---", " – "), "confidence": round(confidence, 3)}
