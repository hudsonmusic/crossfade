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
pyinstaller --onefile --clean --noconfirm \
    --name crossfade-engine \
    --distpath dist \
    --workpath build \
    --specpath build \
    run_engine.py

DEST="../CrossFade/PythonEngine"
mkdir -p "$DEST"
cp dist/crossfade-engine "$DEST/crossfade-engine"
chmod +x "$DEST/crossfade-engine"

echo "Done. Bundled binary at CrossFade/PythonEngine/crossfade-engine"
echo "Rebuild the app in Xcode to pick it up."
