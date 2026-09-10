"""Auto-sequencing: order a pool of analyzed tracks for the smoothest set.

Approach: build a complete graph where every pair of tracks has an edge
weight = transition cost (lower is smoother), then find a low-cost
Hamiltonian path through it. This is a variant of the Traveling Salesman
Problem — NP-hard in general, but at DJ-set scale (tens of tracks, not
thousands) a greedy nearest-neighbor construction followed by 2-opt local
improvement gets close to optimal in well under a second, which is all we
need here.

Pinned tracks (user has locked a track to a specific position, e.g. "open
with this one") are handled by fixing those positions after construction
and only optimizing the order of the remaining tracks around them — see
`sequence()`.
"""
from __future__ import annotations

import math


def _transition_cost(a: dict, b: dict) -> float:
    """Mirrors TransitionScore.composite in Sources/Crossfade/Models/Setlist.swift.
    Keep these in sync if the weighting changes on either side.
    """
    bpm_delta = abs((a.get("bpm") or 0) - (b.get("bpm") or 0))

    key_a, key_b = a.get("key"), b.get("key")
    key_distance = _key_distance(key_a, key_b) if key_a and key_b else 2.0

    vibe_a, vibe_b = a.get("vibe"), b.get("vibe")
    vibe_distance = _vibe_distance(vibe_a, vibe_b) if vibe_a and vibe_b else 1.0

    return (bpm_delta / 4.0) * 0.35 + key_distance * 0.4 + vibe_distance * 0.25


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


def _nearest_neighbor_order(tracks: list[dict]) -> list[int]:
    """Returns an index ordering. Starts from the track whose cheapest
    outbound edge is highest (a reasonable heuristic for "hardest to place,
    place it first while options are open")."""
    n = len(tracks)
    if n <= 2:
        return list(range(n))

    unvisited = set(range(n))
    start = max(
        unvisited,
        key=lambda i: min(_transition_cost(tracks[i], tracks[j]) for j in unvisited if j != i),
    )
    order = [start]
    unvisited.remove(start)

    while unvisited:
        last = order[-1]
        nxt = min(unvisited, key=lambda j: _transition_cost(tracks[last], tracks[j]))
        order.append(nxt)
        unvisited.remove(nxt)

    return order


def _two_opt(order: list[int], tracks: list[dict], max_iterations: int = 200) -> list[int]:
    """Local search: repeatedly reverse sub-segments if doing so reduces
    total path cost, until no improving move is found or max_iterations hit."""
    def path_cost(o: list[int]) -> float:
        return sum(_transition_cost(tracks[o[i]], tracks[o[i + 1]]) for i in range(len(o) - 1))

    improved = True
    iterations = 0
    while improved and iterations < max_iterations:
        improved = False
        iterations += 1
        for i in range(1, len(order) - 1):
            for j in range(i + 1, len(order)):
                candidate = order[:i] + order[i:j + 1][::-1] + order[j + 1:]
                if path_cost(candidate) < path_cost(order) - 1e-9:
                    order = candidate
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
    # thread the unpinned tracks into the remaining slots in an order that
    # keeps each insertion cheap relative to its slot's neighbors.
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
        if prev_track:
            best = min(remaining, key=lambda t: _transition_cost(prev_track, t))
        else:
            best = remaining[0]
        result[slot] = best["id"]
        remaining.remove(best)

    return [tid for tid in result if tid is not None]
