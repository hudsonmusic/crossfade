# Architecture

## Overview

```
+-------------------------+        JSON over stdin/stdout       +---------------------------+
|  Crossfade.app (Swift)  |  <-------------------------------->  |  PythonEngine (subprocess) |
|  SwiftUI + AppKit        |         (see Services/EngineBridge)  |  librosa / essentia /      |
|                          |                                      |  pyrekordbox / networkx    |
+-------------------------+                                      +---------------------------+
```

The Swift app owns the UI and the setlist state. It never does audio DSP
itself — it shells out to the Python engine for anything analysis- or
sequencing-related, and treats the engine as a black box that takes a JSON
request on stdin and returns a JSON response on stdout. This keeps the UI
layer thin and lets the analysis engine evolve independently (swap
librosa for essentia, add a real ML vibe model, etc.) without touching
Swift code.

Why not PythonKit / embed the interpreter? A subprocess is simpler to
reason about, easier to sandbox, easier to swap out later (e.g. for a
compiled Rust/C++ engine) and doesn't tie the app's lifecycle to a
Python runtime living inside it. Trade-off: process-launch overhead per
call, so the bridge should batch requests (e.g. "analyze these 40 files")
rather than one process spawn per track.

## Components

### Sources/Crossfade (SwiftUI app)

- `App/` — app entry point, top-level state (library, current setlist).
- `Models/` — `Track`, `KeySignature` (Camelot wheel), `VibeProfile`,
  `Setlist`, `TransitionScore`.
- `Views/` — Library browser, Track detail, Setlist builder (drag/drop +
  compatibility badges), Auto-sequence panel.
- `Services/EngineBridge.swift` — launches `PythonEngine/engine/cli.py`
  as a subprocess, sends/receives JSON, decodes into Swift models.

### PythonEngine (analysis + sequencing)

- `engine/analysis.py` — BPM + key detection from raw audio
  (librosa.beat / a key-detection algorithm — Krumhansl-Schmuckler or
  essentia's KeyExtractor). Outputs Camelot notation.
- `engine/vibe.py` — feature extraction for "vibe": spectral
  centroid/rolloff (brightness), onset density (percussiveness),
  RMS/dynamic range (energy), harmonic-to-percussive ratio (roughly:
  melodic/deep vs. driving/minimal). Produces a small feature vector per
  track. This is the part most likely to need iteration — starts as
  hand-picked DSP features, can later be replaced/augmented with a
  pretrained audio embedding model (e.g. CLAP/MusicNN) for genre/mood
  clustering.
- `engine/rekordbox_import.py` — reads track metadata (and, where
  present, BPM/key already analyzed in Rekordbox) via `pyrekordbox`,
  keyed off the Rekordbox database on your USB drive. Used as the
  preferred source when available; falls back to `analysis.py` for
  tracks Rekordbox hasn't analyzed or for files outside Rekordbox.
- `engine/sequencer.py` — given a list of analyzed tracks (+ optional
  pinned positions), produces an ordered setlist. Modeled as a graph
  where edge weight = transition cost between two tracks (harmonic
  distance on the Camelot wheel + BPM delta + vibe-vector distance,
  weighted). Sequencing is a constrained shortest-Hamiltonian-path-style
  search — greedy nearest-neighbor construction + 2-opt local
  improvement, not a full TSP solver (fine at DJ-set scale, i.e. tens of
  tracks, not thousands).
- `engine/cli.py` — the single entry point Swift calls. Reads a JSON
  command from stdin (`analyze`, `import_rekordbox`, `sequence`), writes
  a JSON result to stdout. Keeping one entry point makes the Swift side
  of the bridge trivial and keeps engine internals free to change.

## Data flow (auto-sequence path)

1. User points the app at a folder of audio files and/or their Rekordbox
   database.
2. Swift calls `cli.py import_rekordbox` (fast path for already-analyzed
   tracks) and `cli.py analyze` for anything remaining → gets back
   `Track` records with BPM, key, vibe vector.
3. User optionally pins a few tracks/positions (e.g. "open with X",
   "these two back to back").
4. Swift calls `cli.py sequence` with the track pool + pins → gets back
   an ordered `Setlist` with a per-transition compatibility score.
5. Setlist builder view renders it, editable by drag/drop; every reorder
   recomputes transition scores locally in Swift (cheap — just distance
   math over already-computed vectors, no need to call back into Python).

## Key decisions worth revisiting later

- **Vibe features are hand-picked DSP features to start**, not a trained
  classifier. This is the least certain part of the system and will
  likely need real listening/calibration against your own sense of
  "minimal deep tech" vs. "afro house" etc. Expect to tag some tracks
  yourself early on to sanity-check clustering.
- **Rekordbox DB access via `pyrekordbox`** depends on Rekordbox's DB
  format/encryption, which has changed across major versions and which
  pyrekordbox tracks closely but not always same-day. Worth confirming
  your Rekordbox version against pyrekordbox's supported versions before
  leaning on it.
- **Subprocess bridge** is simplest-thing-that-works; if per-call latency
  becomes annoying (e.g. during interactive re-sequencing), consider a
  long-lived local server (FastAPI over a unix socket) instead of
  spawning a fresh process per request.
- **Engine distribution**: the engine ships as a PyInstaller-frozen
  standalone binary (`PythonEngine/build_engine.sh` ->
  `CrossFade/PythonEngine/crossfade-engine`), not a system Python + venv
  dependency, so the built app works on a machine with no Python
  installed. Tradeoff: adds ~150-300MB to the app, since librosa pulls in
  numpy/scipy/numba/scikit-learn. `EngineBridge.swift` checks for this
  bundled binary first and falls back to the dev venv + `cli.py` when
  it's absent, so local iteration on the Python code doesn't require
  re-running PyInstaller each time - only do that when you want a change
  reflected in an actual portable build.
