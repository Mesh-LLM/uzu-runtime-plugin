#!/bin/bash
set -euo pipefail
archive=${1:?provide archive}
platform=$(uname -s)
suffix=
case "$platform" in
    Darwin) checksum=(shasum -a 256) ;;
    Linux) checksum=(sha256sum) ;;
    MINGW*|MSYS*) checksum=(sha256sum); suffix=.exe ;;
    *) echo 'Package smoke requires macOS, Linux, or Windows' >&2; exit 1 ;;
esac
(cd "$(dirname "$archive")" && "${checksum[@]}" -c "$(basename "$archive").sha256")
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
if [[ $suffix == .exe ]]; then
    # PowerShell expands these environment variables.
    # shellcheck disable=SC2016
    UZU_ARCHIVE=$(cygpath -aw "$archive") UZU_EXTRACT=$(cygpath -aw "$stage") \
        powershell.exe -NoProfile -NonInteractive -Command \
            '$ErrorActionPreference = "Stop"; Expand-Archive -LiteralPath $env:UZU_ARCHIVE -DestinationPath $env:UZU_EXTRACT'
else
    tar -xzf "$archive" -C "$stage"
fi
cd "$stage/uzu-runtime-plugin"
"${checksum[@]}" -c BINARIES.sha256
grep -qx 'name = "uzu-runtime-plugin"' plugin.toml
grep -Fqx "command = \"uzu-runtime-plugin$suffix\"" plugin.toml
for binary in "uzu-runtime-plugin$suffix" "uzu-server$suffix"; do
    test -x "$binary"
    if [[ $platform == Darwin ]]; then
        codesign --verify --strict "$binary"
    elif [[ $platform == Linux ]]; then
        ldd "$binary" > "$binary.libraries.txt"
        if grep -q 'not found' "$binary.libraries.txt"; then
            cat "$binary.libraries.txt" >&2
            exit 1
        fi
    fi
    "./$binary" --help >/dev/null
done
./uzu-server"$suffix" server --help >/dev/null
# No handshake: must fail without launching/downloading a model.
if env -u MESH_LLM_PLUGIN_ENDPOINT ./uzu-runtime-plugin"$suffix" --model package-smoke >smoke.log 2>&1; then
    echo 'Standalone plugin unexpectedly succeeded' >&2; exit 1
fi
grep -q 'launch through Mesh; no engine started' smoke.log
