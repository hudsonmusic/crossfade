"""Suggestion rules that must never regress (run: python tests/test_suggest.py)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from engine import suggest  # noqa: E402


def t(id, title, artist, bpm, key, energy, perc=0.45, dens=0.2, intro=64, minutes=6.0):
    return {"id": id, "title": title, "artist": artist, "bpm": bpm,
            "key": {"number": key[0], "is_major": key[1]},
            "vibe": {"energy": energy, "percussiveness": perc, "density": dens, "brightness": 0.4},
            "introBeats": intro, "durationSeconds": minutes * 60}


def library():
    return [
        t("cur", "Want You", "Kidoo", 128, (6, False), 0.70),
        t("ext", "Want You (Extended Mix)", "Kidoo", 128, (6, False), 0.72),
        t("same_artist", "Acustica", "Kidoo", 128, (6, False), 0.72),
        t("good1", "Rolling", "Alpha", 128, (6, False), 0.74),
        t("good2", "Groove", "Beta", 127, (5, False), 0.75),
        t("clash", "Clash", "Gamma", 128, (12, True), 0.74),
        t("drop", "Ambient", "Delta", 128, (6, False), 0.05),
        t("fast", "Fast", "Eps", 140, (6, False), 0.74),
        t("edit", "Radio", "Zeta", 128, (6, False), 0.74, minutes=2.5),
    ]


def test_next_never_suggests_another_version_or_the_set():
    lib = library()
    cur = lib[0]
    res = [r["id"] for r in suggest.suggest_next(lib[1:], cur, limit=8)]
    assert "ext" not in res, res
    assert "cur" not in res, res


def test_next_ranks_sensible_tracks_first():
    lib = library()
    res = [r["id"] for r in suggest.suggest_next(lib[1:], lib[0], limit=3)]
    assert res[:2] == ["good1", "good2"], res
    for bad in ("clash", "drop", "fast", "edit"):
        assert bad not in res, (bad, res)


def test_openers_keep_the_calmest_track():
    # Rank 0.0 is a real value, not "missing" (regression).
    lib = [t(f"x{i}", f"T{i}", f"A{i}", 126, (i % 12 + 1, False), 0.5 + i * 0.05) for i in range(8)]
    res = [r["id"] for r in suggest.suggest_openers(lib, limit=3)]
    assert res[0] == "x0", res


def test_bridge_walks_the_wheel():
    lib = [t(f"k{n}", f"Step {n}", f"Artist {n}", 125 + (n - 3), (n, False), 0.5 + n * 0.04) for n in range(3, 10)]
    a, b = lib[0], lib[-1]
    routes = suggest.bridge(lib, a, b, steps=5, count=1)
    assert routes and routes[0]["ids"] == ["k4", "k5", "k6", "k7", "k8"], routes


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
