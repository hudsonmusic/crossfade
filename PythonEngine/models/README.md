Genre-classification model files (Essentia Discogs-EffNet + genre_discogs400)
are downloaded here automatically the first time genre detection runs - see
`engine/genre.py`. Nothing in this directory is committed to git (see
.gitignore); if you delete it, the next analyze run just re-downloads it.

The bundled app ships these files inside the engine (build_engine.sh
copies them in), so users never depend on the first-run download.
