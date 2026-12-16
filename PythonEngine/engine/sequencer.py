"""Auto-sequencing: order a pool of analyzed tracks into a set that reads
as a journey, not just a chain of locally-smooth transitions.

Two things are being optimized together:

1. **Local transition quality** - adjacent tracks should mix well
   (BPM/key/vibe compatibility). This alone is what the original version
   of this file did: build a complete graph where every pair of tracks
   has an edge weight = transition cost, then find a low-cost
   Hamiltonian path (greedy nearest-neighbor + 2-opt local search).

2. **The set's overall arc** - a DJ set isn't just a sequence of okay
   transitions, it has a shape: it opens warmer/lower-energy, builds
   through the middle, peaks late, and often eases slightly at the very
   close. A purely locally-smooth ordering has no concept of this and
   can easily front-load high energy or wander without direction. Fixed
   by adding a second cost term: how far each track's energy is from a
   *target* energy for its position in the set (see _target_energy),
   blended into the same cost function 2-opt already optimizes. A 2-opt
   segment reversal changes which tracks land in which positions, so
   this term steers the search toward good arcs without needing a
   separate optimization pass.

This is still a heuristic, not a "correct" answer - what a good arc looks
like is genuinely genre/crowd/venue dependent. The target curve below is
a reasonable general-purpose default (build-to-a-late-peak, slight
cooldown at the very end); it's the thing most worth tuning by ear once
you've run real sets through this.

Pinned tracks (user has locked a track to a specific position, e.g. "open
with this one") are handled by fixing those positions after construction
and only optimizing the order of the remaining tracks around them — see
`sequence()`.
"""
from __future__ import annotations

import math
import random

# How much the set's overall energy arc matters relative to local
# transition smoothness. 0 = pure local smoothness (old behavior), higher
# = more willing to accept a slightly rougher individual transition to
# keep the set's shape on-arc. Arbitrary starting point, worth tuning by
# ear against real sets.
_ARC_WEIGHT = 1.8

# How much slack near-best candidates get before "pick the strict best"
# becomes "pick randomly among the ones that are close enough to best".
# 0 = fully deterministic (old behavior, same input always -> same set).
# Applied during construction (nearest-neighbor start/steps) and during
# 2-opt's search order, so re-running Auto-Sequence on the same pool
# gives a different, still-good, journey each time - useful for browsing
# a few options rather than being stuck with whatever the optimizer
# happened to find first.
_RANDOM_SLACK = 0.12


def _pick_near_best(candidates: list, cost_fn) -> object:
    """Picks randomly among candidates whose cost is within _RANDOM_SLACK
    of the best cost found, rather than always the single strict best.
    Falls back to the strict best when there's only one candidate.
    """
    if len(candidates) == 1:
        return candidates[0]
    scored = [(cost_fn(c), c) for c in candidates]
    best_cost = min(cost for cost, _ in scored)
    tolerance = best_cost * _RANDOM_SLACK + 1e-6
    near_best = [c for cost, c in scored if cost <= best_cost + tolerance]
    return random.choice(near_best)


def _target_energy(fraction: float) -> float:
    """Target energy (0..1) for a track at this fractional position
    (0 = opener, 1 = closer) in the set. Builds steadily to a peak around
    80% through, then eases off slightly for the close - a common shape
    for a warm-up-to-peak-time set. Not the only valid shape (a straight
    peak-to-the-end set is also common), but a reasonable default.
    """
    if fraction <= 0.8:
        return 0.3 + 0.6 * (fraction / 0.8)
    return 0.9 - 0.2 * ((fraction - 0.8) / 0.2)


def _track_energy(track: dict) -> float | None:
    vibe = track.get("vibe")
    return vibe["energy"] if vibe else None


def _arc_cost(order: list[int], tracks: list[dict]) -> float:
    """Sum of |actual energy - target energy for that slot| across the
    whole ordering. Tracks with no vibe data (e.g. Rekordbox imports that
    haven't been locally analyzed) contribute 0 - they're scored purely
    on local transition cost instead, same as _transition_cost already
    does for missing vibe data.
    """
    n = len(order)
    if n <= 1:
        return 0.0
    total = 0.0
    for position, track_index in enumerate(order):
        energy = _track_energy(tracks[track_index])
        if energy is None:
            continue
        fraction = position / (n - 1)
        total += abs(energy - _target_energy(fraction))
    return total


def _transition_cost(a: dict, b: dict) -> float:
    """Mirrors TransitionScore.composite in Sources/Crossfade/Models/Setlist.swift.
    Keep these in sync if the weighting changes on either side.
    """
    bpm_delta = abs((a.get("bpm") or 0) - (b.get("bpm") or 0))

    key_a, key_b = a.get("key"), b.get("key")
    key_distance = _key_distance(key_a, key_b) if key_a and key_b else 2.0

    vibe_a, vibe_b = a.get("vibe"), b.get("vibe")
    vibe_distance = _vibe_distance(vibe_a, vibe_b) if vibe_a and vibe_b else 1.0

    cost = (bpm_delta / 4.0) * 0.35 + key_distance * 0.4 + vibe_distance * 0.25
    # Sound fingerprints (when the CLI attached them): keep the set in
    # one style rather than hopping between textures.
    emb_a, emb_b = a.get("embedding"), b.get("embedding")
    if emb_a is not None and emb_b is not None:
        cost += max(0.0, 0.88 - float(emb_a @ emb_b)) * 2.5
    return cost


def _key_distance(key_a: dict, key_b: dict) -> float:
    if key_a["number"] == key_b["number"] and key_a["is_major"] == key_b["is_major"]:
        return 0.0
    if key_a["number"] == key_b["number"]:
        return 1.0
    wheel_delta = min(abs(key_a["number"] - key_b["number"]), 12 - abs(key_a["number"] - key_b["number"]))
    if wheel_delta == 1 and key_a["is_major"] == key_b["is_major"]:
        return 1.5
    if wheel_delta == 1:
        return 2.5
    return 3.0 + wheel_delta


def _vibe_distance(vibe_a: dict, vibe_b: dict) -> float:
    keys = ("energy", "percussiveness", "density", "brightness")
    return math.sqrt(sum((vibe_a[k] - vibe_b[k]) ** 2 for k in keys))


def _path_cost(order: list[int], tracks: list[dict]) -> float:
    """Local transition smoothness + arc-shape cost, combined - this is
    the single objective both construction and 2-opt improvement optimize.
    """
    local = sum(_transition_cost(tracks[order[i]], tracks[order[i + 1]]) for i in range(len(order) - 1))
    return local + _ARC_WEIGHT * _arc_cost(order, tracks)


def _nearest_neighbor_order(tracks: list[dict]) -> list[int]:
    """Returns an index ordering to seed 2-opt from. Starts with whichever
    track has the lowest energy (a reasonable opener on its own, before
    arc-shaping refines things further), falling back to the old "hardest
    to place" heuristic for tracks with no energy data.
    """
    n = len(tracks)
    if n <= 2:
        return list(range(n))

    unvisited = set(range(n))
    energies = {i: _track_energy(tracks[i]) for i in unvisited}
    known_energy = [i for i in unvisited if energies[i] is not None]
    if known_energy:
        # Pick among the lowest-energy tracks (not just the single
        # lowest) so there's more than one plausible opener to land on.
        start = _pick_near_best(known_energy, lambda i: energies[i])
    else:
        candidates = list(unvisited)
        start = _pick_near_best(
            candidates,
            lambda i: -min(_transition_cost(tracks[i], tracks[j]) for j in unvisited if j != i),
        )
    order = [start]
    unvisited.remove(start)

    while unvisited:
        last = order[-1]
        candidates = list(unvisited)
        nxt = _pick_near_best(candidates, lambda j: _transition_cost(tracks[last], tracks[j]))
        order.append(nxt)
        unvisited.remove(nxt)

    return order


def _two_opt(order: list[int], tracks: list[dict], max_iterations: int = 200) -> list[int]:
    """Local search: repeatedly reverse sub-segments if doing so reduces
    total path cost (local transitions + arc shape), until no improving
    move is found or max_iterations is hit.
    """
    improved = True
    iterations = 0
    while improved and iterations < max_iterations:
        improved = False
        iterations += 1
        current_cost = _path_cost(order, tracks)
        pairs = [(i, j) for i in range(1, len(order) - 1) for j in range(i + 1, len(order))]
        random.shuffle(pairs)
        for i, j in pairs:
            candidate = order[:i] + order[i:j + 1][::-1] + order[j + 1:]
            candidate_cost = _path_cost(candidate, tracks)
            if candidate_cost < current_cost - 1e-9:
                order = candidate
                current_cost = candidate_cost
                improved = True
    return order


def sequence(tracks: list[dict], pinned: dict[str, int] | None = None) -> list[str]:
    """tracks: list of track dicts (must include at minimum "id"; bpm/key/vibe
    used when present, missing analysis is treated as a soft mismatch penalty
    rather than a crash, so partially-analyzed pools still sequence — but
    accuracy obviously improves once everything is analyzed).

    pinned: {track_id: fixed_index}. Pinned tracks are placed at those
    positions first; the remaining tracks are sequenced into the gaps
    between them, each gap solved as its own sub-problem bounded by its
    neighboring pins so the overall order still respects the pins exactly.

    Returns: ordered list of track ids.
    """
    pinned = pinned or {}
    n = len(tracks)
    if n == 0:
        return []
    if n == 1:
        return [tracks[0]["id"]]

    id_to_track = {t["id"]: t for t in tracks}
    unpinned = [t for t in tracks if t["id"] not in pinned]

    if not pinned:
        order = _nearest_neighbor_order(tracks)
        order = _two_opt(order, tracks)
        return [tracks[i]["id"] for i in order]

    # With pins: place pinned tracks at their fixed slots, then greedily
    # thread the unpinned tracks into the remaining slots - each pick
    # balances "smooth from the previous track" against "roughly the
    # right energy for how far into the set this slot is."
    result: list[str | None] = [None] * n
    for track_id, index in pinned.items():
        if 0 <= index < n:
            result[index] = track_id

    remaining = list(unpinned)
    for slot in range(n):
        if result[slot] is not None or not remaining:
            continue
        prev_id = result[slot - 1] if slot > 0 else None
        prev_track = id_to_track.get(prev_id) if prev_id else None
        target = _target_energy(slot / (n - 1)) if n > 1 else 0.5

        def score(t: dict) -> float:
            local = _transition_cost(prev_track, t) if prev_track else 0.0
            energy = _track_energy(t)
            arc = abs(energy - target) if energy is not None else 0.0
            return local + _ARC_WEIGHT * arc

        best = _pick_near_best(remaining, score)
        result[slot] = best["id"]
        remaining.remove(best)

    return [tid for tid in result if tid is not None]


def suggest_openers(tracks: list[dict], limit: int = 5, shuffle: bool = False,
                    exclude: set | None = None) -> list[dict]:
    """Ranks a pool by how good an opener each track would be: low-ish
    energy (matches _target_energy(0)), low percussiveness/density (not
    a peak-time banger), and a bit of brightness is fine (openers are
    often warm, not necessarily dark). Ties broken by lowest BPM.

    Returns [{"id": ..., "score": ...}, ...] best-first (lower score =
    better opener), truncated to `limit`. Tracks with no vibe data are
    skipped - there's nothing to judge an opener on without it.
    """
    open_target = _target_energy(0.0)
    scored = []
    for t in tracks:
        vibe = t.get("vibe")
        if not vibe:
            continue
        cost = (
            abs(vibe["energy"] - open_target) * 1.0
            + max(0.0, vibe["percussiveness"] - 0.35) * 0.6
            + max(0.0, vibe["density"] - 0.4) * 0.4
        )
        scored.append((cost, t))
    scored.sort(key=lambda pair: (pair[0], (pair[1].get("bpm") or 999)))
    return _pick(scored, limit, shuffle, exclude)


def _pick(scored: list, limit: int, shuffle: bool, exclude: set | None) -> list[dict]:
    """Best `limit` of a sorted [(cost, track)] list. With shuffle ("show
    me others"): a weighted draw from the best ~6x limit (better ones
    more likely), skipping what's on screen now."""
    if shuffle:
        exclude = exclude or set()
        pool = [pair for pair in scored[: max(25, limit * 6)] if pair[1]["id"] not in exclude] or scored[:limit]
        picked = []
        while pool and len(picked) < limit:
            weights = [1.0 / (0.05 + cost) for cost, _ in pool]
            choice = random.choices(range(len(pool)), weights=weights, k=1)[0]
            picked.append(pool.pop(choice))
        picked.sort(key=lambda pair: pair[0])
        return [{"id": t["id"], "score": cost} for cost, t in picked]
    return [{"id": t["id"], "score": cost} for cost, t in scored[:limit]]


def suggest_next(tracks: list[dict], current: dict | None, limit: int = 5,
                 shuffle: bool = False, exclude: set | None = None) -> list[dict]:
    """Ranks a pool of candidate tracks by how well each would follow
    `current` (the last track currently in the setlist, or None for "the
    setlist is empty, suggest an opener instead"). Pure local transition
    cost - no arc term, since a single suggestion doesn't know where in
    the eventual set it will land.

    Returns [{"id": ..., "score": ...}, ...] best-first, truncated to
    `limit`.
    """
    if current is None:
        return suggest_openers(tracks, limit=limit, shuffle=shuffle, exclude=exclude)
    scored = [(_transition_cost(current, t), t) for t in tracks if t["id"] != current.get("id")]
    scored.sort(key=lambda pair: pair[0])
    return _pick(scored, limit, shuffle, exclude)
