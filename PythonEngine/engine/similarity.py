"""'Sounds like' similarity from Discogs-EffNet embeddings.

The same pretrained model genre.py uses (Essentia's Discogs-EffNet,
trained on ~2M Discogs-tagged releases) produces a 1280-number embedding
per ~2 s of audio - a learned "sound fingerprint" that captures texture,
groove and production style far better than vibe.py's four hand-made
numbers: dubby vs. vocal, rolling vs. stabby, warm vs. clinical.

Per track we embed the same three 20 s sections vibe analysis already
loads (one decode for both), mean-pool to a single vector, and
L2-normalize, so similarity is a plain dot product (cosine similarity).
~0.4 s per track.

Embeddings live in one file (~5 KB per song) keyed by the audio file's
identity (index.file_key), not in the app's library JSON - they're only
ever needed engine-side.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import numpy as np

from . import genre

_STORE_DIR = Path.home() / "Library" / "Application Support" / "Crossfade"
# Keyed by index.file_key (the audio file's identity), not track id, so
# a song keeps its profile across re-imports / USBs (see index.py).
_VECTORS = _STORE_DIR / "sound_profiles.npy"
_IDS = _STORE_DIR / "sound_profile_keys.json"
_EMBED_SR = 16000

_model = None
_unavailable = False


def _get_model():
    """Loads the EffNet model once per process; None if Essentia /
    the model aren't available (similarity is then simply skipped)."""
    global _model, _unavailable
    if _model is not None or _unavailable:
        return _model
    try:
        import essentia

        essentia.log.warningActive = False
        essentia.log.infoActive = False
        import essentia.standard as es
    except ImportError:
        _unavailable = True
        return None
    if not genre.ensure_embedding_model():
        _unavailable = True
        return None
    _model = es.TensorflowPredictEffnetDiscogs(
        graphFilename=str(genre.EMBEDDING_MODEL), output="PartitionedCall:1"
    )
    return _model


def embed(y: np.ndarray, sr: int) -> np.ndarray | None:
    """Unit-length mean EffNet embedding of mono audio, or None."""
    model = _get_model()
    if model is None:
        return None
    import librosa

    audio = librosa.resample(y, orig_sr=sr, target_sr=_EMBED_SR, res_type="soxr_mq").astype(np.float32)
    frames = model(audio)
    if frames is None or len(frames) == 0:
        return None
    vector = np.asarray(frames, dtype=np.float32).mean(axis=0)
    norm = float(np.linalg.norm(vector))
    return vector / norm if norm > 0 else None


class EmbeddingStore:
    """id -> unit vector, persisted as embeddings.npy + embedding_ids.json."""

    def __init__(self):
        self.ids: list[str] = []
        self.index: dict[str, int] = {}
        self.vectors = np.zeros((0, 1280), dtype=np.float32)
        if _VECTORS.exists() and _IDS.exists():
            try:
                ids = json.loads(_IDS.read_text())
                vectors = np.load(_VECTORS)
                if len(ids) == len(vectors):
                    self.ids, self.vectors = ids, vectors.astype(np.float32)
                    self.index = {k: i for i, k in enumerate(ids)}
            except Exception as exc:  # noqa: BLE001 - corrupt store = start over
                print(f"warning: couldn't read embeddings, starting fresh: {exc}", file=sys.stderr)

    def __contains__(self, track_id: str) -> bool:
        return track_id in self.index

    def put_many(self, items: dict[str, np.ndarray]) -> None:
        new_ids = [k for k in items if k not in self.index]
        if new_ids:
            self.vectors = np.vstack([self.vectors, np.zeros((len(new_ids), self.vectors.shape[1]), np.float32)])
            for k in new_ids:
                self.index[k] = len(self.ids)
                self.ids.append(k)
        for k, v in items.items():
            self.vectors[self.index[k]] = v

    def save(self) -> None:
        _STORE_DIR.mkdir(parents=True, exist_ok=True)
        tmp_v, tmp_i = _VECTORS.with_suffix(".tmp.npy"), _IDS.with_suffix(".tmp")
        np.save(tmp_v, self.vectors)
        tmp_i.write_text(json.dumps(self.ids))
        os.replace(tmp_v, _VECTORS)
        os.replace(tmp_i, _IDS)

    def similar(self, track_id: str, candidate_ids: list[str] | None = None, limit: int = 10) -> list[tuple[str, float]]:
        """[(id, cosine similarity)] most similar first, excluding the track itself."""
        if track_id not in self.index:
            return []
        query = self.vectors[self.index[track_id]]
        if candidate_ids is None:
            rows = [i for i in range(len(self.ids)) if self.ids[i] != track_id]
        else:
            rows = [self.index[c] for c in candidate_ids if c in self.index and c != track_id]
        if not rows:
            return []
        scores = self.vectors[rows] @ query
        order = np.argsort(-scores)[:limit]
        return [(self.ids[rows[i]], float(scores[i])) for i in order]
