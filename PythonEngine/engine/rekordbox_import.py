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

PERFORMANCE: the original version of this file read `content.Artist.Name`
per track. That `.Artist` access is a SQLAlchemy relationship, which
lazy-loads by firing a separate SQL query *per track* the first time
it's accessed - for a library of a few thousand tracks against an
encrypted (SQLCipher) database on a USB drive, that's thousands of extra
round-trips and easily explains an import taking the better part of an
hour. Fixed by prefetching all artist names into a plain dict with one
query up front, then doing a dict lookup per track instead (O(1), no
SQL). Also switched to streaming progress via `on_track` instead of
building the whole list silently before returning anything - even once
fast, a few thousand tracks isn't instant, and the UI should show that
it's actually moving instead of looking frozen the whole time.
"""
from __future__ import annotations

from typing import Callable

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


def _open_db(database_path: str | None = None):
    from pyrekordbox import Rekordbox6Database

    return Rekordbox6Database(db_dir=database_path) if database_path else Rekordbox6Database()


def _prefetch_artist_names(db) -> dict:
    # One query for all artist names, instead of one lazy-loaded query
    # per track (see PERFORMANCE note above - this is the actual fix).
    artist_names: dict = {}
    try:
        for artist in db.get_artist():
            artist_names[artist.ID] = artist.Name
    except Exception:
        pass  # fall back to the slower per-row path below if this fails
    return artist_names


def _content_to_track(content, artist_names: dict) -> dict:
    key_id = getattr(content, "KeyID", None)
    key = None
    if key_id in _REKORDBOX_KEY_ID_TO_PITCH_CLASS:
        pitch_class, is_major = _REKORDBOX_KEY_ID_TO_PITCH_CLASS[key_id]
        key = to_camelot(pitch_class, is_major)

    bpm_raw = getattr(content, "BPM", None)  # Rekordbox stores BPM * 100 as an int
    bpm = (bpm_raw / 100.0) if bpm_raw else None

    artist_id = getattr(content, "ArtistID", None)
    artist_name = artist_names.get(artist_id) if artist_id is not None else None
    if artist_name is None:
        # Not covered by the bulk prefetch (e.g. artist_id missing from
        # the artist table for some reason) - fall back to the slow
        # lazy-loaded path rather than silently guessing "Unknown".
        artist_name = content.Artist.Name if getattr(content, "Artist", None) else "Unknown"

    return {
        "id": f"rb:{content.ID}",
        "title": content.Title or "Unknown",
        "artist": artist_name or "Unknown",
        "file_path": content.FolderPath or "",
        "bpm": bpm,
        "key": key,
        "vibe": None,
        "source": "rekordbox",
        "duration_seconds": getattr(content, "Length", None),
    }


def import_library(
    database_path: str | None = None,
    on_track: Callable[[int, int, dict], None] | None = None,
) -> list[dict]:
    """Returns a list of track dicts shaped like the `Track` Swift model
    (see CrossFade/Models/Track.swift): id, title, artist, file_path,
    bpm, key, source, duration_seconds. `vibe` is intentionally omitted -
    Rekordbox doesn't know about it, so the caller (cli.py) should run
    vibe.py on these files separately (can be done lazily, only for
    tracks the user actually adds to a setlist, to avoid re-analyzing an
    entire USB drive up front).

    `on_track(index, total, track_dict)`, if given, is called as each
    track is read (1-indexed `index`) so the caller can report real
    progress instead of blocking silently until the whole library loads.
    """
    db = _open_db(database_path)
    artist_names = _prefetch_artist_names(db)

    contents = list(db.get_content())
    total = len(contents)

    tracks = []
    for i, content in enumerate(contents):
        track = _content_to_track(content, artist_names)
        tracks.append(track)
        if on_track:
            on_track(i + 1, total, track)

    return tracks


def list_playlists(database_path: str | None = None) -> list[dict]:
    """Returns [{"id": str, "name": str, "track_count": int | None}, ...]
    for every real playlist on the connected USB/Rekordbox library
    (playlist *folders* are skipped - only importable track lists are
    listed). Lets the user pick a specific gig/prepared playlist to
    import instead of the whole collection.

    NOTE: pyrekordbox's exact attribute names for distinguishing a
    folder from a playlist, and for reading a playlist's contents, have
    not been verified against a real Rekordbox database from this
    environment (same caveat as _REKORDBOX_KEY_ID_TO_PITCH_CLASS above) -
    if this errors, the traceback printed to stderr will show exactly
    which attribute/call didn't match your pyrekordbox version.
    """
    db = _open_db(database_path)
    playlists = []
    for pl in db.get_playlist():
        # Rekordbox represents playlist folders as rows in the same
        # table; `Attribute == 1` (or an `is_folder` property on newer
        # pyrekordbox versions) marks a folder rather than a real
        # playlist - skip those, there's nothing to import from them
        # directly.
        is_folder = getattr(pl, "is_folder", None)
        if is_folder is None:
            is_folder = getattr(pl, "Attribute", 0) == 1
        if is_folder:
            continue
        try:
            track_count = len(list(db.get_playlist_contents(pl)))
        except Exception:
            track_count = None
        playlists.append({"id": str(pl.ID), "name": pl.Name or "Untitled", "track_count": track_count})
    return playlists


def import_playlist(
    playlist_id: str,
    database_path: str | None = None,
    on_track: Callable[[int, int, dict], None] | None = None,
) -> list[dict]:
    """Same shape as import_library, but only the tracks in one specific
    playlist, in that playlist's own order (so an already-ordered gig
    playlist from Rekordbox comes in ready to go, not alphabetized).
    """
    db = _open_db(database_path)
    artist_names = _prefetch_artist_names(db)

    playlist = next((pl for pl in db.get_playlist() if str(pl.ID) == str(playlist_id)), None)
    if playlist is None:
        raise ValueError(f"no playlist with id {playlist_id!r}")

    contents = list(db.get_playlist_contents(playlist))
    total = len(contents)

    tracks = []
    for i, entry in enumerate(contents):
        # get_playlist_contents may return playlist-membership rows
        # (with a .Content relationship) rather than Content rows
        # directly, depending on pyrekordbox version - handle both.
        content = getattr(entry, "Content", entry)
        track = _content_to_track(content, artist_names)
        tracks.append(track)
        if on_track:
            on_track(i + 1, total, track)

    return tracks
