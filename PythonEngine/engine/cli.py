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

  {"action": "analyze_vibe", "tracks": [{"id": ..., "filePath": ...}, ...]}
      -> {"analyzed": int, "failed": int}
      Vibe only (BPM/key already known, e.g. Rekordbox imports), in
      parallel. Per-track results stream on stderr as they finish:
      'VIBE {"id", "vibe"}' / 'VIBE_FAILED {"id", "reason"}' /
      'EMBEDDED {"id"}' (sound fingerprint stored, see similarity.py). Also
      updates the track cache used for sequencing.

  {"action": "import_rekordbox", "database_path": "<path>" (optional)}
      -> {"tracks": [Track, ...]}  (Track.vibe is null here; vibe is
         computed lazily elsewhere once a track is actually used)

  {"action": "export_rekordbox_xml", "output_path": "<path>",
   "setlists": [{"name": ..., "tracks": [{"title", "artist", "filePath",
                 "bpm", "durationSeconds"}, ...]}, ...]}
      -> {"outputPath", "playlistCount", "trackCount", "matchedCount",
          "newTrackTitles", "missingTitles"}  (see rekordbox_export.py)

  {"action": "sequence", "track_ids": [...], "pinned": {"<id>": <index>}}
      -> {"ordered_track_ids": [...]}
      Looks up track data from a local cache written by prior
      analyze/import_rekordbox calls (see _TRACK_CACHE_PATH) so the
      Swift side doesn't need to resend full track payloads for
      sequencing.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

from . import analysis, genre, index, metadata, musicbrainz, names, rekordbox_export, rekordbox_import, sequencer, similarity, suggest, vibe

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
    idx = index.AnalysisIndex()
    store = similarity.EmbeddingStore()
    tracks = []
    for i, path in enumerate(files):
        _emit_progress(i, total, path.name)
        track_id = _track_id_for_path(path)
        key = idx.key_for(str(path))
        known = idx.get(key)
        tags = metadata.read_tags(str(path))
        if command.get("clean_names", True):
            tidy = names.clean(tags["title"], tags["artist"])
            tags = {"title": tidy["title"], "artist": tidy["artist"]}
        if known.get("vibe") and known.get("duration") and "detectedBpm" in known:
            # Analyzed before (any path, any import): no audio decoding.
            embedded = metadata.read_embedded_analysis(str(path))
            track = {
                "id": track_id,
                "title": tags["title"],
                "artist": tags["artist"],
                "filePath": str(path),
                "bpm": embedded["bpm"] if embedded["bpm"] is not None else known["detectedBpm"],
                "key": embedded["key"] if embedded["key"] is not None else known.get("detectedKey"),
                "vibe": known["vibe"],
                "genre": known.get("genre"),
                "source": "analyzedLocally",
                "durationSeconds": known["duration"],
                "dateAdded": _file_date(path),
                "hasSoundProfile": key in store,
            }
            tracks.append(track)
            cache[track_id] = track
            continue
        try:
            audio_info = analysis.analyze_file(str(path))
            vibe_info = vibe.extract_vibe(str(path))
        except Exception as exc:  # noqa: BLE001 - one bad file shouldn't kill the batch
            print(f"warning: failed to analyze {path}: {exc}", file=sys.stderr)
            continue

        # Prefer BPM/key already written by a professional analysis tool
        # (Mixed In Key, Rekordbox, Serato, Traktor all tag these) over
        # re-detecting from raw audio - it's both faster and more
        # trustworthy when it's there.
        embedded = metadata.read_embedded_analysis(str(path))
        bpm = embedded["bpm"] if embedded["bpm"] is not None else audio_info["bpm"]
        music_key = embedded["key"] if embedded["key"] is not None else audio_info["key"]

        genre_info = genre.detect_genre(str(path))

        track = {
            "id": track_id,
            "title": tags["title"],
            "artist": tags["artist"],
            "filePath": str(path),
            "bpm": bpm,
            "key": music_key,
            "vibe": vibe_info,
            "genre": genre_info["label"] if genre_info else None,
            "source": "analyzedLocally",
            "durationSeconds": audio_info["duration_seconds"],
            "dateAdded": _file_date(path),
            "hasSoundProfile": key in store,
        }
        tracks.append(track)
        cache[track_id] = track
        idx.update(
            key,
            vibe=vibe_info,
            genre=track["genre"],
            detectedBpm=audio_info["bpm"],
            detectedKey=audio_info["key"],
            duration=audio_info["duration_seconds"],
        )
        if i % 50 == 0:
            idx.save()

    _emit_progress(total, total, "done")
    _save_cache(cache)
    idx.save()
    return {"tracks": tracks}


def _emit_line(tag: str, payload: dict) -> None:
    """A streamed result line on stderr (like PROGRESS), read as it
    arrives by EngineBridge.swift's onLine callback."""
    print(f"{tag} {json.dumps(payload)}", file=sys.stderr, flush=True)


def handle_analyze_vibe(command: dict) -> dict:
    """Vibe analysis for tracks that already have BPM/key (e.g. Rekordbox
    imports) but no vibe, in parallel across CPU cores.

    The whole library is handled in ONE engine run, with each result
    streamed back as it finishes (a "VIBE {...}" or "VIBE_FAILED {...}"
    line on stderr) so the app can save progress as it goes. That
    replaced batches of 96 tracks per engine launch: once per-track
    analysis got fast (~0.3s), launching the bundled engine and spawning
    its worker processes for every batch cost more than the analysis.

    Cancelling = the app terminating this process (SIGTERM): worker
    processes are stopped with it, and results so far are already saved
    (app-side, and in the track cache here).
    """
    import multiprocessing
    import os
    import signal
    from concurrent.futures import ProcessPoolExecutor, as_completed

    requested = [t for t in command.get("tracks", []) if t.get("filePath")]
    total = len(requested)
    analyzed = failed = 0
    unsaved: dict = {}
    unsaved_embeddings: dict = {}
    store = similarity.EmbeddingStore()
    idx = index.AnalysisIndex()

    def save_to_cache() -> None:
        # Results go into the analysis index (by file identity), so this
        # song is never analyzed again - whatever library it shows up in.
        if unsaved:
            for key, v in unsaved.items():
                idx.update(key, vibe=v)
            unsaved.clear()
        idx.save()
        if unsaved_embeddings:
            store.put_many(unsaved_embeddings)
            store.save()
            unsaved_embeddings.clear()

    def on_terminate(signum, frame):  # noqa: ARG001
        for child in multiprocessing.active_children():
            child.terminate()
        save_to_cache()
        os._exit(128 + signum)

    signal.signal(signal.SIGTERM, on_terminate)

    # Two phases, so the fast part finishes first: vibe for every track
    # (~0.1 s/track across workers), then EffNet sound fingerprints
    # (~0.25 s/track - the model's fixed 64-patch batch makes that a
    # floor). Each track says which it still needs.
    vibe_paths, embed_paths, ids_by_path, key_by_path = [], [], {}, {}
    for t in requested:
        path = t["filePath"]
        key = key_by_path.get(path) or idx.key_for(path)
        if key is None:
            failed += 1
            _emit_line("VIBE_FAILED", {"id": t["id"], "reason": "file not found"})
            continue
        key_by_path[path] = key
        first = path not in ids_by_path
        ids_by_path.setdefault(path, []).append(t["id"])
        known = idx.get(key)
        # Already in the index: answer from it, no audio decoding.
        if t.get("needsVibe", True) and known.get("vibe"):
            analyzed += 1
            _emit_line("VIBE", {"id": t["id"], "vibe": known["vibe"]})
        elif first and t.get("needsVibe", True):
            vibe_paths.append(path)
        if t.get("needsEmbedding", True) and key in store:
            _emit_line("EMBEDDED", {"id": t["id"]})
        elif first and t.get("needsEmbedding", True):
            embed_paths.append(path)

    total = failed + len(vibe_paths) + len(embed_paths)
    done = failed
    _emit_progress(done, total, "analyzing vibe")
    if vibe_paths or embed_paths:
        default_workers = min((os.cpu_count() or 2) - 1, 8)
        workers = max(1, min(len(vibe_paths) + len(embed_paths), int(command.get("workers") or default_workers)))
        # Parallelism comes from the worker processes, so each worker's
        # TensorFlow stays single-threaded (8 workers x all-core TF thread
        # pools thrash: measured 45 s -> 35 s per 96 tracks with this).
        # Spawned workers inherit these before importing TensorFlow.
        for var in ("TF_NUM_INTRAOP_THREADS", "TF_NUM_INTEROP_THREADS", "OMP_NUM_THREADS"):
            os.environ[var] = "1"
        os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "3")  # TensorFlow log spam
        if embed_paths and not genre.ensure_embedding_model():
            embed_paths = []  # offline on first run: vibe only, fingerprints next time
            total = failed + len(vibe_paths)
        ctx = multiprocessing.get_context("spawn")
        with ProcessPoolExecutor(max_workers=workers, mp_context=ctx) as pool:
            # Phase 1: vibe
            futures = [pool.submit(vibe.analyze_track_safe, p, False) for p in vibe_paths]
            for future in as_completed(futures):
                path, result, _, error = future.result()
                if result is not None:
                    unsaved[key_by_path[path]] = result
                for track_id in ids_by_path[path]:
                    if result is not None:
                        analyzed += 1
                        _emit_line("VIBE", {"id": track_id, "vibe": result})
                    else:
                        failed += 1
                        _emit_line("VIBE_FAILED", {"id": track_id, "reason": error or "analysis failed"})
                done += 1
                _emit_progress(done, total, "vibe - " + Path(path).name)
                if len(unsaved) >= 200:
                    save_to_cache()
            save_to_cache()

            # Phase 2: sound fingerprints (for "Sounds Like")
            futures = [pool.submit(vibe.analyze_track_safe, p, True, False) for p in embed_paths]
            for future in as_completed(futures):
                path, _, embedding, _ = future.result()
                if embedding is not None:
                    unsaved_embeddings[key_by_path[path]] = embedding
                for track_id in ids_by_path[path]:
                    if embedding is not None:
                        _emit_line("EMBEDDED", {"id": track_id})
                done += 1
                _emit_progress(done, total, "sound profile - " + Path(path).name)
                if len(unsaved_embeddings) >= 100:
                    save_to_cache()

    save_to_cache()
    return {"analyzed": analyzed, "failed": failed}


def handle_similar(command: dict) -> dict:
    """{"track_id", "file_path", "candidates": [{"id", "filePath"}], "limit"} ->
    {"available": bool, "results": [{"id", "score", "reasons"}, ...]} -
    tracks that sound most like this one: Discogs-EffNet cosine
    similarity, nudged up a little for the same label / shared genres
    when MusicBrainz knows both tracks. Profiles are looked up by file
    identity (index.py), so the app passes paths along with ids."""
    store = similarity.EmbeddingStore()
    idx = index.AnalysisIndex()
    track_id = command["track_id"]
    my_key = idx.key_for(command.get("file_path") or "")
    if my_key is None or my_key not in store:
        return {"available": False, "results": []}
    ids_by_key: dict = {}
    for c in command.get("candidates", []):
        k = idx.key_for(c.get("filePath") or "")
        if k and k != my_key:
            ids_by_key.setdefault(k, c["id"])
    idx.save()
    limit = int(command.get("limit", 10))
    # Over-fetch, then re-rank with the MusicBrainz boost.
    pairs = [(ids_by_key[k], score) for k, score in store.similar(my_key, list(ids_by_key), limit * 3)]
    mb = musicbrainz.load_cache()
    me = mb.get(track_id) or {}
    results = []
    for other_id, score in pairs:
        other = mb.get(other_id) or {}
        reasons = []
        if me.get("label") and me.get("label") == other.get("label"):
            score += 0.02
            reasons.append(f"Same label: {me['label']}")
        shared = [g for g in me.get("genres") or [] if g in (other.get("genres") or [])]
        if shared:
            score += 0.01
            reasons.append("Both " + ", ".join(shared[:2]))
        results.append({"id": other_id, "score": round(score, 4), "reasons": reasons})
    results.sort(key=lambda r: -r["score"])
    return {"available": True, "results": results[:limit]}


def handle_musicbrainz(command: dict) -> dict:
    """{"tracks": [{"id", "title", "artist"}, ...], "refresh": bool} ->
    {"matched": int, "checked": int}. Looks up each track not already in
    the cache (rate limited, ~1-3 s per track), streaming results as
    'MB {"id", "info"}' lines. Cached results are streamed immediately."""
    import os
    import signal

    cache = musicbrainz.load_cache()
    tracks = command.get("tracks", [])
    refresh = bool(command.get("refresh"))
    matched = checked = 0

    def on_terminate(signum, frame):  # noqa: ARG001
        musicbrainz.save_cache(cache)
        os._exit(128 + signum)

    signal.signal(signal.SIGTERM, on_terminate)
    total = len(tracks)
    for i, t in enumerate(tracks):
        info = None if refresh else cache.get(t["id"])
        if info is None:
            info = musicbrainz.lookup(t.get("title") or "", t.get("artist") or "")
            if info is None:  # unreachable/busy - leave uncached, try another time
                _emit_progress(i + 1, total, "MusicBrainz busy - " + (t.get("title") or ""))
                continue
            cache[t["id"]] = info
            checked += 1
            if checked % 10 == 0:
                musicbrainz.save_cache(cache)
        matched += bool(info.get("matched"))
        _emit_line("MB", {"id": t["id"], "info": info})
        _emit_progress(i + 1, total, t.get("title") or "")
    musicbrainz.save_cache(cache)
    return {"matched": matched, "checked": checked}


def _read_missing_tags(raw_tracks: list, keys: dict, idx) -> None:
    """For tracks Rekordbox has no artist for (it fell back to the
    filename), read the file's own tags - in parallel, and only once per
    file ever (remembered in the analysis index)."""
    from concurrent.futures import ThreadPoolExecutor

    todo = []
    for raw in raw_tracks:
        key = keys.get(raw.get("file_path"))
        if key and names.needs_help(raw["title"], raw["artist"]) and "tags" not in idx.get(key):
            todo.append((key, raw["file_path"]))
    if not todo:
        return
    _emit_progress(0, len(todo), "reading song tags")
    with ThreadPoolExecutor(max_workers=8) as pool:
        for n, (key, tags) in enumerate(pool.map(lambda kp: (kp[0], metadata.read_real_tags(kp[1])), todo), 1):
            idx.files.setdefault(key, {})["tags"] = tags
            idx._dirty = True
            if n % 50 == 0:
                _emit_progress(n, len(todo), "reading song tags")


def _better_name(raw: dict, known: dict) -> tuple:
    """(title, artist, label): Rekordbox's name, or the file's own tags
    when Rekordbox only had the filename, tidied up (see names.py)."""
    title, artist = raw["title"], raw["artist"]
    tags = known.get("tags") or {}
    if names.needs_help(title, artist) and tags.get("artist") and not names.is_unknown(tags["artist"]):
        title, artist = tags.get("title") or title, tags["artist"]
    cleaned = names.clean(title, artist)
    return cleaned["title"], cleaned["artist"], raw.get("label") or cleaned["label"]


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
    idx = index.AnalysisIndex()
    store = similarity.EmbeddingStore()
    tracks = []
    _emit_progress(0, total, "matching against analyzed songs")
    keys = idx.keys_for([r["file_path"] for r in raw_tracks if r.get("file_path")])
    clean_names = command.get("clean_names", True)
    if clean_names:
        _read_missing_tags(raw_tracks, keys, idx)
    for i, raw in enumerate(raw_tracks, 1):
        # Songs analyzed before (any USB, any import) come back with their
        # vibe + sound profile, so nothing is re-analyzed.
        key = keys.get(raw["file_path"]) if raw.get("file_path") else None
        known = idx.get(key)
        vibe_info = known.get("vibe")
        old = cache.get(raw["id"]) or {}
        if vibe_info is None and old.get("vibe") and old.get("filePath") == raw["file_path"]:
            vibe_info = old["vibe"]  # from before the index existed
            idx.update(key, vibe=vibe_info)
        title, artist, label = raw["title"], raw["artist"], raw.get("label")
        if clean_names:
            title, artist, label = _better_name(raw, idx.get(key))
        track = {
            "id": raw["id"],
            "title": title,
            "artist": artist,
            "originalTitle": raw["title"] if title != raw["title"] or artist != raw["artist"] else None,
            "album": raw.get("album"),
            "label": label,
            "year": raw.get("year"),
            "artworkPath": raw.get("artwork_path"),
            "dateAdded": raw.get("date_added"),
            "filePath": raw["file_path"],
            "bpm": raw["bpm"],
            "key": raw["key"],
            "vibe": vibe_info,
            "genre": known.get("genre"),
            "source": "rekordbox",
            "durationSeconds": raw["duration_seconds"],
            "phraseMood": raw.get("phraseMood"),
            "phrases": raw.get("phrases"),
            "hasSoundProfile": bool(key and key in store),
        }
        tracks.append(track)
        cache[track["id"]] = track
        if i % 100 == 0:
            _emit_progress(i, total, "matching against analyzed songs")

    _emit_progress(total, total, "done")
    _save_cache(cache)
    idx.save()
    return {"tracks": tracks}


def handle_list_rekordbox_playlists(command: dict) -> dict:
    database_path = command.get("database_path")
    return rekordbox_import.list_playlists(database_path)


def handle_export_rekordbox_xml(command: dict) -> dict:
    setlists = [
        {
            "name": s.get("name"),
            "tracks": [
                {
                    "title": t.get("title"),
                    "artist": t.get("artist"),
                    "file_path": t.get("filePath"),
                    "bpm": t.get("bpm"),
                    "duration_seconds": t.get("durationSeconds"),
                }
                for t in s.get("tracks", [])
            ],
        }
        for s in command.get("setlists", [])
    ]
    return rekordbox_export.export_xml(setlists, command["output_path"])


def handle_export_rekordbox_playlist(command: dict) -> dict:
    tracks = [
        {
            "title": t.get("title"),
            "artist": t.get("artist"),
            "file_path": t.get("filePath"),
            "duration_seconds": t.get("durationSeconds"),
        }
        for t in command.get("tracks", [])
    ]
    return rekordbox_export.export_m3u8(command.get("name") or "Crossfade Set", tracks, command["output_path"])


def _file_date(path) -> str | None:
    """When the file landed on disk (birth time), ISO, for "Recently added"."""
    from datetime import datetime
    try:
        st = os.stat(path)
        return datetime.fromtimestamp(getattr(st, "st_birthtime", st.st_mtime)).isoformat()[:19]
    except OSError:
        return None


def _pool(command: dict) -> list[dict]:
    """The tracks to rank. The app sends them directly ("tracks": id, bpm,
    key, vibe) - the old per-file cache only knows folder-imported songs,
    so Rekordbox imports were mostly invisible to openers/suggestions/
    auto-sequence. Falls back to the cache for older callers."""
    if command.get("tracks") is not None:
        return [t for t in command["tracks"] if t.get("id")]
    cache = _load_cache()
    track_ids = command.get("track_ids")
    return [cache[tid] for tid in track_ids if tid in cache] if track_ids is not None else list(cache.values())


def handle_sequence(command: dict) -> dict:
    tracks = _with_sound(_pool(command))
    track_ids = command.get("track_ids") or [t["id"] for t in tracks]

    missing = set(track_ids) - {t["id"] for t in tracks}
    if missing:
        print(f"warning: {len(missing)} track(s) missing from cache, excluded from sequencing", file=sys.stderr)

    pinned = command.get("pinned", {})
    ordered_ids = sequencer.sequence(tracks, pinned=pinned)
    return {"ordered_track_ids": ordered_ids}


def _with_sound(tracks: list[dict]) -> list[dict]:
    """Adds each track's sound fingerprint ("embedding", by its file's
    identity - see index.py) for suggestion scoring. Tracks without one
    are scored without it."""
    try:
        store = similarity.EmbeddingStore()
        if not store.ids:
            return tracks
        idx = index.AnalysisIndex()
        keys = idx.keys_for([t["filePath"] for t in tracks if t.get("filePath")])
        idx.save()
    except Exception as exc:  # noqa: BLE001 - suggestions still work without sound
        print(f"warning: sound profiles unavailable: {exc}", file=sys.stderr)
        return tracks
    for t in tracks:
        k = keys.get(t.get("filePath") or "")
        if k and k in store:
            t["embedding"] = store.vectors[store.index[k]]
    return tracks


def handle_suggest_openers(command: dict) -> dict:
    tracks = _with_sound(_pool(command))
    return {"suggestions": suggest.suggest_openers(
        tracks, limit=command.get("limit", 5),
        shuffle=bool(command.get("shuffle")), exclude=set(command.get("exclude_ids") or []))}


def handle_suggest_next(command: dict) -> dict:
    """{"tracks": pool, "track_ids": candidates, "current_track_id",
    "context_ids": set's last few (oldest first), "set_ids": whole set}"""
    tracks = _with_sound(_pool(command))
    by_id = {t["id"]: t for t in tracks}
    current_id = command.get("current_track_id")
    current = by_id.get(current_id) if current_id else None
    candidates = tracks
    if command.get("track_ids") is not None:
        allowed = set(command["track_ids"])
        candidates = [t for t in tracks if t["id"] in allowed]
    context = [by_id[i] for i in command.get("context_ids") or [] if i in by_id]
    in_set = [by_id[i] for i in command.get("set_ids") or [] if i in by_id]
    return {"suggestions": suggest.suggest_next(
        candidates, current, context=context or None, in_set=in_set or None,
        limit=command.get("limit", 8),
        shuffle=bool(command.get("shuffle")), exclude=set(command.get("exclude_ids") or []))}


def handle_bridge(command: dict) -> dict:
    """{"tracks": pool, "from_id", "to_id", "steps" (0 = auto), "set_ids",
    "track_ids" (allowed in between), "count"}
    -> {"steps": n, "routes": [{"ids": [...], "hops": [...]}]}"""
    tracks = _with_sound(_pool(command))
    by_id = {t["id"]: t for t in tracks}
    a, b = by_id.get(command.get("from_id")), by_id.get(command.get("to_id"))
    if not a or not b or not a.get("bpm") or not b.get("bpm") or not a.get("key") or not b.get("key"):
        return {"routes": []}
    in_set = [by_id[i] for i in command.get("set_ids") or [] if i in by_id]
    candidates = tracks
    if command.get("track_ids") is not None:
        allowed = set(command["track_ids"])
        candidates = [t for t in tracks if t["id"] in allowed]
    count = int(command.get("count", 3))
    steps = int(command.get("steps", 0))
    if steps > 0:
        return {"steps": steps, "routes": suggest.bridge(candidates, a, b, steps, in_set=in_set, count=count)}
    # Auto: the fewest tracks where every mix is smooth, else the count
    # whose roughest mix is clearly gentlest.
    best = None
    for n in range(1, 6):
        routes = suggest.bridge(candidates, a, b, n, in_set=in_set, count=count)
        if not routes:
            continue
        rough = max(routes[0]["hops"])
        if rough < 1.2:
            return {"steps": n, "routes": routes}
        if best is None or rough < best[0] - 0.3:
            best = (rough, n, routes)
    return {"steps": best[1], "routes": best[2]} if best else {"steps": 0, "routes": []}


_HANDLERS = {
    "analyze": handle_analyze,
    "analyze_vibe": handle_analyze_vibe,
    "export_rekordbox_playlist": handle_export_rekordbox_playlist,
    "similar": handle_similar,
    "musicbrainz": handle_musicbrainz,
    "import_rekordbox": handle_import_rekordbox,
    "list_rekordbox_playlists": handle_list_rekordbox_playlists,
    "export_rekordbox_xml": handle_export_rekordbox_xml,
    "sequence": handle_sequence,
    "suggest_openers": handle_suggest_openers,
    "suggest_next": handle_suggest_next,
    "bridge": handle_bridge,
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
