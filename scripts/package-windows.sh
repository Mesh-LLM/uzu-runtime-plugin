#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir=$(cd "${1:?provide a clean pinned Uzu checkout}" && pwd)
revision=0d60981a899c79fc1c29ab3ca1c5aeff937affff
target=$(rustup run 1.99.0 rustc -vV | sed -n 's/^host: //p' | tr -d '\r')
case "$target" in
    x86_64-pc-windows-msvc)
        [[ ${PROCESSOR_ARCHITECTURE:-} == AMD64 && -z ${PROCESSOR_ARCHITEW6432:-} ]]
        ;;
    aarch64-pc-windows-msvc)
        [[ ${PROCESSOR_ARCHITECTURE:-} == ARM64 || ${PROCESSOR_ARCHITEW6432:-} == ARM64 ]]
        ;;
    *) echo 'Uzu packages require a native x86-64 or ARM64 Windows toolchain' >&2; exit 1 ;;
esac
[[ $(git -C "$source_dir" rev-parse HEAD) == "$revision" ]]
[[ -z $(git -C "$source_dir" status --porcelain) ]]

cd "$root"
mkdir -p dist
stage=$(mktemp -d "$root/dist/package.XXXXXX")
cleanup() {
    rm -rf "$stage"
    git -C "$source_dir" apply --reverse "$root/uzu-server.patch"
}
git -C "$source_dir" apply "$root/uzu-server.patch"
trap cleanup EXIT
(
    cd "$source_dir"
    RUSTC_BOOTSTRAP=1 rustup run 1.99.0 cargo build --locked --release -p cli \
        --no-default-features --features backend-cpu,capability-grammar -j 2
)
rustup run 1.99.0 cargo build --locked --release -j 2
bundle="$stage/uzu-runtime-plugin"
mkdir -p "$bundle"
cp target/release/uzu-plugin.exe "$bundle/uzu-runtime-plugin.exe"
cp "$source_dir/target/release/cli.exe" "$bundle/uzu-server.exe"
tr -d '\r' < plugin.toml |
    sed 's/^command = "uzu-runtime-plugin"$/command = "uzu-runtime-plugin.exe"/' > "$bundle/plugin.toml"
cp README.md LICENSE UZU_LICENSE uzu-server.patch "$bundle/"
printf '%s\n' "$revision" > "$bundle/UPSTREAM_REVISION"
(cd "$bundle" && sha256sum uzu-runtime-plugin.exe uzu-server.exe > BINARIES.sha256)
archive="uzu-runtime-plugin-$target.zip"
# PowerShell expands these environment variables.
# shellcheck disable=SC2016
UZU_BUNDLE=$(cygpath -aw "$bundle") UZU_ARCHIVE=$(cygpath -aw "dist/$archive") \
    powershell.exe -NoProfile -NonInteractive -Command \
        '$ErrorActionPreference = "Stop"; Compress-Archive -LiteralPath $env:UZU_BUNDLE -DestinationPath $env:UZU_ARCHIVE -Force'
(cd dist && sha256sum "$archive" > "$archive.sha256")
bash scripts/smoke-package.sh "dist/$archive"
