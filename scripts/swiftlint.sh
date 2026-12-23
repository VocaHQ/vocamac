#!/usr/bin/env bash
# Runs the pinned SwiftLint in strict mode, so `make lint` and CI use the same
# version. The release zip for this system is downloaded once into .build/, checked against its
# SHA-256, and reused. Extra arguments go to `swiftlint lint`.
#
# To upgrade: change VERSION, copy the new digests of the zips below from
# the release page, and fix any new findings in the same PR.
set -euo pipefail

VERSION="0.65.1"
case "$(uname -s)-$(uname -m)" in
    Darwin-*)
        ASSET="portable_swiftlint.zip"
        SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0" ;;
    Linux-x86_64)
        ASSET="swiftlint_linux_amd64.zip"
        SHA256="caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d" ;;
    Linux-aarch64)
        ASSET="swiftlint_linux_arm64.zip"
        SHA256="9ffa52f478e6d8eb485d37d14715ffac90abc81c58f3370d598bf75be05605f8" ;;
    *)
        echo "No pinned SwiftLint for $(uname -s) $(uname -m)." >&2
        exit 1 ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_DIR="$ROOT/.build/swiftlint-$VERSION"
BINARY="$INSTALL_DIR/swiftlint"

if [ ! -x "$BINARY" ]; then
    echo "Downloading SwiftLint $VERSION..." >&2
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    curl -fsSL -o "$TMP_DIR/swiftlint.zip" \
        "https://github.com/realm/SwiftLint/releases/download/$VERSION/$ASSET"
    echo "$SHA256  $TMP_DIR/swiftlint.zip" | shasum -a 256 -c - >/dev/null
    mkdir -p "$INSTALL_DIR"
    unzip -q -o "$TMP_DIR/swiftlint.zip" -d "$INSTALL_DIR"
fi

cd "$ROOT"
exec "$BINARY" lint --strict "$@"
