#!/bin/bash
# Downloads the pre-converted CoreML HTDemucs stem separation model (htdemucs.mlpackage)
# from GitHub Releases into App/Resources/Models/htdemucs.mlpackage.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_DIR="$REPO_ROOT/App/Resources/Models"
TAG="${1:-v0.2.30}"
ASSET_URL="https://github.com/illaitar/puremusicios/releases/download/${TAG}/htdemucs.mlpackage.zip"

mkdir -p "$TARGET_DIR"
TMP_ZIP="$(mktemp -t htdemucs.XXXXXX.zip)"
trap 'rm -f "$TMP_ZIP"' EXIT

echo "Downloading HTDemucs CoreML model from ${ASSET_URL}..."
curl -fL --progress-bar "$ASSET_URL" -o "$TMP_ZIP"

rm -rf "$TARGET_DIR/htdemucs.mlpackage"
unzip -q "$TMP_ZIP" -d "$TARGET_DIR"
echo "Installed at $TARGET_DIR/htdemucs.mlpackage"
