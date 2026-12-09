#!/usr/bin/env bash
# Install baas-local-remote-k8s for Cursor AND Claude Code (generic agent skill).
set -euo pipefail

SRC="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEST_CURSOR="${HOME}/.cursor/skills/baas-local-remote-k8s"
DEST_CLAUDE="${HOME}/.claude/skills/baas-local-remote-k8s"
BIN_DIR="${HOME}/bin"

echo "Installing baas-local-remote-k8s (Cursor + Claude) from: ${SRC}"
echo "  (canonical source: Backbase/local-backend-setup/development/remote-k8s)"

install_into() {
  local dest="$1"
  mkdir -p "$(dirname "$dest")"
  if [[ "$SRC" -ef "$dest" ]]; then
    echo "  already at ${dest}"
    return 0
  fi
  rm -rf "$dest"
  mkdir -p "$dest"
  # Copy everything except dist artifacts / .git
  rsync -a --delete \
    --exclude '.git/' \
    --exclude 'dist/' \
    --exclude '*.zip' \
    "$SRC/" "$dest/"
  echo "  installed -> ${dest}"
}

if command -v rsync >/dev/null 2>&1; then
  install_into "$DEST_CURSOR"
  mkdir -p "$(dirname "$DEST_CLAUDE")"
  install_into "$DEST_CLAUDE"
else
  mkdir -p "$DEST_CURSOR"
  cp -R "$SRC"/. "$DEST_CURSOR"/
  mkdir -p "$DEST_CLAUDE"
  cp -R "$SRC"/. "$DEST_CLAUDE"/
  echo "  installed -> ${DEST_CURSOR}"
  echo "  installed -> ${DEST_CLAUDE}"
fi

chmod +x "${DEST_CURSOR}/scripts/baas-local-dev" \
  "${DEST_CURSOR}/scripts/lib/"*.sh \
  "${DEST_CURSOR}/install.sh" \
  "${DEST_CLAUDE}/scripts/baas-local-dev" \
  "${DEST_CLAUDE}/scripts/lib/"*.sh \
  "${DEST_CLAUDE}/install.sh" 2>/dev/null || true

mkdir -p "$BIN_DIR"
# Prefer Claude path for symlink if both exist (identical content); either works
ln -sfn "${DEST_CLAUDE}/scripts/baas-local-dev" "${BIN_DIR}/baas-local-dev"
echo "  symlink  -> ${BIN_DIR}/baas-local-dev"

# Quick sanity
if ! command -v yq >/dev/null 2>&1; then
  echo
  echo "WARN: 'yq' is required. Install with: brew install yq"
fi
if ! command -v kubectl >/dev/null 2>&1; then
  echo "WARN: 'kubectl' is required for port-forwards."
fi

cat <<EOF

Install complete (Cursor + Claude Code).

Next — only this: open your BaaS service repo in Cursor or Claude and paste PROMPT.md

  cat ~/.claude/skills/baas-local-remote-k8s/PROMPT.md

The agent will add all files and run the service locally against remote DEV.
EOF
