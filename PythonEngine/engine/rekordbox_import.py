"""Reads track metadata (and, where present, BPM/key) from a Rekordbox
library, via `pyrekordbox`.

Preferred data source when available: Rekordbox's own BPM/key analysis
is generally solid and it's what the tracks are already tagged with in
your actual DJ software, so using it keeps Crossfade's data consistent
with what you see in Rekordbox on the night.

pyrekordbox needs to decrypt Rekordbox's SQLite database (recent
Rekordbox versions encrypt it); on first use it typically needs to find
your Rekordbox installation to extract the decryption key. See
https://pyrekordbox.readthedocs.io for current setup steps — this has
changed across Rekordbox versions before and may again, so check
pyrekordbox's supported-version list against your installed Rekordbox
version if this import fails.

NOTE: not yet tested against a real Rekordbox database — this is a
first-pass integration to fill in once you've got Rekordbox + pyrekordbox
set up locally.
"""
from __future__ import annotations

from .keys import to_camelot

# Rekordbox stores key as an internal id; this table maps those ids to
# (pitch_class, is_major). Rekordbox's key ids follow the same 24-key
# convention as most DJ software (open key / musical key numbering) —
# VERIFY this table against a real database before trusting it; it's
# filled in from public documentation, not yet confirmed against
# pyrekordbox's actual `Key` table output.
_REKORDBOX_KEY_ID_TO_PITCH_CLASS = {
    1: (0, True), 2: (7, True), 3: (2, True), 4: (9, True),
    5: (4, True), 6: (11, True), 7: (6, True), 8: (1, True),
    9: (8, True), 10: (3, True), 11: (10, True), 12: (5, True),
    13: (9, False), 14: (4, False), 15: (11, False), 16: (6, False),
    17: (1, False), 18: (8, False), 19: (3, False), 20: (10, False),
    21: (5, False), 22: (0, False), 23: (7, False), 24: (2, False),
}


def import_library(database_path: str | None = None) -> list[dict]:
    """Returns a list of track dicts shaped like the `Track` Swift model
    (see Sources/Crossfade/Models/Track.swift): id, title, artist,
    file_path, bpm, key, source, duration_seconds. `vibe` is intentionally
    omitted — Rekordbox doesn't know about it, so the caller (cli.py)
    should run vibe.py on these files separately (can be done lazily,
    only for tracks the user actually adds to a setlist, to avoid
    re-analyzing an entire USB drive up front).
    """
    from pyrekordbox import Rekordbox6Database

    db = Rekordbox6Database(db_dir=database_path) if database_path else Rekordbox6Database()

    tracks = []
    for content in db.get_content():
        key_id = getattr(content, "KeyID", None)
        key = None
        if key_id in _REKORDBOX_KEY_ID_TO_PITCH_CLASS:
            pitch_class, is_major = _REKORDBOX_KEY_ID_TO_PITCH_CLASS[key_id]
            key = to_camelot(pitch_class, is_major)

        bpm_raw = getattr(content, "BPM", None)  # Rekordbox stores BPM * 100 as an int
        bpm = (bpm_raw / 100.0) if bpm_raw else None

        tracks.append({
            "id": f"rb:{content.ID}",
            "title": content.Title or "Unknown",
            "artist": (content.Artist.Name if content.Artist else "Unknown"),
            "file_path": content.FolderPath or "",
            "bpm": bpm,
            "key": key,
            "vibe": None,
            "source": "rekordbox",
            "duration_seconds": getattr(content, "Length", None),
        })

    return tracks
