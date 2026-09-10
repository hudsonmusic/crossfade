"""Quick sanity checks for the sequencer that don't require any audio
files or heavy deps (librosa/pyrekordbox) to be installed — run with:
    python3 -m pytest PythonEngine/tests/test_sequencer.py
or just: python3 PythonEngine/tests/test_sequencer.py
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from engine import sequencer  # noqa: E402


def make_track(id_, bpm, key_number, is_major, energy):
    return {
        "id": id_,
        "bpm": bpm,
        "key": {"number": key_number, "is_major": is_major},
        "vibe": {"energy": energy, "percussiveness": 0.5, "density": 0.5, "brightness": 0.5},
    }


def test_sequence_prefers_compatible_neighbors():
    # A and B are BPM/key/vibe-identical to each other; C is a big jump
    # from both. A good sequence should never place C between A and B.
    a = make_track("a", 122, 8, True, 0.5)
    b = make_track("b", 123, 8, True, 0.52)
    c = make_track("c", 145, 2, False, 0.95)

    order = sequencer.sequence([a, b, c])
    assert set(order) == {"a", "b", "c"}
    assert order.index("c") in (0, 2), f"expected c at an end, got order {order}"
    print("test_sequence_prefers_compatible_neighbors: OK", order)


def test_sequence_respects_pins():
    a = make_track("a", 120, 8, True, 0.3)
    b = make_track("b", 124, 9, True, 0.4)
    c = make_track("c", 128, 10, True, 0.5)
    d = make_track("d", 132, 11, True, 0.6)

    order = sequencer.sequence([a, b, c, d], pinned={"a": 0, "d": 3})
    assert order[0] == "a"
    assert order[3] == "d"
    assert set(order) == {"a", "b", "c", "d"}
    print("test_sequence_respects_pins: OK", order)


def test_single_and_empty():
    assert sequencer.sequence([]) == []
    assert sequencer.sequence([make_track("only", 120, 1, True, 0.5)]) == ["only"]
    print("test_single_and_empty: OK")


if __name__ == "__main__":
    test_sequence_prefers_compatible_neighbors()
    test_sequence_respects_pins()
    test_single_and_empty()
    print("all tests passed")
