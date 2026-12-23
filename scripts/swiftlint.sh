#!/usr/bin/env bash
# Runs the pinned SwiftLint in strict mode, so `make lint` and CI use the same
# version. On a Mac the release zip is downloaded once into .build/, checked
# against its SHA-256, and reused. On Linux (CI) the official container of that
# version runs instead, pinned by digest: it brings the SourceKit the custom
# rules need. Extra arguments go to `swiftlint lint`.
#
# To upgrade: change VERSION, copy the new portable_swiftlint.zip digest from
# the release page into SHA256 and the digest of ghcr.io/realm/swiftlint:VERSION
# into IMAGE_DIGEST, and fix any new findings in the same PR.
set -euo pipefail

VERSION="0.65.1"
SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"
IMAGE_DIGEST="sha256:f47e083201e47a136cda5ae847595bfe00226c444ca226fa74fa5dc648a9b057"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$(uname -s)" = "Linux" ]; then
    # Mounted at the same path, so reported file paths match the checkout.
    exec docker run --rm --network none -v "$ROOT:$ROOT:ro" -w "$ROOT" \
        --entrypoint swiftlint "ghcr.io/realm/swiftlint:$VERSION@$IMAGE_DIGEST" \
        lint --strict --no-cache "$@"
fi

INSTALL_DIR="$ROOT/.build/swiftlint-$VERSION"
BINARY="$INSTALL_DIR/swiftlint"

if [ ! -x "$BINARY" ]; then
    echo "Downloading SwiftLint $VERSION..." >&2
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    curl -fsSL -o "$TMP_DIR/swiftlint.zip" \
        "https://github.com/realm/SwiftLint/releases/download/$VERSION/portable_swiftlint.zip"
    echo "$SHA256  $TMP_DIR/swiftlint.zip" | shasum -a 256 -c - >/dev/null
    mkdir -p "$INSTALL_DIR"
    unzip -q -o "$TMP_DIR/swiftlint.zip" -d "$INSTALL_DIR"
fi

cd "$ROOT"
exec "$BINARY" lint --strict "$@"
