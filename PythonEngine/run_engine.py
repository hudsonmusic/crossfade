"""PyInstaller entry point. Not part of the `engine` package itself so it
can be frozen as a standalone script; it just imports and calls into it.
Run from PythonEngine/ (see build_engine.sh) so `engine` is importable.
"""
import multiprocessing

from engine.cli import main

if __name__ == "__main__":
    # Required for multiprocessing in a PyInstaller-frozen binary: the
    # worker processes analyze_vibe spawns re-launch this executable,
    # and freeze_support() routes them to their worker code instead of
    # running main() (which would block reading a command from stdin).
    multiprocessing.freeze_support()
    main()
