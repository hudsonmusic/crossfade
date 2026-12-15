"""Reads track metadata (BPM/key/title/artist/path) and playlists from a
Rekordbox library, via `pyrekordbox` (>= 0.5).

Two kinds of library are supported:

1. **USB export** (preferred) - a drive exported from Rekordbox for
   CDJs has `PIONEER/rekordbox/exportLibrary.db` (Rekordbox 6.8+/7
   "OneLibrary" / Device Library Plus, SQLCipher with a fixed, publicly
   known key that pyrekordbox supplies). Read with `pyrekordbox.OneLibrary`.
   When no `database_path` is given, mounted volumes are scanned for one.
2. **Desktop library** - the Rekordbox app's own `master.db` on this Mac,
   read with `pyrekordbox.MasterDatabase`. Used only when no USB
   export is found (or a non-USB `database_path` is given).

The original version only did (2), and passed a USB path straight to
`Rekordbox6Database`, which can't read a USB export at all - so with a
drive plugged in it silently listed the desktop library's playlists
instead (often just the empty built-in "CUE Analysis Playlist").

SAFETY: the USB database is copied (with its -wal/-shm journal files)
to a temp dir and opened from there. Opening SQLite in place can write
journal files to the drive, and a USB a DJ is about to play from on
CDJs is not something to risk modifying.

KEYS: Rekordbox's key ids are just row ids in its own key table (e.g.
id 1 is "Cm" on a typical export), not a fixed musical numbering. The
original hard-coded id -> pitch table assumed otherwise and mislabelled
keys. Keys are now resolved through the database's key table by name
("Cm", "F#m", "Bb", ...) and parsed with keys.parse_key_label.

PERFORMANCE: artist and key names are prefetched into plain dicts with
one query each up front, rather than lazy-loading a relationship per
track (thousands of round-trips against an encrypted DB). Progress is
streamed via `on_track` so the UI shows the import moving.
"""
from __future__ import annotations

import glob
import os
import shutil
import tempfile
from pathlib import Path
from typing import Callable, Iterable

from .keys import parse_key_label

_USB_DB_RELATIVE = os.path.join("PIONEER", "rekordbox", "exportLibrary.db")


def find_usb_exports() -> list[Path]:
    """Every mounted volume with a Rekordbox USB export, as paths to its
    exportLibrary.db."""
    return [Path(p) for p in sorted(glob.glob(os.path.join("/Volumes", "*", _USB_DB_RELATIVE)))]


def _unreadable_volumes() -> list[str]:
    """Mounted volumes we aren't allowed to look inside. glob() silently
    skips these, so without this check a macOS privacy denial (Removable
    Volumes access) looks exactly like "no USB plugged in"."""
    names = []
    for vol in sorted(glob.glob("/Volumes/*")):
        if os.path.islink(vol):  # "Macintosh HD" -> /
            continue
        try:
            os.listdir(vol)
        except PermissionError:
            names.append(os.path.basename(vol))
        except OSError:
            pass
    return names


def _usb_db_for(path: str) -> Path | None:
    """If `path` points at a USB export (the drive root, its
    PIONEER/rekordbox folder, or exportLibrary.db itself), returns the
    exportLibrary.db path; otherwise None."""
    p = Path(path)
    for candidate in (p, p / "exportLibrary.db", p / _USB_DB_RELATIVE):
        if candidate.name == "exportLibrary.db" and candidate.is_file():
            return candidate
    return None


def _parse_key(name) -> dict | None:
    return parse_key_label(name) if name else None


class _UsbLibrary:
    """A Rekordbox USB export (exportLibrary.db), read from a temp copy."""

    def __init__(self, db_file: Path):
        from pyrekordbox import OneLibrary

        # .../<volume>/PIONEER/rekordbox/exportLibrary.db -> <volume>
        self.volume_root = db_file.parent.parent.parent
        self.label = self.volume_root.name
        self.kind = "usb"
        self._tmpdir = tempfile.mkdtemp(prefix="crossfade-rb-")
        for suffix in ("", "-wal", "-shm"):
            src = Path(str(db_file) + suffix)
            if src.exists():
                shutil.copy2(src, os.path.join(self._tmpdir, src.name))
        self.db = OneLibrary(os.path.join(self._tmpdir, db_file.name))
        self.artists = {a.artist_id: a.name for a in self.db.get_artist()}
        self.keys = {k.key_id: k.name for k in self.db.get_key()}

    def close(self) -> None:
        try:
            self.db.close()
        finally:
            shutil.rmtree(self._tmpdir, ignore_errors=True)

    def _track(self, c) -> dict:
        # Paths in a USB export are relative to the drive root.
        rel = (c.path or "").lstrip("/")
        return {
            "id": f"rb:{c.content_id}",
            "title": c.title or "Unknown",
            "artist": self.artists.get(c.artist_id_artist) or "Unknown",
            "file_path": str(self.volume_root / rel) if rel else "",
            "bpm": (c.bpmx100 / 100.0) if c.bpmx100 else None,
            "key": _parse_key(self.keys.get(c.key_id)),
            "vibe": None,
            "source": "rekordbox",
            "duration_seconds": c.length,
        }

    def playlists(self) -> list[dict]:
        out = []
        for pl in sorted(self.db.get_playlist(), key=lambda p: p.sequenceNo or 0):
            if pl.attribute == 1:  # folder - nothing to import directly
                continue
            count = self.db.get_playlist_content(playlist_id=pl.playlist_id).count()
            out.append({"id": str(pl.playlist_id), "name": pl.name or "Untitled", "track_count": count})
        return out

    def all_tracks(self) -> list[dict]:
        return [self._track(c) for c in self.db.get_content()]

    def playlist_tracks(self, playlist_id: str) -> list[dict]:
        from pyrekordbox.onelibrary import models as m

        try:
            pid = int(playlist_id)
        except ValueError:
            raise ValueError(f"no playlist with id {playlist_id!r}") from None
        if self.db.get_playlist(playlist_id=pid) is None:
            raise ValueError(f"no playlist with id {playlist_id!r}")
        rows = (
            self.db.query(m.Content)
            .join(m.PlaylistContent, m.PlaylistContent.content_id == m.Content.content_id)
            .filter(m.PlaylistContent.playlist_id == pid)
            .order_by(m.PlaylistContent.sequenceNo)
        )
        return [self._track(c) for c in rows]


class _DesktopLibrary:
    """The Rekordbox app's own master.db on this Mac."""

    def __init__(self, db_dir: str | None):
        from pyrekordbox import MasterDatabase

        self.label = "Rekordbox on this Mac"
        self.kind = "desktop"
        self.db = MasterDatabase(db_dir=db_dir) if db_dir else MasterDatabase()
        self.artists = {a.ID: a.Name for a in self.db.get_artist()}
        self.keys = {k.ID: k.ScaleName for k in self.db.get_key()}

    def close(self) -> None:
        self.db.close()

    def _track(self, c) -> dict:
        return {
            "id": f"rb:{c.ID}",
            "title": c.Title or "Unknown",
            "artist": self.artists.get(c.ArtistID) or "Unknown",
            "file_path": c.FolderPath or "",
            "bpm": (c.BPM / 100.0) if c.BPM else None,
            "key": _parse_key(self.keys.get(c.KeyID)),
            "vibe": None,
            "source": "rekordbox",
            "duration_seconds": c.Length,
        }

    def playlists(self) -> list[dict]:
        out = []
        for pl in self.db.get_playlist():
            if pl.Attribute == 1:  # folder
                continue
            try:
                count = len(list(self.db.get_playlist_contents(pl)))
            except Exception:
                count = None
            out.append({"id": str(pl.ID), "name": pl.Name or "Untitled", "track_count": count})
        return out

    def all_tracks(self) -> list[dict]:
        return [self._track(c) for c in self.db.get_content()]

    def playlist_tracks(self, playlist_id: str) -> list[dict]:
        playlist = next((pl for pl in self.db.get_playlist() if str(pl.ID) == str(playlist_id)), None)
        if playlist is None:
            raise ValueError(f"no playlist with id {playlist_id!r}")
        # get_playlist_contents yields Content rows in playlist order.
        return [self._track(getattr(e, "Content", e)) for e in self.db.get_playlist_contents(playlist)]


def _open(database_path: str | None):
    if database_path:
        usb = _usb_db_for(database_path)
        return _UsbLibrary(usb) if usb else _DesktopLibrary(database_path)
    usbs = find_usb_exports()
    return _UsbLibrary(usbs[0]) if usbs else _DesktopLibrary(None)


def _stream(tracks: Iterable[dict], on_track) -> list[dict]:
    tracks = list(tracks)
    total = len(tracks)
    if on_track:
        for i, t in enumerate(tracks):
            on_track(i + 1, total, t)
    return tracks


def import_library(
    database_path: str | None = None,
    on_track: Callable[[int, int, dict], None] | None = None,
) -> list[dict]:
    """Every track in the library, shaped like the `Track` Swift model
    (id, title, artist, file_path, bpm, key, source, duration_seconds).
    `vibe` is left None - Rekordbox doesn't know about it; cli.py can
    analyze it lazily. `on_track(index, total, track)` reports progress.
    """
    lib = _open(database_path)
    try:
        return _stream(lib.all_tracks(), on_track)
    finally:
        lib.close()


def list_playlists(database_path: str | None = None) -> dict:
    """{"playlists": [{"id", "name", "track_count"}, ...], "source":
    {"kind": "usb" | "desktop", "name": str}} - every real playlist
    (folders skipped) in Rekordbox's own display order, plus which
    library they came from, so the UI can say "no USB found" instead of
    silently showing the desktop library's playlists."""
    lib = _open(database_path)
    try:
        source = {"kind": lib.kind, "name": lib.label}
        if lib.kind == "desktop" and not database_path:
            blocked = _unreadable_volumes()
            source["hint"] = (
                f"Crossfade isn't allowed to read {', '.join(blocked)}. Allow it in System Settings → "
                "Privacy & Security → Files and Folders (Removable Volumes), then try again."
                if blocked
                else "No Rekordbox USB found. Plug in (or remount) your USB, then try again."
            )
        return {"playlists": lib.playlists(), "source": source}
    finally:
        lib.close()


def import_playlist(
    playlist_id: str,
    database_path: str | None = None,
    on_track: Callable[[int, int, dict], None] | None = None,
) -> list[dict]:
    """Same shape as import_library, but only one playlist's tracks, in
    that playlist's order."""
    lib = _open(database_path)
    try:
        return _stream(lib.playlist_tracks(playlist_id), on_track)
    finally:
        lib.close()
