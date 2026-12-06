#!/usr/bin/env bash
set -euo pipefail

output="$(realpath -m "$1")"
mkdir -p "$output/tiles"
image=ghcr.io/valhalla/valhalla:3.9.2

if [[ -n "${ADELAIDE_BASE_RELEASE:-}" ]]; then
  for asset in adelaide-tiles.tar adelaide-source.osm.pbf; do
    curl --fail --silent --show-error --location --retry 3 \
      "$ADELAIDE_BASE_RELEASE/$asset" -o "$output/$asset"
  done
else
  curl --fail --silent --show-error --location --retry 3 \
    https://download.geofabrik.de/australia-oceania/australia/south-australia-latest.osm.pbf \
    -o "$output/south-australia.osm.pbf"

  # The extract extends beyond the user-facing pilot area to keep edge routes connected.
  osmium extract --bbox 138.52,-35.01,138.70,-34.84 --strategy complete_ways \
    "$output/south-australia.osm.pbf" --output "$output/adelaide-source.osm.pbf"

fi
python3 scripts/build_crossings.py "$output/adelaide-source.osm.pbf" "$output/adelaide-crossings.json"

run_valhalla() {
  docker run --rm --user "$(id -u):$(id -g)" --volume "$output:/data" "$image" "$@"
}

run_valhalla valhalla_build_config \
  --mjolnir-tile-dir /data/tiles --mjolnir-tile-extract /data/adelaide-tiles.tar --mjolnir-admin /data/admins.sqlite \
  > "$output/valhalla.json"
if [[ -z "${ADELAIDE_BASE_RELEASE:-}" ]]; then
  run_valhalla valhalla_build_admins -c /data/valhalla.json /data/adelaide-source.osm.pbf
  run_valhalla valhalla_build_tiles -c /data/valhalla.json /data/adelaide-source.osm.pbf
  run_valhalla valhalla_build_extract -c /data/valhalla.json
fi

# Route across central Adelaide against the same extract distributed to the phone.
request='{"locations":[{"lat":-34.9285,"lon":138.6007},{"lat":-34.904,"lon":138.616}],"costing":"bicycle","units":"kilometers"}'
printf '%s\n' "$request" > "$output/smoke-request.json"
run_valhalla valhalla_service /data/valhalla.json route /data/smoke-request.json \
  > "$output/smoke-route.json"
jq -e '.trip.status == 0 and ([.trip.legs[].shape | length > 0] | any)' "$output/smoke-route.json"

python3 - "$output" <<'PY'
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys

directory = Path(sys.argv[1])
manifest = {"schema": 2, "builtAt": datetime.now(timezone.utc).isoformat()}
for file_key, file_name in [("graph", "adelaide-tiles.tar"), ("crossings", "adelaide-crossings.json")]:
    with (directory / file_name).open("rb") as data:
        manifest[file_key] = {"sha256": hashlib.file_digest(data, "sha256").hexdigest()}
(directory / "adelaide-manifest.json").write_text(json.dumps(manifest) + "\n")
PY
