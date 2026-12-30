#!/usr/bin/env bash
# Point Claude Code directly at llama-server's native Anthropic Messages API (/v1/messages).
# Delegates endpoint resolution & exports to `bin/cwen claude --print-env` (single source of truth).
# Usage:
#   source assets/claude-code-env.sh && claude

_cwen_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
_cwen_bin="${_cwen_script_dir}/../bin/cwen"

if ! _cwen_exports="$("${_cwen_bin}" claude -s "${CWEN_SESSION:-${COLAB_AI_SESSION:-cwen}}" --print-env)"; then
  unset _cwen_script_dir _cwen_bin _cwen_exports
  return 1 2>/dev/null || exit 1
fi

eval "${_cwen_exports}"
unset _cwen_script_dir _cwen_bin _cwen_exports

printf '[cwen] Claude Code configured -> %s (model=%s, auto_compact=%s)\n' \
  "${ANTHROPIC_BASE_URL}" "${ANTHROPIC_MODEL}" "${CLAUDE_CODE_AUTO_COMPACT_WINDOW}"
