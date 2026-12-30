#!/usr/bin/env bash
# Remote runner for cwen — no clone, no install. Temp dir cleaned up after.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/thanatpp/cwen/main/run.sh | bash -s -- run claude
#   curl -fsSL https://raw.githubusercontent.com/thanatpp/cwen/main/run.sh | bash -s -- run opencode
#   curl -fsSL https://raw.githubusercontent.com/thanatpp/cwen/main/run.sh | bash -s -- install opencode
set -euo pipefail

RAW="${CWEN_RAW_BASE:-https://raw.githubusercontent.com/thanatpp/cwen/main}"
D="$(mktemp -d)"
trap 'rm -rf "$D"' EXIT

mkdir -p "$D/bin" "$D/assets"

if [[ -n "${CWEN_RUN_SOURCE_DIR:-}" ]]; then
  cp "${CWEN_RUN_SOURCE_DIR}/bin/cwen" "$D/bin/cwen"
  for f in opencode.json claude-code-env.sh; do
    cp "${CWEN_RUN_SOURCE_DIR}/assets/$f" "$D/assets/$f"
  done
else
  curl -fsSL "${RAW}/bin/cwen" -o "$D/bin/cwen"
  for f in opencode.json claude-code-env.sh; do
    curl -fsSL "${RAW}/assets/$f" -o "$D/assets/$f"
  done
fi
chmod +x "$D/bin/cwen" "$D/assets/claude-code-env.sh"

# Re-attach stdin to /dev/tty when piped via curl so interactive prompts work,
# without breaking non-TTY invocations (CI / smoke tests).
if [[ ! -t 0 && -r /dev/tty ]]; then
  bash "$D/bin/cwen" "$@" < /dev/tty
else
  bash "$D/bin/cwen" "$@"
fi
