#!/bin/bash
# Rebuild the standalone Python engine binary and drop it where Xcode
# will pick it up automatically as a bundled app resource.
#
# Run this from PythonEngine/ (or anywhere — it cd's itself), any time
# the Python engine code changes and you want the change reflected in
# the actual .app bundle. Local `swift`/Xcode iteration without running
# this still works against the dev venv (see EngineBridge.swift).
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -d .venv ]; then
    echo "No .venv found — run the setup in README.md first (venv + pip install -r requirements.txt)."
    exit 1
fi

source .venv/bin/activate
pip install --quiet pyinstaller

echo "Building standalone engine binary with PyInstaller…"
# --onedir, not --onefile: a one-file build unpacks ~180 MB into a temp
# folder on EVERY engine call (~3.6 s each). The folder is shipped as
# "crossfade-engine.bundle" so Xcode copies it whole instead of flattening.
pyinstaller --onedir --clean --noconfirm \
    --name crossfade-engine \
    --distpath dist \
    --workpath build \
    --specpath build \
    run_engine.py

DEST="../CrossFade/PythonEngine"
mkdir -p "$DEST"
rm -rf "$DEST/crossfade-engine"
# Stray copies ("crossfade-engine 2.bundle" from Finder/iCloud conflicts)
# would be shipped inside the app too - tripling its size.
find "$DEST" -maxdepth 1 -name 'crossfade-engine *.bundle' -exec rm -rf {} +
# Update the folder in place (rsync --delete) rather than delete and
# re-copy it: on an iCloud-synced Desktop, a deleted-then-recreated
# folder comes back later as "crossfade-engine 2.bundle".
mkdir -p "$DEST/crossfade-engine.bundle"
rsync -a --delete --exclude models/ dist/crossfade-engine/ "$DEST/crossfade-engine.bundle/"
chmod +x "$DEST/crossfade-engine.bundle/crossfade-engine"
# Ship the Essentia models (~20 MB) so sound profiles and genres never
# depend on a first-run download (it can time out on some networks).
mkdir -p "$DEST/crossfade-engine.bundle/models"
cp models/discogs-effnet-bs64-1.pb models/genre_discogs400-discogs-effnet-1.pb \
   models/genre_discogs400-discogs-effnet-1.json "$DEST/crossfade-engine.bundle/models/"

echo "Done. Bundled engine at CrossFade/PythonEngine/crossfade-engine.bundle"
echo "Rebuild the app in Xcode to pick it up."
