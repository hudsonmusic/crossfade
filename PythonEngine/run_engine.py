"""PyInstaller entry point. Not part of the `engine` package itself so it
can be frozen as a standalone script; it just imports and calls into it.
Run from PythonEngine/ (see build_engine.sh) so `engine` is importable.
"""
from engine.cli import main

if __name__ == "__main__":
    main()
