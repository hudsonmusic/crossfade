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
from typing import Callable

from . import phrases as phrase_reader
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


def _iso(value) -> str | None:
    """Rekordbox dates arrive as datetime, date or "YYYY-MM-DD" text."""
    if not value:
        return None
    if hasattr(value, "isoformat"):
        return value.isoformat()[:19]
    text = str(value).strip()
    return text[:19] or None


def _attr(obj, name: str):
    """A field that may not exist (pyrekordbox / export versions differ)
    or may raise when its related row is missing."""
    try:
        value = getattr(obj, name, None)
    except Exception:  # noqa: BLE001
        return None
    if isinstance(value, str):
        value = value.strip()
    return value or None


def _add_phrases(track: dict, dat_path) -> dict:
    """Adds Rekordbox's phrase analysis ("phraseMood", "phrases") if the
    track has it. Read at import time (~6 ms/track) so phrases keep
    working after the USB is unplugged. Never fails the import."""
    if dat_path:
        try:
            result = phrase_reader.phrases_for(str(dat_path))
        except Exception:  # noqa: BLE001 - a bad analysis file is just "no phrases"
            result = None
        if result:
            track.update(result)
    return track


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
        # Loaded once: per-track relationship lookups cost ~1.4 s per
        # 3,000 tracks (one SQL query each).
        self.albums = {a.album_id: a.name for a in self.db.get_album()}
        self.labels = {lb.label_id: lb.name for lb in self.db.get_label()}
        self.images = {im.image_id: im.path for im in self.db.get_image()}
        self.keys = {k.key_id: k.name for k in self.db.get_key()}

    def close(self) -> None:
        try:
            self.db.close()
        finally:
            shutil.rmtree(self._tmpdir, ignore_errors=True)

    def _track(self, c) -> dict:
        # Paths in a USB export are relative to the drive root.
        rel = (c.path or "").lstrip("/")
        track = {
            "id": f"rb:{c.content_id}",
            "title": c.title or "Unknown",
            "artist": self.artists.get(c.artist_id_artist) or "Unknown",
            "file_path": str(self.volume_root / rel) if rel else "",
            "bpm": (c.bpmx100 / 100.0) if c.bpmx100 else None,
            "key": _parse_key(self.keys.get(c.key_id)),
            "vibe": None,
            "source": "rekordbox",
            "duration_seconds": c.length,
            "album": self.albums.get(c.album_id) or None,
            "label": self.labels.get(c.label_id) or None,
            "year": c.releaseYear or None,
            "date_added": _iso(c.dateAdded),
            "artwork_path": self._artwork(self.images.get(c.image_id)),
        }
        anlz = (c.analysisDataFilePath or "").lstrip("/")
        return _add_phrases(track, self.volume_root / anlz if anlz else None)

    def _artwork(self, image_path: str | None) -> str | None:
        """Rekordbox's own cover art on the USB (PIONEER/Artwork). The
        240 px "_m" version when present, else the 80 px thumbnail.
        Shown straight from the USB - never copied."""
        if not image_path:
            return None
        # No exists() check (a USB round trip per track): Rekordbox writes
        # both sizes, and the app falls back to the generated tile if the
        # file can't be read.
        small = self.volume_root / image_path.lstrip("/")
        return str(small.with_name(small.stem + "_m" + small.suffix))

    def playlists(self) -> list[dict]:
        out = []
        for pl in sorted(self.db.get_playlist(), key=lambda p: p.sequenceNo or 0):
            if pl.attribute == 1:  # folder - nothing to import directly
                continue
            count = self.db.get_playlist_content(playlist_id=pl.playlist_id).count()
            out.append({"id": str(pl.playlist_id), "name": pl.name or "Untitled", "track_count": count})
        return out

    def all_tracks(self) -> list:
        return [lambda c=c: self._track(c) for c in self.db.get_content()]

    def playlist_tracks(self, playlist_id: str) -> list:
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
        return [lambda c=c: self._track(c) for c in rows]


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
        track = {
            "id": f"rb:{c.ID}",
            "title": c.Title or "Unknown",
            "artist": self.artists.get(c.ArtistID) or "Unknown",
            "file_path": c.FolderPath or "",
            "bpm": (c.BPM / 100.0) if c.BPM else None,
            "key": _parse_key(self.keys.get(c.KeyID)),
            "vibe": None,
            "source": "rekordbox",
            "duration_seconds": c.Length,
            "album": _attr(c, "AlbumName"),
            "label": _attr(c, "LabelName"),
            "year": _attr(c, "ReleaseYear") or None,
            "date_added": _iso(_attr(c, "StockDate") or _attr(c, "created_at")),
            "artwork_path": self._artwork(_attr(c, "ImagePath")),
        }
        try:
            dat = self.db.get_anlz_path(c, "DAT")
        except Exception:  # noqa: BLE001
            dat = None
        return _add_phrases(track, dat)

    def _artwork(self, image_path: str | None) -> str | None:
        """Desktop Rekordbox keeps artwork under its share directory."""
        if not image_path:
            return None
        try:
            small = Path(self.db.share_directory) / image_path.lstrip("/")
        except Exception:  # noqa: BLE001
            return None
        return str(small.with_name(small.stem + "_m" + small.suffix))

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

    def all_tracks(self) -> list:
        return [lambda c=c: self._track(c) for c in self.db.get_content()]

    def playlist_tracks(self, playlist_id: str) -> list:
        playlist = next((pl for pl in self.db.get_playlist() if str(pl.ID) == str(playlist_id)), None)
        if playlist is None:
            raise ValueError(f"no playlist with id {playlist_id!r}")
        # get_playlist_contents yields Content rows in playlist order.
        return [lambda e=e: self._track(getattr(e, "Content", e)) for e in self.db.get_playlist_contents(playlist)]


def _open(database_path: str | None):
    if database_path:
        usb = _usb_db_for(database_path)
        return _UsbLibrary(usb) if usb else _DesktopLibrary(database_path)
    usbs = find_usb_exports()
    return _UsbLibrary(usbs[0]) if usbs else _DesktopLibrary(None)


def _stream(builders: list, on_track) -> list[dict]:
    """Builds each track (a zero-arg callable - see all_tracks) and
    reports progress as it goes. Lazy on purpose: reading phrase data
    makes each track take a few ms, and the UI should show the import
    moving rather than sit at 0% until every track is built."""
    total = len(builders)
    tracks = []
    for i, build in enumerate(builders):
        track = build()
        tracks.append(track)
        if on_track:
            on_track(i + 1, total, track)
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
