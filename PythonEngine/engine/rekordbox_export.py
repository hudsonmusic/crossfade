"""Exports Crossfade setlists as a Rekordbox XML file, which Rekordbox
imports natively (Preferences > Advanced > Database > rekordbox xml).
Each setlist becomes a playlist under one "Crossfade" folder.

Rekordbox matches XML tracks to its collection by file location, so the
key job here is pointing each track at the file Rekordbox *already*
knows about - otherwise importing a playlist would add duplicate
collection entries (without your cues/beatgrids) for every track:

1. Tracks imported from a USB export have USB paths
   (/Volumes/<drive>/Contents/...). Every USB track records the
   `masterContentId` of the desktop collection track it was exported
   from, so those are resolved to the desktop collection's own path.
2. A path that's already in the desktop collection is used as-is.
3. Otherwise, an exact filename match to exactly one collection track.
4. Otherwise the track's own path (Rekordbox adds it as a new track).

Collection paths are only used when that file still exists on disk:
a collection whose files have moved (e.g. a renamed Dropbox folder)
would otherwise yield playlists of "missing" tracks.

The desktop collection is only *read*; nothing is written to Rekordbox's
database. The XML file is the only output.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

from . import rekordbox_import


def _desktop_index():
    """(id -> path, set of paths, filename -> [paths]) for the desktop
    collection, or empty indexes if it can't be opened."""
    by_id: dict[str, str] = {}
    by_name: dict[str, list[str]] = {}
    try:
        from pyrekordbox import MasterDatabase

        db = MasterDatabase()
        try:
            for c in db.get_content():
                if not c.FolderPath:
                    continue
                by_id[str(c.ID)] = c.FolderPath
                by_name.setdefault(os.path.basename(c.FolderPath), []).append(c.FolderPath)
        finally:
            db.close()
    except Exception as exc:  # noqa: BLE001 - export still works, just unmatched
        print(f"warning: couldn't read the Rekordbox collection on this Mac: {exc}", file=sys.stderr)
    return by_id, set(by_id.values()), by_name


def _usb_master_ids(paths: list[str]) -> dict[str, str]:
    """abs USB file path -> desktop masterContentId, for every USB export
    that any of `paths` lives on (and is currently mounted)."""
    volumes = {Path(*Path(p).parts[:3]) for p in paths if p.startswith("/Volumes/")}
    out: dict[str, str] = {}
    for vol in volumes:
        db_file = vol / "PIONEER" / "rekordbox" / "exportLibrary.db"
        if not db_file.is_file():
            continue
        lib = rekordbox_import._UsbLibrary(db_file)
        try:
            for c in lib.db.get_content():
                if c.path and c.masterContentId:
                    out[str(vol / c.path.lstrip("/"))] = str(c.masterContentId)
        finally:
            lib.close()
    return out


def _resolver(paths: list[str]):
    """path -> (path Rekordbox knows for this song, matched?)."""
    by_id, desktop_paths, by_name = _desktop_index()
    usb_ids = _usb_master_ids(paths) if by_id else {}

    def resolve(path: str) -> tuple[str, bool]:
        # A collection entry only counts if its file still exists - a
        # collection path that's gone stale (moved/renamed folder) would
        # give Rekordbox a playlist of missing tracks, which is worse
        # than adding the playable copy we have as a new track.
        master_id = usb_ids.get(path)
        if master_id and master_id in by_id and os.path.exists(by_id[master_id]):
            return by_id[master_id], True
        if path in desktop_paths:
            return path, True
        candidates = [c for c in by_name.get(os.path.basename(path), []) if os.path.exists(c)] if path else []
        if len(candidates) == 1:
            return candidates[0], True
        return path, False

    return resolve


def export_m3u8(name: str, tracks: list[dict], output_path: str) -> dict:
    """One set as an .m3u8 playlist, which Rekordbox imports in one step
    (File > Import > Import Playlist, or drag it onto Playlists) - no
    Preferences setup. Each song is listed at its own location (on the
    USB it was imported from); the desktop collection isn't consulted.
    Only the .m3u8 is written, on this Mac - never anything on a USB.
    `tracks` as in export_xml, in set order."""
    lines = ["#EXTM3U", f"#PLAYLIST:{name}"]
    matched = 0
    missing: list[str] = []
    for t in tracks:
        path = t.get("file_path") or ""
        title = t.get("title") or os.path.basename(path) or "Unknown"
        if not path:
            missing.append(title)
            continue
        location = path
        if not os.path.exists(location):
            missing.append(title)
            continue
        matched += 1
        duration = int(t.get("duration_seconds") or -1)
        label = " - ".join(x for x in (t.get("artist"), t.get("title")) if x) or title
        lines += [f"#EXTINF:{duration},{label}", location]

    out = Path(output_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, out)
    return {
        "outputPath": str(out),
        "playlistCount": 1,
        "trackCount": matched,
        "matchedCount": matched,
        "newTrackTitles": [],
        "missingTitles": missing,
    }


def export_xml(setlists: list[dict], output_path: str, folder_name: str = "Crossfade") -> dict:
    """`setlists`: [{"name": str, "tracks": [{"title", "artist",
    "file_path", "bpm", "duration_seconds"}, ...]}, ...] in set order.
    Writes the XML to `output_path` and returns a summary."""
    from pyrekordbox import RekordboxXml

    all_paths = [t.get("file_path") or "" for s in setlists for t in s.get("tracks", [])]
    resolve = _resolver(all_paths)

    xml = RekordboxXml(name="Crossfade", version="1.0", company="Crossfade")
    folder = xml.add_playlist_folder(folder_name)
    track_ids: dict[str, int] = {}  # location -> XML TrackID (a track can be in several sets)
    matched = 0
    unmatched: list[str] = []  # will be added to the collection as new tracks
    missing: list[str] = []  # no playable file at all

    for setlist in setlists:
        playlist = folder.add_playlist(setlist.get("name") or "Untitled")
        for t in setlist.get("tracks", []):
            path = t.get("file_path") or ""
            if not path:
                missing.append(t.get("title") or "Unknown")
                continue
            location, ok = resolve(path)
            if location not in track_ids:
                attrs = {"Name": t.get("title") or "", "Artist": t.get("artist") or ""}
                if t.get("duration_seconds"):
                    attrs["TotalTime"] = int(t["duration_seconds"])
                if t.get("bpm"):
                    attrs["AverageBpm"] = float(t["bpm"])
                # pyrekordbox's encoder prepends "file://localhost/" for
                # Windows paths ("C:/..."); strip the macOS leading slash so
                # the result is Rekordbox's own "file://localhost/Users/...",
                # not "file://localhost//Users/..." (which won't match).
                xml_location = location.lstrip("/") if location.startswith("/") else location
                track_ids[location] = int(xml.add_track(xml_location, **attrs)["TrackID"])
                title = t.get("title") or os.path.basename(path)
                if not os.path.exists(location):
                    missing.append(title)
                elif ok:
                    matched += 1
                else:
                    unmatched.append(title)
            playlist.add_track(track_ids[location])

    out = Path(output_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    xml.save(str(tmp))
    os.replace(tmp, out)  # atomic: Rekordbox never sees a half-written file

    return {
        "outputPath": str(out),
        "playlistCount": len(setlists),
        "trackCount": len(track_ids),
        "matchedCount": matched,  # linked to an existing collection track
        "newTrackTitles": unmatched,
        "missingTitles": missing,
    }
