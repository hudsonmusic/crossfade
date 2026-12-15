"""Reads Rekordbox's phrase analysis ("song structure": Intro / Up / Down /
Chorus / Outro ...) and beat grid from a track's ANLZ files, so the app can
show phrases and suggest phrase-aligned mix points for long blends.

Rekordbox stores per-track analysis next to the library:
  - ANLZ0000.DAT: beat grid (PQTZ tag) - one entry per beat, with its time
  - ANLZ0000.EXT: phrases (PSSI tag) - phrase start *beat numbers* + kinds

USB exports reference these via each track's `analysisDataFilePath`
(e.g. /PIONEER/USBANLZ/P01A/0002D386/ANLZ0000.DAT, relative to the drive).

This is a deliberately minimal reader instead of pyrekordbox's AnlzFile:
  - SPEED: AnlzFile parses every tag, and EXT files are mostly waveform
    data (~76 KB) - ~107 ms/track, ~5 min for a 3000-track USB. Here we
    walk the tag headers and decode only PQTZ and PSSI.
  - CORRECTNESS: exported PSSI tags are XOR-masked; pyrekordbox's unmask
    computes `mask_byte + len_entries` and only subtracts 256 once, which
    raises "byte must be in range(0, 256)" for some files (3 of 60 in
    testing). Reducing mod 256 is the correct arithmetic.

Strictly read-only: files are only opened for reading (never write to the
user's USB).

Format reference: Deep Symmetry's "Rekordbox Export Structure Analysis"
(the same source pyrekordbox's structs follow).
"""
from __future__ import annotations

import struct
from pathlib import Path

# Exported PSSI tags are masked with this pattern (+ len_entries, mod 256),
# from byte 18 of the tag onwards. Same constant as pyrekordbox.anlz.file.
_XOR_MASK = bytes.fromhex("CB E1 EE FA E5 EE AD EE E9 D2 E9 EB E1 E9 F3 E8 E9 F4 E1")

# Rekordbox phrase kinds depend on the track's "mood" (how Rekordbox
# classified the track's structure). Labels as Rekordbox shows them.
_HIGH = {1: "Intro", 2: "Up", 3: "Down", 5: "Chorus", 6: "Outro"}
_MID = {1: "Intro", 2: "Verse 1", 3: "Verse 2", 4: "Verse 3", 5: "Verse 4", 6: "Verse 5",
        7: "Verse 6", 8: "Bridge", 9: "Chorus", 10: "Outro"}
_LOW = {1: "Intro", 2: "Verse 1", 3: "Verse 1", 4: "Verse 1", 5: "Verse 2", 6: "Verse 2",
        7: "Verse 2", 8: "Bridge", 9: "Chorus", 10: "Outro"}
_MOODS = {1: ("high", _HIGH), 2: ("mid", _MID), 3: ("low", _LOW)}


def _category(label: str) -> str:
    """Collapses Rekordbox's labels into what matters when mixing house:
    intro / build / drop / breakdown / groove / outro."""
    if label == "Intro":
        return "intro"
    if label == "Outro":
        return "outro"
    if label == "Up":
        return "build"
    if label == "Chorus":
        return "drop"
    if label in ("Down", "Bridge"):
        return "breakdown"
    return "groove"  # Verse n


def _tags(data: bytes):
    """Yields (type, offset, len_tag) for each tag in an ANLZ file."""
    if data[:4] != b"PMAI":
        return
    len_header, len_file = struct.unpack(">II", data[4:12])
    i = len_header
    end = min(len_file, len(data))
    while i + 12 <= end:
        tag_type = data[i:i + 4]
        len_tag = struct.unpack(">I", data[i + 8:i + 12])[0]
        if len_tag < 12:
            return
        yield tag_type, i, len_tag
        i += len_tag


def read_beat_times(dat_path: str) -> list[float]:
    """Seconds of every beat in the beat grid (index 0 = beat 1)."""
    data = Path(dat_path).read_bytes()
    for tag_type, i, len_tag in _tags(data):
        if tag_type == b"PQTZ":
            count = struct.unpack(">I", data[i + 20:i + 24])[0]
            base = i + 24
            count = min(count, (len_tag - 24) // 8)
            return [struct.unpack(">I", data[base + n * 8 + 4:base + n * 8 + 8])[0] / 1000.0 for n in range(count)]
    return []


def read_song_structure(ext_path: str) -> dict | None:
    """{"mood": "high"|"mid"|"low", "end_beat": int, "entries": [(beat, kind), ...]}
    from the PSSI tag, or None if the track has no phrase analysis."""
    data = Path(ext_path).read_bytes()
    for tag_type, i, len_tag in _tags(data):
        if tag_type != b"PSSI":
            continue
        tag = bytearray(data[i:i + len_tag])
        len_entries = struct.unpack(">H", tag[16:18])[0]
        mood = struct.unpack(">H", tag[18:20])[0]
        if not 1 <= mood <= 3:  # masked (exported) - unmask from byte 18 on
            version = struct.unpack(">H", tag[12:14])[0]
            start = version % len(_XOR_MASK)
            for x in range(len(tag) - 18):
                tag[18 + x] ^= (_XOR_MASK[(x + start) % len(_XOR_MASK)] + len_entries) & 0xFF
            mood = struct.unpack(">H", tag[18:20])[0]
            if not 1 <= mood <= 3:
                return None
        end_beat = struct.unpack(">H", tag[26:28])[0]
        entries = []
        for n in range(len_entries):
            e = 32 + n * 24
            if e + 6 > len(tag):
                break
            _, beat, kind = struct.unpack(">HHH", tag[e:e + 6])
            entries.append((beat, kind))
        return {"mood": mood, "end_beat": end_beat, "entries": entries}
    return None


def phrases_for(dat_path: str, ext_path: str | None = None) -> dict | None:
    """Phrases with times, for the app:
    {"phraseMood": "high"|"mid"|"low",
     "phrases": [{"label", "kind", "startBeat", "beats", "start", "end"}, ...]}
    (start/end in seconds; kind is the mixing category - see _category).
    Returns None if the analysis files are missing or have no phrases.
    camelCase keys on purpose: these go straight into the Swift Track model.
    """
    ext_path = ext_path or str(Path(dat_path).with_suffix(".EXT"))
    try:
        structure = read_song_structure(ext_path)
        beats = read_beat_times(dat_path) if structure else []
    except OSError:
        return None
    if not structure or not beats or not structure["entries"]:
        return None

    mood_name, labels = _MOODS[structure["mood"]]

    def beat_time(beat_number: int) -> float:
        # Beat numbers are 1-based; clamp to the grid.
        idx = max(0, min(len(beats) - 1, beat_number - 1))
        return beats[idx]

    entries = sorted(structure["entries"])
    end_beat = max(structure["end_beat"], entries[-1][0] + 1)
    phrases = []
    for n, (beat, kind) in enumerate(entries):
        next_beat = entries[n + 1][0] if n + 1 < len(entries) else end_beat
        if next_beat <= beat:
            continue
        label = labels.get(kind, f"Phrase {kind}")
        phrases.append({
            "label": label,
            "kind": _category(label),
            "startBeat": beat,
            "beats": next_beat - beat,
            "start": round(beat_time(beat), 3),
            "end": round(beat_time(next_beat), 3),
        })
    return {"phraseMood": mood_name, "phrases": phrases} if phrases else None
