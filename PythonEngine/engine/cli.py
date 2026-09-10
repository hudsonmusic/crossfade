#!/usr/bin/env python3
"""Single entry point the Swift app calls (see Sources/Crossfade/Services/EngineBridge.swift).

Protocol: one JSON object on stdin, one JSON object on stdout, process
exits after handling one command. Keeping this the only surface Swift
talks to means everything else in engine/ is free to change without
touching the Swift side.

Commands:
  {"action": "analyze", "folder": "<path>"}
      -> {"tracks": [Track, ...]}  (walks the folder for audio files, runs
         analysis.py + vibe.py on each)

  {"action": "analyze", "files": ["<path>", ...]}
      -> {"tracks": [Track, ...]}  (same as above, but for an explicit
         list of files rather than a folder walk - used by drag-and-drop
         import)

  {"action": "suggest_openers", "track_ids": [...] (optional), "limit": 5}
      -> {"suggestions": [{"id": ..., "score": ...}, ...]}
      Ranks tracks (from the cache, or the given pool) by how good an
      opener each would make. Lower score = better.

  {"action": "suggest_next", "track_ids": [...], "current_track_id": "<id>" (optional), "limit": 5}
      -> {"suggestions": [{"id": ..., "score": ...}, ...]}
      Ranks candidate tracks by how well each would follow
      current_track_id. With no current_track_id, falls back to opener
      suggestions (an empty setlist has no "next" to follow).

  {"action": "import_rekordbox", "database_path": "<path>" (optional)}
      -> {"tracks": [Track, ...]}  (Track.vibe is null here; vibe is
         computed lazily elsewhere once a track is actually used)

  {"action": "sequence", "track_ids": [...], "pinned": {"<id>": <index>}}
      -> {"ordered_track_ids": [...]}
      Looks up track data from a local cache written by prior
      analyze/import_rekordbox calls (see _TRACK_CACHE_PATH) so the
      Swift side doesn't need to resend full track payloads for
      sequencing.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

from . import analysis, genre, metadata, rekordbox_import, sequencer, vibe

AUDIO_EXTENSIONS = {".mp3", ".wav", ".aiff", ".aif", ".flac", ".m4a"}
_TRACK_CACHE_PATH = Path.home() / "Library" / "Application Support" / "Crossfade" / "track_cache.json"


def _load_cache() -> dict:
    if _TRACK_CACHE_PATH.exists():
        return json.loads(_TRACK_CACHE_PATH.read_text())
    return {}


def _save_cache(cache: dict) -> None:
    _TRACK_CACHE_PATH.parent.mkdir(parents=True, exist_ok=True)
    _TRACK_CACHE_PATH.write_text(json.dumps(cache))


def _track_id_for_path(path: Path) -> str:
    return f"file:{path.resolve()}"


def _emit_progress(current: int, total: int, label: str = "") -> None:
    """One line on stderr, read incrementally by EngineBridge.swift and
    surfaced in the UI as a progress bar. Deliberately NOT on stdout -
    stdout is reserved for the single final JSON result.
    """
    print(f"PROGRESS {current}/{total} {label}", file=sys.stderr, flush=True)


def handle_analyze(command: dict) -> dict:
    if "files" in command:
        # Explicit file list (e.g. drag-and-dropped from Finder) - no
        # folder walk, just filter to audio files we know how to read.
        files = [Path(p) for p in command["files"] if Path(p).suffix.lower() in AUDIO_EXTENSIONS]
    else:
        folder = Path(command["folder"])
        files = [p for p in folder.rglob("*") if p.suffix.lower() in AUDIO_EXTENSIONS]
    total = len(files)
    _emit_progress(0, total, "scanning folder")

    cache = _load_cache()
    tracks = []
    for i, path in enumerate(files):
        _emit_progress(i, total, path.name)
        track_id = _track_id_for_path(path)
        try:
            audio_info = analysis.analyze_file(str(path))
            vibe_info = vibe.extract_vibe(str(path))
        except Exception as exc:  # noqa: BLE001 - one bad file shouldn't kill the batch
            print(f"warning: failed to analyze {path}: {exc}", file=sys.stderr)
            continue

        tags = metadata.read_tags(str(path))

        # Prefer BPM/key already written by a professional analysis tool
        # (Mixed In Key, Rekordbox, Serato, Traktor all tag these) over
        # re-detecting from raw audio - it's both faster and more
        # trustworthy when it's there.
        embedded = metadata.read_embedded_analysis(str(path))
        bpm = embedded["bpm"] if embedded["bpm"] is not None else audio_info["bpm"]
        key = embedded["key"] if embedded["key"] is not None else audio_info["key"]

        genre_info = genre.detect_genre(str(path))

        track = {
            "id": track_id,
            "title": tags["title"],
            "artist": tags["artist"],
            "filePath": str(path),
            "bpm": bpm,
            "key": key,
            "vibe": vibe_info,
            "genre": genre_info["label"] if genre_info else None,
            "source": "analyzedLocally",
            "durationSeconds": audio_info["duration_seconds"],
        }
        tracks.append(track)
        cache[track_id] = track

    _emit_progress(total, total, "done")
    _save_cache(cache)
    return {"tracks": tracks}


def handle_import_rekordbox(command: dict) -> dict:
    _emit_progress(0, 1, "connecting to Rekordbox library")
    database_path = command.get("database_path")
    playlist_id = command.get("playlist_id")

    # Progress streams live from import_library/import_playlist itself
    # now (see the PERFORMANCE note in rekordbox_import.py) rather than
    # only after the whole library has already loaded - previously the
    # app looked frozen for the entire import because nothing was
    # reported until raw_tracks was fully built.
    def report(index: int, total: int, raw: dict) -> None:
        if index == 1 or index % 25 == 0 or index == total:
            _emit_progress(index, total, raw.get("title", ""))

    if playlist_id:
        raw_tracks = rekordbox_import.import_playlist(playlist_id, database_path, on_track=report)
    else:
        raw_tracks = rekordbox_import.import_library(database_path, on_track=report)
    total = len(raw_tracks)

    cache = _load_cache()
    tracks = []
    for raw in raw_tracks:
        track = {
            "id": raw["id"],
            "title": raw["title"],
            "artist": raw["artist"],
            "filePath": raw["file_path"],
            "bpm": raw["bpm"],
            "key": raw["key"],
            "vibe": None,
            "source": "rekordbox",
            "durationSeconds": raw["duration_seconds"],
        }
        tracks.append(track)
        cache[track["id"]] = track

    _emit_progress(total, total, "done")
    _save_cache(cache)
    return {"tracks": tracks}


def handle_list_rekordbox_playlists(command: dict) -> dict:
    database_path = command.get("database_path")
    playlists = rekordbox_import.list_playlists(database_path)
    return {"playlists": playlists}


def handle_sequence(command: dict) -> dict:
    cache = _load_cache()
    track_ids = command["track_ids"]
    tracks = [cache[tid] for tid in track_ids if tid in cache]

    missing = set(track_ids) - {t["id"] for t in tracks}
    if missing:
        print(f"warning: {len(missing)} track(s) missing from cache, excluded from sequencing", file=sys.stderr)

    pinned = command.get("pinned", {})
    ordered_ids = sequencer.sequence(tracks, pinned=pinned)
    return {"ordered_track_ids": ordered_ids}


def handle_suggest_openers(command: dict) -> dict:
    cache = _load_cache()
    track_ids = command.get("track_ids")
    tracks = [cache[tid] for tid in track_ids if tid in cache] if track_ids is not None else list(cache.values())
    limit = command.get("limit", 5)
    return {"suggestions": sequencer.suggest_openers(tracks, limit=limit)}


def handle_suggest_next(command: dict) -> dict:
    cache = _load_cache()
    track_ids = command.get("track_ids")
    tracks = [cache[tid] for tid in track_ids if tid in cache] if track_ids is not None else list(cache.values())
    current_id = command.get("current_track_id")
    current = cache.get(current_id) if current_id else None
    limit = command.get("limit", 5)
    return {"suggestions": sequencer.suggest_next(tracks, current, limit=limit)}


_HANDLERS = {
    "analyze": handle_analyze,
    "import_rekordbox": handle_import_rekordbox,
    "list_rekordbox_playlists": handle_list_rekordbox_playlists,
    "sequence": handle_sequence,
    "suggest_openers": handle_suggest_openers,
    "suggest_next": handle_suggest_next,
}


def main() -> None:
    raw_input = sys.stdin.read()
    try:
        command = json.loads(raw_input)
        action = command.get("action")
        handler = _HANDLERS.get(action)
        if handler is None:
            raise ValueError(f"unknown action: {action!r}")
        result = handler(command)
    except Exception as exc:  # noqa: BLE001 - surface all errors to stderr with nonzero exit
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)

    json.dump(result, sys.stdout)


if __name__ == "__main__":
    main()
