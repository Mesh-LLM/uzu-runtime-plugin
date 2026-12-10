#!/bin/bash
set -euo pipefail
archive=${1:?provide archive}
case "$(uname -s)" in
    Darwin) checksum=(shasum -a 256) ;;
    Linux) checksum=(sha256sum) ;;
    *) echo 'Package smoke requires macOS or Linux' >&2; exit 1 ;;
esac
(cd "$(dirname "$archive")" && "${checksum[@]}" -c "$(basename "$archive").sha256")
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
tar -xzf "$archive" -C "$stage"
cd "$stage/uzu-runtime-plugin"
"${checksum[@]}" -c BINARIES.sha256
grep -qx 'name = "uzu-runtime-plugin"' plugin.toml
grep -qx 'command = "uzu-runtime-plugin"' plugin.toml
for binary in uzu-runtime-plugin uzu-server; do
    test -x "$binary"
    if [[ $(uname -s) == Darwin ]]; then
        codesign --verify --strict "$binary"
    else
        ldd "$binary" > "$binary.libraries.txt"
        if grep -q 'not found' "$binary.libraries.txt"; then
            cat "$binary.libraries.txt" >&2
            exit 1
        fi
    fi
    "./$binary" --help >/dev/null
done
./uzu-server server --help >/dev/null
# No handshake: must fail without launching/downloading a model.
if env -u MESH_LLM_PLUGIN_ENDPOINT ./uzu-runtime-plugin --model package-smoke >smoke.log 2>&1; then
    echo 'Standalone plugin unexpectedly succeeded' >&2; exit 1
fi
grep -q 'launch through Mesh; no engine started' smoke.log
