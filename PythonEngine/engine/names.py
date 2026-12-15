"""Turn filename-style track names into real title / artist.

Rekordbox (and folder imports) fall back to the filename when a file has
no tags, so a library ends up with titles like
    "8A - Fleetwood Mac- Dreams (Mau P Remix)"      (no artist)
    "Kamino, Kyra Mastro 'Vertigo' (Extended Mix) [Thrive]"
    "Odd_Mob_'Don't_Stop_Make_That_Body_Rock'_Extended"
    "[goodbeats Records] Jacob Martinez - INTERGA"
This module splits those into artist + title (+ label when a [Label] tag
is present), strips DJ-prefix noise (Camelot key, BPM), copy suffixes
("-1") and underscores. Names that already look clean are left alone.
"""
from __future__ import annotations

import re

_KEY_PREFIX = re.compile(r"^\s*(?:\d{1,2}[ABab]|[A-G](?:[#b]m?|m))\s*[-–—_|]\s*")
_BPM_PREFIX = re.compile(r"^\s*\d{2,3}(?:\.\d)?\s*(?:bpm)?\s*[-–—_|]\s*", re.I)
_SIDE_PREFIX = re.compile(r"^\s*[A-D]\d\s*[-–.)]\s*")  # vinyl side "A1 - "
_UNKNOWN_ARTIST_PREFIX = re.compile(r"^\s*unknown(?: artist)?\s*[-–—]\s*", re.I)
_LEADING_LABEL = re.compile(r"^\s*\[([^\]]{2,40})\]\s*")
_TRAILING_LABEL = re.compile(r"\s*\[([^\]]{2,40})\]\s*$")
_COPY_SUFFIX = re.compile(r"\s*-\d$|\s+copy\s*\d*$|\s*\(\d\)$", re.I)
# Closing quote must be followed by space / bracket / end, so the
# apostrophe in "Don't" isn't taken as the end of the title.
_QUOTED = re.compile(r"^(?P<artist>[^'\"‘“]{2,80}?)\s*['‘\"“](?P<title>.+?)['’\"”](?=\s|$|[\(\[])\s*(?P<rest>.*)$")
_SEPARATOR = re.compile(r"\s+[-–—]\s+|\s*[-–—]\s+(?=\S)|(?<=\S)\s+[-–—]\s*")
_UNKNOWN = {"", "unknown", "unknown artist", "various", "various artists", "va"}


def _tidy(s: str) -> str:
    s = s.replace("_", " ")
    s = re.sub(r"\s{2,}", " ", s)
    return s.strip(" -–—")


def is_unknown(artist: str | None) -> bool:
    return (artist or "").strip().lower() in _UNKNOWN


_is_unknown = is_unknown


def needs_help(title: str, artist: str | None) -> bool:
    """True when the name looks filename-derived (no artist)."""
    return is_unknown(artist)


def _strip_prefixes(s: str) -> str:
    for _ in range(3):  # "8A - 128 - Artist - Title", "A1 - Unknown Artist - Title"
        new = _BPM_PREFIX.sub("", _KEY_PREFIX.sub("", s, count=1), count=1)
        new = _UNKNOWN_ARTIST_PREFIX.sub("", _SIDE_PREFIX.sub("", new, count=1), count=1)
        if new == s:
            break
        s = new
    return s


def clean(title: str, artist: str | None) -> dict:
    """{"title", "artist", "label"} - label only when found in the name."""
    raw = (title or "").strip()
    label = None

    s = _strip_prefixes(raw)
    m = _LEADING_LABEL.match(s)
    if m:
        label, s = m.group(1).strip(), s[m.end():]
    m = _TRAILING_LABEL.search(s)
    if m and not re.search(r"(?i)remix|edit|mix|bootleg|vip", m.group(1)):
        # "[Dom Recs]" is a label; "[Mau P Remix]" is part of the title.
        label, s = label or m.group(1).strip(), s[: m.start()]
    s = re.sub(r"\.(?:wav|mp3|aiff?|flac|m4a|aac|ogg)$", "", s, flags=re.I)
    s = _COPY_SUFFIX.sub("", s)
    s = s.replace("_", " ")

    if not _is_unknown(artist):
        # Artist already known: only tidy the title (and drop a repeated
        # "Artist - " prefix, common in filename-derived titles).
        t = _tidy(s)
        a = artist.strip()
        if t.lower().startswith(a.lower()):
            rest = t[len(a):]
            sep = _SEPARATOR.match(rest) or re.match(r"^\s*[-–—]\s*", rest)
            if sep and rest[sep.end():].strip():
                t = rest[sep.end():].strip()
        return {"title": t or raw, "artist": a, "label": label}

    # Unknown artist: try "Artist 'Title' (Mix)" first, then "Artist - Title".
    m = _QUOTED.match(s)
    if m and m.group("artist").strip():
        t = _tidy(m.group("title") + (" " + m.group("rest") if m.group("rest") else ""))
        return {"title": t, "artist": _tidy(m.group("artist")), "label": label}

    parts = _SEPARATOR.split(s, maxsplit=1)
    if len(parts) == 2 and parts[0].strip() and parts[1].strip():
        a, t = _tidy(parts[0]), _tidy(parts[1])
        # A "track number" or key fragment is not an artist.
        if not re.fullmatch(r"\d{1,3}|[A-D]\d|\d{1,2}[AB]", a):
            return {"title": t, "artist": a, "label": label}
    return {"title": _tidy(s) or raw, "artist": "Unknown", "label": label}
