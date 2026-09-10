"""Camelot Wheel key notation helpers.

Krumhansl-Schmuckler key detection (in analysis.py) gives us a pitch class
(0-11, C=0) + mode (major/minor). This maps that to Camelot notation, which
is what DJs actually think in ("8A mixes with 8A, 7A, 9A, or 8B").
"""

# Camelot wheel: maps (pitch_class, mode) -> Camelot number.
# Camelot 8B = C major, 8A = A minor (relative minor of C major), etc.
# The wheel goes clockwise through the circle of fifths.
_MAJOR_TO_CAMELOT = {
    0: 8, 7: 9, 2: 10, 9: 11, 4: 12, 11: 1,
    6: 2, 1: 3, 8: 4, 3: 5, 10: 6, 5: 7,
}
_MINOR_TO_CAMELOT = {
    9: 8, 4: 9, 11: 10, 6: 11, 1: 12, 8: 1,
    3: 2, 10: 3, 5: 4, 0: 5, 7: 6, 2: 7,
}

PITCH_CLASS_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

# Enharmonic aliases (flats) mapped to the same pitch class index as their
# sharp equivalent, so a note name spelled either way parses correctly.
_NOTE_NAME_TO_PITCH_CLASS = {name: i for i, name in enumerate(PITCH_CLASS_NAMES)}
_NOTE_NAME_TO_PITCH_CLASS.update({
    "Db": 1, "Eb": 3, "Fb": 4, "Gb": 6, "Ab": 8, "Bb": 10, "Cb": 11,
})


def to_camelot(pitch_class: int, is_major: bool) -> dict:
    """Returns {"number": int, "is_major": bool, "label": str}."""
    table = _MAJOR_TO_CAMELOT if is_major else _MINOR_TO_CAMELOT
    number = table[pitch_class % 12]
    return {
        "number": number,
        "is_major": is_major,
        "label": f"{number}{'B' if is_major else 'A'}",
    }


def from_note_name(note: str, is_major: bool) -> dict | None:
    """Converts a note name ("C", "C#", "Db", ...) + mode to Camelot
    notation. Returns None for a name we don't recognize.
    """
    pitch_class = _NOTE_NAME_TO_PITCH_CLASS.get(note.strip().capitalize())
    if pitch_class is None:
        return None
    return to_camelot(pitch_class, is_major)


def parse_key_label(label: str) -> dict | None:
    """Parses a key that's already embedded in a file's tags (e.g. the
    TKEY frame written by Mixed In Key, Rekordbox, or Serato) rather than
    re-detected from raw audio. Trusting an existing professional
    analysis, when present, beats re-guessing from the waveform.

    Accepts either Camelot notation directly ("8A", "11B") or standard
    note notation ("Am", "C#m", "Bbmin", "F", "Dmaj"). Returns None if the
    label doesn't parse as either.
    """
    import re

    text = label.strip()
    if not text:
        return None

    camelot_match = re.fullmatch(r"(\d{1,2})\s*([ABab])", text)
    if camelot_match:
        number = int(camelot_match.group(1))
        if 1 <= number <= 12:
            is_major = camelot_match.group(2).upper() == "B"
            return {"number": number, "is_major": is_major, "label": f"{number}{'B' if is_major else 'A'}"}

    note_match = re.fullmatch(r"([A-Ga-g])([#b]?)\s*(maj|major|min|minor|m)?", text)
    if note_match:
        note = note_match.group(1).upper() + note_match.group(2)
        mode = (note_match.group(3) or "").lower()
        is_major = mode not in ("min", "minor", "m")
        return from_note_name(note, is_major)

    return None
