"""Good Openers, Suggested Next and the bridge finder: what a DJ would
actually reach for next, not just "close BPM and key".

A pick is scored on everything a working house/tech DJ weighs:

- **Harmony**: Camelot distance; a real key clash costs a lot more than
  a step around the wheel.
- **Tempo**: percent change (with half/double time), gentle within ~2%,
  steep beyond ~4%.
- **Sound**: Discogs-EffNet fingerprint similarity (the same one behind
  Sounds Like). Without it, "matching" tracks were no closer in sound
  than two random songs from the library.
- **Energy flow**: judged against the library's own spread (ranks, not
  raw values - analyzed energy bunches up near the top on loud masters),
  and against where the set is heading: dropping the floor hurts more
  than lifting it a little.
- **Mixability**: an intro to mix over (Rekordbox phrases), not a
  radio edit.
- **Variety**: no other version of a track already in the set, no
  artist back to back, and a list that offers real alternatives rather
  than five takes on the same idea.

Lower cost = better throughout. Tracks are dicts as LibraryStore sends
them (see enginePool), optionally with an "embedding" unit vector added
by the CLI.
"""
from __future__ import annotations

import math
import random
import re

import numpy as np

# ---------------------------------------------------------------- helpers


def _key_cost(a: dict | None, b: dict | None) -> float:
    if not a or not b:
        return 0.8
    if a["number"] == b["number"]:
        return 0.0 if a["is_major"] == b["is_major"] else 0.25
    wheel = min(abs(a["number"] - b["number"]), 12 - abs(a["number"] - b["number"]))
    same_mode = a["is_major"] == b["is_major"]
    if wheel == 1:
        return 0.35 if same_mode else 1.7
    if wheel == 2 and same_mode:
        return 2.2  # "+2" energy-boost mix - usable, but not seamless
    return 2.5 + 0.4 * wheel  # a clash


def key_distance(a: dict | None, b: dict | None) -> float:
    """The app's own scale (CamelotKey.distance), for filters and labels."""
    if not a or not b:
        return 9.0
    if a["number"] == b["number"]:
        return 0.0 if a["is_major"] == b["is_major"] else 1.0
    wheel = min(abs(a["number"] - b["number"]), 12 - abs(a["number"] - b["number"]))
    if wheel == 1:
        return 1.5 if a["is_major"] == b["is_major"] else 2.5
    return 3.0 + wheel


def _tempo_pct(a: float | None, b: float | None) -> float:
    """Percent tempo change from a to b, allowing half/double time."""
    if not a or not b:
        return 4.0
    return min(abs(b * m - a) / a * 100 for m in (1.0, 0.5, 2.0))


def _tempo_cost(a, b) -> float:
    pct = _tempo_pct(a, b)
    return 0.06 * pct * pct


def _sound_sim(a: dict, b: dict) -> float | None:
    ea, eb = a.get("embedding"), b.get("embedding")
    if ea is None or eb is None:
        return None
    return float(np.dot(ea, eb))


def _sound_cost(a: dict, b: dict) -> float:
    sim = _sound_sim(a, b)
    if sim is None:
        return 0.45
    # ~0.77 is two random songs from a house library, ~0.9 a close match;
    # under ~0.66 it's a different style altogether.
    return max(0.0, 0.9 - sim) * 5.5 + (1.0 if sim < 0.66 else 0.0)


def _texture_cost(a: dict, b: dict, have_sound: bool) -> float:
    va, vb = a.get("vibe"), b.get("vibe")
    if not va or not vb:
        return 0.3
    d = math.sqrt(sum((va[k] - vb[k]) ** 2 for k in ("percussiveness", "density", "brightness")))
    return d * (0.4 if have_sound else 1.0)


_VERSION = re.compile(r"\s*[\(\[][^\)\]]*[\)\]]")


def base_title(t: dict) -> str:
    """'Want You (Extended Mix)' and 'Want You (Original Mix)' are one song."""
    title = _VERSION.sub("", t.get("title") or "").strip().lower()
    return re.sub(r"[^a-z0-9]+", " ", title).strip()


def _artists(t: dict) -> set[str]:
    raw = (t.get("artist") or "").lower()
    return {a.strip() for a in re.split(r",|&| x | feat\.? | ft\.? | vs\.? ", raw) if a.strip()}


def _intro_cost(t: dict) -> float:
    intro = t.get("introBeats")
    if intro is None:
        return 0.15  # no phrase analysis - can't tell
    bars = intro // 4
    if bars >= 16:
        return 0.0
    if bars >= 8:
        return 0.1
    return 0.45  # little or nothing to mix over


def _length_cost(t: dict) -> float:
    seconds = t.get("durationSeconds") or 0
    if not seconds:
        return 0.0
    minutes = seconds / 60
    if minutes < 3.0:
        return 0.9  # a tool, intro or radio edit
    if minutes < 4.2:
        return 0.4
    return 0.0


class _Ranks:
    """Each track's energy/percussiveness/density as a 0-1 rank within
    the pool, so "a bit more energy" means the same on any library."""

    def __init__(self, tracks: list[dict]):
        self.r: dict[str, dict[str, float]] = {}
        for field in ("energy", "percussiveness", "density"):
            vals = sorted((t["vibe"][field], t["id"]) for t in tracks if t.get("vibe"))
            n = len(vals)
            for i, (_, tid) in enumerate(vals):
                self.r.setdefault(tid, {})[field] = i / (n - 1) if n > 1 else 0.5

        energies = sorted(t["vibe"]["energy"] for t in tracks if t.get("vibe"))
        if energies:
            q = lambda f: energies[min(len(energies) - 1, int(f * len(energies)))]
            self.median = q(0.5)
            # The library's typical spread (interquartile range), floored
            # so a tightly bunched library doesn't magnify tiny changes.
            self.spread = max(q(0.75) - q(0.25), 0.15)
        else:
            self.median, self.spread = 0.5, 0.25

    def get(self, t: dict, field: str) -> float | None:
        return self.r.get(t["id"], {}).get(field)

    def level(self, t: dict) -> float | None:
        """Energy on a scale where the library's middle half spans 0.25-0.75."""
        v = t.get("vibe")
        return None if not v else 0.5 + (v["energy"] - self.median) / self.spread * 0.5


def _or(value: float | None, default: float) -> float:
    """value unless missing - a rank of 0.0 is a real value."""
    return default if value is None else value


def _usable(t: dict) -> bool:
    return bool(t.get("bpm")) and bool(t.get("key"))


# ------------------------------------------------------------ pair cost


def pair_cost(a: dict, b: dict, ranks: _Ranks, lift: float = 0.04) -> float:
    """How well b follows a. `lift` = the energy change (in ranks) the set
    wants right now: a little up by default."""
    have_sound = a.get("embedding") is not None and b.get("embedding") is not None
    cost = (
        _key_cost(a.get("key"), b.get("key")) * 1.0
        + _tempo_cost(a.get("bpm"), b.get("bpm"))
        + _sound_cost(a, b)
        + _texture_cost(a, b, have_sound)
    )
    ea, eb = ranks.level(a), ranks.level(b)
    if ea is not None and eb is not None:
        d = eb - ea
        cost += abs(d - lift) * 0.5
        if d < -0.12:
            cost += (-d - 0.12) * 2.2  # emptying the floor
        if d > 0.3:
            cost += (d - 0.3) * 1.5  # a jarring jump
    # Ranks hide how big a change is; the raw values don't.
    va, vb = a.get("vibe"), b.get("vibe")
    if va and vb:
        raw = vb["energy"] - va["energy"]
        if raw < -0.2:
            cost += (-raw - 0.2) * 3.0
        if raw > 0.3:
            cost += (raw - 0.3) * 2.0
    return cost


# ------------------------------------------------------------ selection


def _choose(scored: list[tuple[float, dict]], limit: int, shuffle: bool, exclude: set[str],
            diverse_artists: bool = True) -> list[dict]:
    """Best `limit` of [(cost, track)], with variety: one track per
    artist and no two near-identical sounds. Shuffle draws others from
    the strong matches (weighted toward the best), skipping `exclude`."""
    scored = sorted(scored, key=lambda p: p[0])
    if shuffle:
        pool = [p for p in scored[: max(30, limit * 5)] if p[1]["id"] not in exclude] or scored[:limit]
        best = pool[0][0] if pool else 0
        weights = [math.exp(-(c - best) / 0.6) for c, _ in pool]
        order = []
        while pool:
            i = random.choices(range(len(pool)), weights=weights, k=1)[0]
            order.append(pool.pop(i))
            weights.pop(i)
        order.sort(key=lambda p: p[0])
        scored = order
    picked: list[tuple[float, dict]] = []
    seen_artists: set[str] = set()
    for cost, t in scored:
        if len(picked) == limit:
            break
        if diverse_artists and _artists(t) & seen_artists:
            continue
        if any(base_title(t) == base_title(p) for _, p in picked):
            continue
        sim_to_picked = [s for s in (_sound_sim(t, p) for _, p in picked) if s is not None]
        if sim_to_picked and max(sim_to_picked) > 0.975:
            continue
        picked.append((cost, t))
        seen_artists |= _artists(t)
    # Not enough variety available: fill from the rest.
    if len(picked) < limit:
        ids = {t["id"] for _, t in picked}
        picked += [p for p in scored if p[1]["id"] not in ids][: limit - len(picked)]
        picked.sort(key=lambda p: p[0])
    return [{"id": t["id"], "score": round(c, 4)} for c, t in picked]


# ------------------------------------------------------------ public API


def suggest_next(tracks: list[dict], current: dict | None, context: list[dict] | None = None,
                 in_set: list[dict] | None = None, limit: int = 8, shuffle: bool = False,
                 exclude: set | None = None) -> list[dict]:
    """Best tracks to follow `current` (the set's last track).

    context: the set's last few tracks, oldest first (for the energy
    trend and artist spacing). in_set: everything already in the set
    (no other versions of those songs)."""
    if current is None:
        return suggest_openers(tracks, limit=limit, shuffle=shuffle, exclude=exclude)
    context = context or [current]
    in_set = in_set or context
    ranks = _Ranks(tracks + [current] + [t for t in in_set if t.get("vibe")])

    # Where the set is heading: keep a build going, ease off after a
    # long climb, never more than a nudge either way.
    energies = [ranks.level(t) for t in context[-4:]]
    energies = [e for e in energies if e is not None]
    lift = 0.04
    if len(energies) >= 3:
        trend = (energies[-1] - energies[0]) / (len(energies) - 1)
        lift = max(-0.05, min(0.1, 0.04 + trend * 0.5))
        if energies[-1] > 0.92:
            lift = min(lift, 0.0)  # at the top already

    set_titles = {base_title(t) for t in in_set} | {base_title(current)}
    recent_artists = set().union(*(_artists(t) for t in context[-3:])) if context else set()
    set_artists = set().union(*(_artists(t) for t in in_set)) if in_set else set()
    set_ids = {t["id"] for t in in_set} | {current["id"]}

    scored = []
    for t in tracks:
        if t["id"] in set_ids or not _usable(t) or base_title(t) in set_titles:
            continue
        cost = pair_cost(current, t, ranks, lift)
        cost += _intro_cost(t) + _length_cost(t)
        artists = _artists(t)
        if artists & _artists(current):
            cost += 0.8
        elif artists & recent_artists:
            cost += 0.4
        elif artists & set_artists:
            cost += 0.15
        if t.get("favorite"):
            cost -= 0.12
        scored.append((cost, t))
    return _choose(scored, limit, shuffle, exclude or set())


def suggest_openers(tracks: list[dict], limit: int = 5, shuffle: bool = False,
                    exclude: set | None = None) -> list[dict]:
    """Tracks to open a set with: the calmer end of *this* library (by
    rank, not absolute energy), not too busy, a proper intro, full
    length, and around the library's lower-typical tempo - a warm-up
    starts a few BPM under where the night will sit."""
    usable = [t for t in tracks if _usable(t) and t.get("vibe")]
    if not usable:
        return []
    ranks = _Ranks(usable)
    bpms = sorted(t["bpm"] for t in usable)
    target_bpm = bpms[int(len(bpms) * 0.25)]
    scored = []
    for t in usable:
        e, p, d = (_or(ranks.get(t, f), 0.5) for f in ("energy", "percussiveness", "density"))
        cost = (
            e * 1.3
            + max(0.0, p - 0.5) * 0.6
            + max(0.0, d - 0.5) * 0.5
            + 0.04 * _tempo_pct(target_bpm, t["bpm"]) ** 2
            + _intro_cost(t) * 1.2
            + _length_cost(t) * 1.2
        )
        if t.get("phraseMood") in ("low", "mid"):
            cost -= 0.15
        if t.get("favorite"):
            cost -= 0.12
        scored.append((cost, t))
    return _choose(scored, limit, shuffle, exclude or set())


def bridge(tracks: list[dict], a: dict, b: dict, steps: int, in_set: list[dict] | None = None,
           count: int = 3) -> list[dict]:
    """Smoothest routes of `steps` tracks from a to b: every hop scored
    with pair_cost, plus how far each step strays from a straight walk
    (tempo, key around the wheel, energy, sound) from a to b.

    Returns [{"ids": [...], "hops": [cost, ...]}] best first."""
    in_set = in_set or []
    blocked = {t["id"] for t in in_set} | {a["id"], b["id"]}
    titles = {base_title(t) for t in in_set} | {base_title(a), base_title(b)}
    cands = [t for t in tracks if t["id"] not in blocked and _usable(t) and base_title(t) not in titles]
    lo, hi = sorted([a["bpm"], b["bpm"]])
    near = [t for t in cands if lo * 0.95 <= t["bpm"] <= hi * 1.05 or _tempo_pct(lo, t["bpm"]) < 5]
    cands = near if len(near) >= steps + 3 else cands
    if len(cands) < steps:
        return []
    ranks = _Ranks(cands + [a, b])
    ea, eb = ranks.level(a), ranks.level(b)

    def drift(t: dict, f: float) -> float:
        d = _tempo_pct(a["bpm"] + (b["bpm"] - a["bpm"]) * f, t["bpm"]) * 0.25
        ka, kb, kt = a["key"], b["key"], t["key"]
        delta = kb["number"] - ka["number"]
        delta = delta - 12 if delta > 6 else delta + 12 if delta < -6 else delta
        target = (ka["number"] - 1) + delta * f
        off = abs((kt["number"] - 1) - target) % 12
        d += min(off, 12 - off) * 0.45 + (0 if kt["is_major"] == (ka if f < 0.5 else kb)["is_major"] else 0.3)
        et = ranks.level(t)
        if ea is not None and eb is not None and et is not None:
            d += abs(et - (ea + (eb - ea) * f)) * 1.0
        # Sound: sit between the two ends.
        sa, sb = _sound_sim(t, a), _sound_sim(t, b)
        if sa is not None and sb is not None:
            d += max(0.0, 0.88 - ((1 - f) * sa + f * sb)) * 2.0
        return d

    beams = [([], [], 0.0)]
    for step in range(1, steps + 1):
        f = step / (steps + 1)
        nxt = []
        for path, hops, total in beams:
            prev = path[-1] if path else a
            used = {t["id"] for t in path}
            used_artists = set().union(*(_artists(t) for t in path)) if path else set()
            opts = []
            for t in cands:
                if t["id"] in used or any(base_title(t) == base_title(p) for p in path):
                    continue
                hop = pair_cost(prev, t, ranks, lift=0.0)
                score = hop + 0.8 * drift(t, f) + _intro_cost(t) + _length_cost(t)
                if _artists(t) & (used_artists | _artists(prev)):
                    score += 0.5
                if t.get("favorite"):
                    score -= 0.1
                opts.append((score, hop, t))
            opts.sort(key=lambda o: o[0])
            for score, hop, t in opts[:20]:
                p2, h2, tot = path + [t], hops + [hop], total + score
                if step == steps:
                    last = pair_cost(t, b, ranks, lift=0.0)
                    h2 = h2 + [last]
                    tot += last
                nxt.append((p2, h2, tot))
        nxt.sort(key=lambda x: x[2] + max(x[1]))
        beams = nxt[:60]

    chosen = []
    for path, hops, total in beams:
        ids = {t["id"] for t in path}
        if any(len(ids & {t["id"] for t in c[0]}) * 2 > steps for c in chosen):
            continue
        chosen.append((path, hops, total))
        if len(chosen) == count:
            break
    return [{"ids": [t["id"] for t in p], "hops": [round(h, 4) for h in hs]} for p, hs, _ in chosen]
