#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir=$(cd "${1:?provide a clean pinned Uzu checkout}" && pwd)
revision=0d60981a899c79fc1c29ab3ca1c5aeff937affff
target=$(rustup run 1.99.0 rustc -vV | sed -n 's/^host: //p' | tr -d '\r')
case "$target" in
    x86_64-pc-windows-msvc) machine=0x8664 ;;
    aarch64-pc-windows-msvc) machine=0xaa64 ;;
    *) echo "Uzu packages require an x86-64 or ARM64 Windows MSVC toolchain (got $target)" >&2; exit 1 ;;
esac
if [[ $(git -C "$source_dir" rev-parse HEAD) != "$revision" ]]; then
    echo "Uzu source must be checked out at $revision" >&2
    exit 1
fi
if [[ -n $(git -C "$source_dir" status --porcelain) ]]; then
    echo 'Uzu source checkout is dirty' >&2
    exit 1
fi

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
    UZU_PE_MACHINE="$machine" \
    powershell.exe -NoProfile -NonInteractive -Command \
        '$ErrorActionPreference = "Stop"
        $machine = [uint16]$env:UZU_PE_MACHINE
        foreach ($name in @("uzu-runtime-plugin.exe", "uzu-server.exe")) {
            $path = Join-Path $env:UZU_BUNDLE $name
            $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($path))
            try {
                if ($reader.ReadUInt16() -ne 0x5a4d) { throw "Invalid MZ header in $name" }
                $reader.BaseStream.Position = 0x3c
                $reader.BaseStream.Position = $reader.ReadUInt32()
                if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne $machine) {
                    throw "Unexpected PE architecture in $name"
                }
            } finally { $reader.Dispose() }
        }
        Compress-Archive -LiteralPath $env:UZU_BUNDLE -DestinationPath $env:UZU_ARCHIVE -Force'
(cd dist && sha256sum "$archive" > "$archive.sha256")
bash scripts/smoke-package.sh "dist/$archive"
