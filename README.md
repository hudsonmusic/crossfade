# Crossfade

A macOS app that helps DJs build setlists that actually flow.

Feed it a pool of tracks (or point it at your Rekordbox library on your USB
drive), and it:

1. **Analyzes** each track — BPM, musical key (Camelot notation), and a
   "vibe" profile (energy, density/minimalism, percussiveness, etc.)
2. **Lets you build manually** — browse/filter/sort your analyzed library
   and drag tracks into an ordered setlist, with live compatibility
   feedback (key clash warnings, BPM jump warnings, vibe mismatch warnings).
3. **Auto-sequences** — given a pool of tracks (and optionally some pinned
   tracks/order constraints), generates a full setlist ordered for smooth
   harmonic + BPM + vibe transitions.

## Why both manual and auto?

Manual mode is for when you know roughly what you want and just need good
data (key/BPM/vibe at a glance) plus a sanity check on transitions. Auto
mode is for "here's 40 tracks I downloaded this week, give me a set."
Both modes share the same analysis engine and compatibility scoring, so
auto-generated sets can always be tweaked manually afterward.

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Short version: a native SwiftUI app (Sources/Crossfade) provides the UI,
and a bundled Python engine (PythonEngine/) does the audio analysis and
sequencing, invoked as a subprocess and communicating over JSON.

## Status

Early scaffold. Nothing is wired to real audio analysis yet — see
docs/ARCHITECTURE.md for the current stub state and next steps.

## Getting started (on your Mac, not in this sandbox)

```bash
# Python engine (dev mode - lets Xcode/the app run against your venv directly)
cd PythonEngine
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

Open `CrossFade.xcodeproj` in Xcode and run (⌘R). In dev mode the app
shells out to this venv's `python3` + `engine/cli.py` directly, so you can
edit the Python engine and just relaunch to see changes - no rebuild step.

### Bundling the engine into the app (for a real, portable build)

The dev-mode venv only exists on your machine at a fixed path, so it's
not something you can ship. When you want the app to be self-contained
(no Python install required on whatever Mac runs it), compile the engine
into a standalone binary and bundle it:

```bash
./PythonEngine/build_engine.sh
```

This uses PyInstaller to freeze the Python engine (interpreter +
librosa/numpy/etc., all of it) into one executable at
`CrossFade/PythonEngine/crossfade-engine`. Xcode's file-system-synced
project groups pick up anything in that folder automatically, so just
rebuild in Xcode (⌘B) afterward and the binary gets bundled into the
app's Resources - the running app will then use it instead of the venv.

Run the build script again any time you change the Python engine code
and want that change to show up in an actual built app; Xcode does not
do this automatically, and the bundled binary is gitignored (it's a
build artifact, not source) so it won't show up as a diff.
