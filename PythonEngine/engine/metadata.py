"""Reads embedded tags from an audio file: title/artist (so the library
shows real track info instead of a raw filename with "Unknown" artist),
plus - when present - BPM and key already written by a professional
analysis tool (Mixed In Key, Rekordbox, Serato, Traktor all write these
to standard ID3/Vorbis frames). Trusting that existing analysis, when a
track has already been through one of those tools, is both faster and
generally more reliable than re-detecting from raw audio - it's exactly
the same reasoning a working DJ already applies by hand.

Falls back gracefully when tags are missing or the file format isn't
tag-readable - not every file is properly tagged, and this should never
be the reason a file fails to import.
"""
from __future__ import annotations

from pathlib import Path

from .keys import parse_key_label


def read_tags(path: str) -> dict:
    """Returns {"title": str, "artist": str}. Falls back to a title
    parsed from the filename and "Unknown" artist when tags are missing
    or unreadable.
    """
    fallback_title, fallback_artist = _guess_from_filename(path)
    tags = _load_tags(path)
    if tags is None:
        return {"title": fallback_title, "artist": fallback_artist}

    title = _first_tag(tags, "title") or fallback_title
    artist = _first_tag(tags, "artist") or fallback_artist
    return {"title": title, "artist": artist}


def read_real_tags(path: str) -> dict:
    """{"title", "artist", "album"} from the file's own tags only - no
    filename guessing. Missing fields are left out; {} if no tags."""
    tags = _load_tags(path)
    if tags is None:
        return {}
    out = {}
    for field in ("title", "artist", "album"):
        value = _first_tag(tags, field)
        if value:
            out[field] = value
    return out


def read_embedded_analysis(path: str) -> dict:
    """Returns {"bpm": float | None, "key": dict | None} for whatever a
    prior professional analysis already wrote into the file's tags.
    Either or both may be None - a file can have one without the other,
    or neither, in which case the caller should fall back to analyzing
    the raw audio itself.
    """
    tags = _load_tags(path)
    if tags is None:
        return {"bpm": None, "key": None}

    bpm = None
    bpm_raw = _first_tag(tags, "bpm")
    if bpm_raw:
        try:
            bpm = round(float(bpm_raw), 2)
        except ValueError:
            bpm = None

    key = None
    key_raw = _first_tag(tags, "initialkey") or _first_tag(tags, "key")
    if key_raw:
        key = parse_key_label(key_raw)

    return {"bpm": bpm, "key": key}


def _load_tags(path: str):
    try:
        from mutagen import File as MutagenFile
    except ImportError:
        return None
    try:
        audio = MutagenFile(path, easy=True)
    except Exception:
        return None
    if audio is None or audio.tags is None:
        return None
    return audio.tags


def _first_tag(tags, key: str) -> str | None:
    values = tags.get(key)
    if not values:
        return None
    value = values[0] if isinstance(values, list) else values
    value = str(value).strip()
    return value or None


def _guess_from_filename(path: str) -> tuple[str, str]:
    """Many DJ downloads are named "Artist - Title.ext" - parse that
    pattern when present, since it's a much better fallback than dumping
    the whole filename (label/catalog junk and all) into the title field.
    """
    stem = Path(path).stem
    if " - " in stem:
        artist, _, title = stem.partition(" - ")
        artist, title = artist.strip(), title.strip()
        if artist and title:
            return title, artist
    return stem, "Unknown"
