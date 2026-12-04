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

mkdir -p "$work/overlay-ports"
cp -R "$work/vcpkg/ports/libspatialite" "$work/overlay-ports/libspatialite"
cp -R "$work/vcpkg/ports/proj" "$work/overlay-ports/proj"
cp -R "$work/vcpkg/ports/luajit" "$work/overlay-ports/luajit"
python3 - "$work/valhalla-mobile/src" "$work/overlay-ports/libspatialite/vcpkg.json" "$work/overlay-ports/proj/vcpkg.json" "$work/overlay-ports/luajit" <<'PY'
import json
from pathlib import Path
import sys

source = Path(sys.argv[1])
spatialite_path = Path(sys.argv[2])
spatialite = json.loads(spatialite_path.read_text())
assert "proj" in spatialite["dependencies"]
# Local coordinate transforms need PROJ's core, with no HTTP client or TIFF grids.
spatialite["dependencies"] = [
    {"name": "proj", "default-features": False} if dep == "proj" else dep
    for dep in spatialite["dependencies"]
]
spatialite_path.write_text(json.dumps(spatialite, indent=2))

# Build the ordinary static library. The SQLite loadable module omits the
# connection lifecycle functions used by Valhalla.
spatialite_port = spatialite_path.with_name("portfile.cmake")
port = spatialite_port.read_text()
configure = "    vcpkg_make_configure("
assert port.count(configure) == 1
static_only = r'''    vcpkg_replace_string("${SOURCE_PATH}/src/Makefile.am"
        "lib_LTLIBRARIES = libspatialite.la mod_spatialite.la"
        "lib_LTLIBRARIES = libspatialite.la")
    file(GLOB_RECURSE spatialite_makefiles "${SOURCE_PATH}/src/*/Makefile.am")
    foreach(makefile IN LISTS spatialite_makefiles)
        file(READ "${makefile}" makefile_content)
        if(makefile_content MATCHES "noinst_LTLIBRARIES = (lib[^ ]+\\.la) [^ \n]+\\.la")
            vcpkg_replace_string("${makefile}" "${CMAKE_MATCH_0}"
                "noinst_LTLIBRARIES = ${CMAKE_MATCH_1}")
        endif()
    endforeach()
'''
spatialite_port.write_text(port.replace(configure, static_only + configure))

proj_path = Path(sys.argv[3])
proj = json.loads(proj_path.read_text())
proj["default-features"] = []
proj_path.write_text(json.dumps(proj, indent=2))

# The stock vcpkg host generator hardcodes JIT-enabled ARM64 bytecode tables.
# This probe targets iOS, where LuaJIT compiles in interpreter-only mode.
lua_port = Path(sys.argv[4])
lua_config_path = lua_port / "configure"
lua_config = lua_config_path.read_text()
flag_line = next(line for line in lua_config.splitlines() if line.startswith("TARGET_TESTARCH_arm64 ="))
assert "TARGET_TESTARCH_COMMON_64" in flag_line
lua_config = lua_config.replace(flag_line, flag_line.replace(
    r"\$(TARGET_TESTARCH_COMMON_64)",
    "'LJ_LE 1' 'LJ_HASFFI 1' 'LJ_ARCH_HASFPU 1' 'LJ_ABI_SOFTFP 0' 'LJ_ARCH_BITS 64' 'LJ_TARGET_GC64 1'",
))
assert flag_line not in lua_config
build_line = next(line for line in lua_config.splitlines() if "BUILDVM_T=host/buildvm-" in line)
lua_config_path.write_text(lua_config.replace(build_line, build_line.replace("BUILDVM_T=", "TARGET_SYS=iOS BUILDVM_T=")))
lua_portfile = lua_port / "portfile.cmake"
portfile = lua_portfile.read_text()
assert 'string(APPEND dasm_archs " arm64 x64")' in portfile
lua_portfile.write_text(portfile.replace('string(APPEND dasm_archs " arm64 x64")',
                                        'string(APPEND dasm_archs " arm64")'))

manifest_path = source / "vcpkg.json"
manifest = json.loads(manifest_path.read_text())
manifest["dependencies"].extend([
    "luajit", "geos", "openssl", "sqlite3",
    {"name": "proj", "default-features": False},
    {"name": "libspatialite", "default-features": False}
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
host_triplet=arm64-osx
if [[ "$(uname -m)" == x86_64 ]]; then
  host_triplet=x64-osx
fi
for triplet_dir in "$work/vcpkg/triplets" "$work/vcpkg/triplets/community"; do
  if [[ -f "$triplet_dir/$host_triplet.cmake" ]]; then
    printf '%s\n' "include(\"$triplet_dir/$host_triplet.cmake\")" \
      'set(VCPKG_BUILD_TYPE release)' > "$work/release-triplets/$host_triplet.cmake"
    break
  fi
done
cmake -G Ninja -S "$work/valhalla-mobile/src" -B "$work/build" \
  -DCMAKE_MAKE_PROGRAM="$(command -v ninja)" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$work/vcpkg/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_TARGET_TRIPLET=arm64-ios -DVCPKG_HOST_TRIPLET="$host_triplet" \
  -DVCPKG_OVERLAY_PORTS="$work/overlay-ports" \
  -DVCPKG_OVERLAY_TRIPLETS="$work/release-triplets;$work/valhalla-mobile/triplets" \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0
# Check the installed archive before compiling the full graph builder.
spatialite_archive="$work/build/vcpkg_installed/arm64-ios/lib/libspatialite.a"
xcrun nm -gU "$spatialite_archive" > "$work/spatialite-symbols.txt"
grep -E ' [Tt] _spatialite_init_ex so it survives link failures.
if [[ "${2:-}" != configure ]]; then
  cmake --build "$work/build" --target graph-builder-link-test --parallel "$(sysctl -n hw.ncpu)"
  file "$work/build/graph-builder-link-test"
fi
 "$work/spatialite-symbols.txt"
grep -E ' [Tt] _spatialite_cleanup_ex so it survives link failures.
if [[ "${2:-}" != configure ]]; then
  cmake --build "$work/build" --target graph-builder-link-test --parallel "$(sysctl -n hw.ncpu)"
  file "$work/build/graph-builder-link-test"
fi
 "$work/spatialite-symbols.txt"

# CI saves the dependency cache before linking so it survives link failures.
if [[ "${2:-}" != configure ]]; then
  cmake --build "$work/build" --target graph-builder-link-test --parallel "$(sysctl -n hw.ncpu)"
  file "$work/build/graph-builder-link-test"
fi
