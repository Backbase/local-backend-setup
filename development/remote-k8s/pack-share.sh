#!/usr/bin/env bash
# Build a zip you can send to a colleague.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DIST="${ROOT}/dist"
STAGING="${DIST}/baas-local-remote-k8s"
ZIP="${DIST}/baas-local-remote-k8s-share.zip"

rm -rf "$STAGING"
mkdir -p "$STAGING"

rsync -a \
  --exclude '.git/' \
  --exclude 'dist/' \
  --exclude '*.zip' \
  --exclude '.DS_Store' \
  "$ROOT/" "$STAGING/"

chmod +x "$STAGING"/install.sh \
  "$STAGING"/pack-share.sh \
  "$STAGING"/scripts/baas-local-dev \
  "$STAGING"/scripts/lib/*.sh

rm -f "$ZIP"
(
  cd "$DIST"
  zip -r -q "$(basename "$ZIP")" baas-local-remote-k8s
)

rm -rf "$STAGING"
ls -lh "$ZIP"
echo
echo "Share this file: ${ZIP}"
echo "Colleague runs: unzip … && cd baas-local-remote-k8s && ./install.sh"
