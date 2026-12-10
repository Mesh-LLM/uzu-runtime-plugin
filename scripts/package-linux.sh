#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir=$(cd "${1:?provide a clean pinned Uzu checkout}" && pwd)
revision=0d60981a899c79fc1c29ab3ca1c5aeff937affff
[[ $(uname -s) == Linux ]]
case "$(uname -m)" in
    x86_64|aarch64) target="$(uname -m)-unknown-linux-gnu" ;;
    *) echo 'Uzu packages require x86-64 or ARM64 Linux' >&2; exit 1 ;;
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
cp target/release/uzu-plugin "$bundle/uzu-runtime-plugin"
cp "$source_dir/target/release/cli" "$bundle/uzu-server"
sed 's/"uzu-plugin"/"uzu-runtime-plugin"/g' plugin.toml > "$bundle/plugin.toml"
cp README.md LICENSE UZU_LICENSE uzu-server.patch "$bundle/"
printf '%s\n' "$revision" > "$bundle/UPSTREAM_REVISION"
(cd "$bundle" && sha256sum uzu-runtime-plugin uzu-server > BINARIES.sha256)
archive="uzu-runtime-plugin-$target.tar.gz"
tar -czf "dist/$archive" -C "$stage" uzu-runtime-plugin
(cd dist && sha256sum "$archive" > "$archive.sha256")
bash scripts/smoke-package.sh "dist/$archive"
