"""Release metadata (label, release, year, genres) from MusicBrainz.

Used for track info and as a small boost in "Sounds Like" (same label,
shared genres). The sound fingerprint does the real work: on a real house
/ minimal library only ~25% of tracks match - bootlegs, edits, free
downloads and small-label promos mostly aren't in MusicBrainz.

Etiquette (https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting):
at most ~1 request/second, a descriptive User-Agent, and backing off on
503 ("server busy" - which in testing happens a lot). Only artist + title
are sent; the User-Agent is a generic app name (no personal details).

Results - matches AND misses - are cached by track id, so each track is
looked up once, ever (unless the cache is deleted).
"""
from __future__ import annotations

import json
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

_CACHE = Path.home() / "Library" / "Application Support" / "Crossfade" / "musicbrainz_cache.json"
_API = "https://musicbrainz.org/ws/2"
_USER_AGENT = "Crossfade/1.0 (macOS DJ setlist app)"
_MIN_INTERVAL = 1.1
_MIN_SCORE = 90

_last_request = 0.0


def load_cache() -> dict:
    try:
        return json.loads(_CACHE.read_text())
    except (OSError, ValueError):
        return {}


def save_cache(cache: dict) -> None:
    _CACHE.parent.mkdir(parents=True, exist_ok=True)
    tmp = _CACHE.with_suffix(".tmp")
    tmp.write_text(json.dumps(cache))
    tmp.replace(_CACHE)


def _get(path: str) -> dict | None:
    """GET with rate limiting and 503 backoff. None = gave up (busy/error)."""
    global _last_request
    for backoff in (0, 5, 10, 20, 40):
        if backoff:
            time.sleep(backoff)
        wait = _MIN_INTERVAL - (time.monotonic() - _last_request)
        if wait > 0:
            time.sleep(wait)
        _last_request = time.monotonic()
        request = urllib.request.Request(
            f"{_API}/{path}", headers={"User-Agent": _USER_AGENT, "Accept": "application/json"}
        )
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return json.load(response)
        except urllib.error.HTTPError as exc:
            if exc.code in (503, 429):
                continue
            return None
        except (urllib.error.URLError, TimeoutError, ValueError):
            return None
    return None


def _clean_title(title: str) -> str:
    # "(Original Mix)" / "(Extended Mix)" are Beatport-isms MusicBrainz
    # titles don't carry; remix names ("(Format:B Remix)") are kept.
    return re.sub(r"\s*[\(\[](original|extended|club)( mix)?[\)\]]", "", title, flags=re.I).strip()


def _clean_artist(artist: str) -> str:
    # First credited artist; drop Beatport-style country tags "(BR)".
    first = re.split(r"[,，&]| feat\.? | ft\.? | x ", artist)[0]
    return re.sub(r"\s*\([A-Z]{2,3}\)", "", first).strip()


def _quote(value: str) -> str:
    return value.replace("\\", "").replace('"', '\\"')


def lookup(title: str, artist: str) -> dict | None:
    """{"matched": True, "mbid", "release", "year", "label", "genres"} /
    {"matched": False}, or None if MusicBrainz couldn't be reached
    (caller should not cache that - try again another time)."""
    t, a = _clean_title(title), _clean_artist(artist)
    if not t or not a or a.lower() == "unknown":
        return {"matched": False}
    query = f'recording:"{_quote(t)}" AND artist:"{_quote(a)}"'
    found = _get("recording?fmt=json&limit=1&query=" + urllib.parse.quote(query))
    if found is None:
        return None
    recordings = found.get("recordings") or []
    if not recordings or recordings[0].get("score", 0) < _MIN_SCORE:
        return {"matched": False}
    rec = recordings[0]
    releases = rec.get("releases") or []
    # Prefer the earliest dated release (the original, not a compilation).
    releases.sort(key=lambda r: r.get("date") or "9999")
    release = releases[0] if releases else {}
    info = {
        "matched": True,
        "mbid": rec["id"],
        "release": release.get("title"),
        "year": int(release["date"][:4]) if (release.get("date") or "")[:4].isdigit() else None,
        "label": None,
        "genres": [],
    }
    if release.get("id"):
        detail = _get(f"release/{release['id']}?fmt=json&inc=labels+release-groups+genres")
        if detail:
            labels = [li.get("label", {}).get("name") for li in detail.get("label-info") or []]
            info["label"] = next((name for name in labels if name and name != "[no label]"), None)
            genres = (detail.get("release-group") or {}).get("genres") or detail.get("genres") or []
            info["genres"] = [g["name"] for g in sorted(genres, key=lambda g: -g.get("count", 0))][:5]
    return info
