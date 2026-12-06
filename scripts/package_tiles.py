"""Publish the routing graph as individually downloadable, georeferenced tiles."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import tarfile

archive, output = map(Path, sys.argv[1:])
output.mkdir(parents=True, exist_ok=True)
tiles = []
with tarfile.open(archive) as graph:
    for tile in graph:
        if not tile.isfile() or not re.fullmatch(r"[012](?:/\d{3})+\.gph", tile.name):
            continue
        level, *parts = tile.name.removesuffix(".gph").split("/")
        size = {"0": 4, "1": 1, "2": 0.25}[level]
        row, col = divmod(int("".join(parts)), int(360 / size))
        west, south = col * size - 180, row * size - 90
        asset = tile.name.replace("/", "-")
        with graph.extractfile(tile) as source, (output / asset).open("wb") as target:
            shutil.copyfileobj(source, target)
        with (output / asset).open("rb") as source:
            checksum = hashlib.file_digest(source, "sha256").hexdigest()
        tiles.append({"path": tile.name, "asset": asset, "sha256": checksum,
                      "bounds": [south, west, south + size, west + size]})

assert tiles and any(tile["path"].startswith("2/") for tile in tiles)
(output / "manifest.json").write_text(json.dumps({"tiles": tiles}) + "\n")
