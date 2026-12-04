#!/usr/bin/env bash
set -euo pipefail

work="$1"
mkdir -p "$work"
git clone --depth 1 --branch 2025.12.12 https://github.com/microsoft/vcpkg.git "$work/vcpkg"
# The mobile package resolves ports from a different commit than its suggested CLI tag.
baseline=9eec002df1cd109f8f104cd966a763daf9751489
git -C "$work/vcpkg" fetch --depth 1 origin "$baseline"
git -C "$work/vcpkg" checkout --detach "$baseline"
"$work/vcpkg/bootstrap-vcpkg.sh" -disableMetrics
git clone --depth 1 --branch 0.6.6 --recurse-submodules --shallow-submodules \
  https://github.com/Rallista/valhalla-mobile.git "$work/valhalla-mobile"

python3 - "$work/valhalla-mobile/src" <<'PY'
import json
from pathlib import Path
import sys

source = Path(sys.argv[1])
manifest_path = source / "vcpkg.json"
manifest = json.loads(manifest_path.read_text())
manifest["dependencies"].extend([
    "luajit", "geos", "openssl", "sqlite3", {"name": "libspatialite", "default-features": False}
])
manifest_path.write_text(json.dumps(manifest, indent=2))

cmake_path = source / "CMakeLists.txt"
cmake = cmake_path.read_text()
assert "set(ENABLE_DATA_TOOLS OFF)" in cmake
cmake_path.write_text(cmake.replace("set(ENABLE_DATA_TOOLS OFF)", "set(ENABLE_DATA_TOOLS ON)") + """
add_executable(graph-builder-link-test graph-builder-link-test.cc)
target_link_libraries(graph-builder-link-test PRIVATE valhalla)
""")

# Desktop tools generate a separate timezone database. This link test builds neither that
# database nor the desktop executables; the route engine already ships its own timezone data.
upstream_path = source / "valhalla/CMakeLists.txt"
upstream = upstream_path.read_text()
start = upstream.index("  # make sure we can build tz.sqlite")
end = upstream.index("  pkg_check_modules(LuaJIT", start)
upstream = upstream[:start] + upstream[end:]
upstream_path.write_text(upstream)

(source / "graph-builder-link-test.cc").write_text("""
#include <boost/property_tree/json_parser.hpp>
#include <valhalla/mjolnir/util.h>
#include <exception>
#include <iostream>
#include <string>

int main(int argc, char** argv) {
  if (argc != 3) {
    return 2;
  }
  try {
    boost::property_tree::ptree config;
    boost::property_tree::read_json(argv[1], config);
    return valhalla::mjolnir::build_tile_set(config, {std::string(argv[2])}) ? 0 : 1;
  } catch (const std::exception& error) {
    std::cerr << error.what();
    return 1;
  }
}
""")
PY

# The probe links a Release executable and does not need a second dependency build.
mkdir -p "$work/release-triplets"
printf '%s\n' 'set(VCPKG_TARGET_ARCHITECTURE arm64)' \
  'set(VCPKG_CRT_LINKAGE dynamic)' 'set(VCPKG_LIBRARY_LINKAGE static)' \
  'set(VCPKG_CMAKE_SYSTEM_NAME iOS)' 'set(VCPKG_OSX_DEPLOYMENT_TARGET 26.0)' \
  'set(VCPKG_BUILD_TYPE release)' > "$work/release-triplets/arm64-ios.cmake"
cmake -G Ninja -S "$work/valhalla-mobile/src" -B "$work/build" \
  -DCMAKE_MAKE_PROGRAM="$(command -v ninja)" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$work/vcpkg/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_TARGET_TRIPLET=arm64-ios \
  -DVCPKG_OVERLAY_TRIPLETS="$work/release-triplets;$work/valhalla-mobile/triplets" \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0
cmake --build "$work/build" --target graph-builder-link-test --parallel 4
file "$work/build/graph-builder-link-test"
