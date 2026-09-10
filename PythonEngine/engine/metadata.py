"""Reads embedded title/artist tags from an audio file, so the library
shows real track info instead of a raw filename with "Unknown" artist.

Falls back gracefully when tags are missing or the file format isn't
tag-readable - not every downloaded file is properly tagged, and this
should never be the reason a file fails to import.
"""
from __future__ import annotations

from pathlib import Path


def read_tags(path: str) -> dict:
    """Returns {"title": str, "artist": str}. Falls back to a title
    parsed from the filename and "Unknown" artist when tags are missing
    or unreadable.
    """
    fallback_title, fallback_artist = _guess_from_filename(path)

    try:
        from mutagen import File as MutagenFile
    except ImportError:
        return {"title": fallback_title, "artist": fallback_artist}

    try:
        audio = MutagenFile(path, easy=True)
    except Exception:
        return {"title": fallback_title, "artist": fallback_artist}

    if audio is None or audio.tags is None:
        return {"title": fallback_title, "artist": fallback_artist}

    title = _first_tag(audio.tags, "title") or fallback_title
    artist = _first_tag(audio.tags, "artist") or fallback_artist
    return {"title": title, "artist": artist}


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
