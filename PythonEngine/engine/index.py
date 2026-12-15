"""Persistent analysis index: every song is analyzed once, ever.

Results (vibe, genre, detected BPM/key, sound-profile fingerprint) are
keyed by the *audio file itself*, not by where it lives or which library
it came from: size + a hash of its first and last 16 KB. So the same song
is recognized on a re-exported USB, a different USB, after a Clear
Library, or when imported from a folder instead of Rekordbox - and its
analysis comes back instantly instead of being recomputed.

Only analysis lands here (a few hundred bytes per song plus a 5 KB sound
profile). Audio is never copied: tracks are always played and analyzed
straight from where they are (e.g. the USB).

Files (in ~/Library/Application Support/Crossfade):
  analysis_index.json   {"files": {file_key: {...}}, "paths": {path: [size, mtime_ns, file_key]}}
  sound_profiles.npy / sound_profile_keys.json   (similarity.EmbeddingStore, keyed by file_key)
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path

_DIR = Path.home() / "Library" / "Application Support" / "Crossfade"
_INDEX = _DIR / "analysis_index.json"
_EDGE = 16 * 1024


def file_key(path: str, size: int) -> str:
    """Content identity: size + head + tail hash. Reads 32 KB, not the
    whole file (a full hash of a 3,000-song USB would mean reading ~40 GB).
    Tag edits change the head (ID3 lives there), which is fine: a
    retagged file is simply analyzed once more."""
    h = hashlib.blake2b(digest_size=12)
    h.update(str(size).encode())
    with open(path, "rb") as f:
        h.update(f.read(_EDGE))
        if size > 2 * _EDGE:
            f.seek(-_EDGE, os.SEEK_END)
            h.update(f.read(_EDGE))
    return h.hexdigest()


class AnalysisIndex:
    def __init__(self):
        self.files: dict[str, dict] = {}
        self.paths: dict[str, list] = {}
        self._dirty = False
        try:
            data = json.loads(_INDEX.read_text())
            self.files = data.get("files", {})
            self.paths = data.get("paths", {})
        except (OSError, ValueError):
            pass

    def key_for(self, path: str) -> str | None:
        """File key for a path, or None if the file isn't there. Hashing
        is skipped when size + modification time match the last visit."""
        try:
            st = os.stat(path)
        except OSError:
            return None
        memo = self.paths.get(path)
        if memo and memo[0] == st.st_size and memo[1] == st.st_mtime_ns:
            return memo[2]
        try:
            key = file_key(path, st.st_size)
        except OSError:
            return None
        self.paths[path] = [st.st_size, st.st_mtime_ns, key]
        self._dirty = True
        return key

    def keys_for(self, paths: list[str]) -> dict[str, str | None]:
        """key_for over many paths, hashing new files in parallel: on a
        USB much of the cost is per-file read latency, so 8
        concurrent reads help (3,039 files: 46 s -> 32 s, once per USB)."""
        from concurrent.futures import ThreadPoolExecutor

        def stat(path):
            try:
                return path, os.stat(path)
            except OSError:
                return path, None

        result: dict[str, str | None] = {}
        to_hash = []
        with ThreadPoolExecutor(max_workers=8) as pool:
            for path, st in pool.map(stat, paths):
                if st is None:
                    result[path] = None
                    continue
                memo = self.paths.get(path)
                if memo and memo[0] == st.st_size and memo[1] == st.st_mtime_ns:
                    result[path] = memo[2]
                else:
                    to_hash.append((path, st))

            def hash_one(item):
                path, st = item
                try:
                    return path, st, file_key(path, st.st_size)
                except OSError:
                    return path, st, None

            for path, st, key in pool.map(hash_one, to_hash):
                result[path] = key
                if key:
                    self.paths[path] = [st.st_size, st.st_mtime_ns, key]
                    self._dirty = True
        return result

    def get(self, key: str | None) -> dict:
        return self.files.get(key, {}) if key else {}

    def update(self, key: str | None, **fields) -> None:
        if not key:
            return
        entry = self.files.setdefault(key, {})
        for name, value in fields.items():
            if value is not None:
                entry[name] = value
        self._dirty = True

    def save(self) -> None:
        if not self._dirty:
            return
        _DIR.mkdir(parents=True, exist_ok=True)
        tmp = _INDEX.with_suffix(".tmp")
        tmp.write_text(json.dumps({"version": 1, "files": self.files, "paths": self.paths}))
        os.replace(tmp, _INDEX)
        self._dirty = False
