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


def to_camelot(pitch_class: int, is_major: bool) -> dict:
    """Returns {"number": int, "is_major": bool, "label": str}."""
    table = _MAJOR_TO_CAMELOT if is_major else _MINOR_TO_CAMELOT
    number = table[pitch_class % 12]
    return {
        "number": number,
        "is_major": is_major,
        "label": f"{number}{'B' if is_major else 'A'}",
    }
