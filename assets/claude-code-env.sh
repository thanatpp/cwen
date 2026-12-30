#!/usr/bin/env bash
# Point Claude Code directly at llama-server's native Anthropic Messages API (/v1/messages).
# Supports two modes:
#   1) Standalone env mode: when CWEN_BASE_URL is set (no local session required).
#   2) Session mode: delegates to `bin/cwen claude --print-env` (single source of truth).
# Usage:
#   source assets/claude-code-env.sh && claude

if [[ -n "${CWEN_BASE_URL:-}" ]]; then
  _cwen_url="${CWEN_BASE_URL%/}"
  _cwen_url="${_cwen_url%/v1}"
  _cwen_url="${_cwen_url%/}"
  _cwen_model="${ANTHROPIC_MODEL:-${CWEN_MODEL:-qwen4-35b-a3b-th}}"
  export ANTHROPIC_BASE_URL="${_cwen_url}"
  export ANTHROPIC_AUTH_TOKEN="${CWEN_API_KEY:-colab-local}"
  export ANTHROPIC_MODEL="${_cwen_model}"
  export ANTHROPIC_SMALL_FAST_MODEL="${ANTHROPIC_SMALL_FAST_MODEL:-${_cwen_model}}"
  export ANTHROPIC_DEFAULT_OPUS_MODEL="${ANTHROPIC_DEFAULT_OPUS_MODEL:-${_cwen_model}}"
  export ANTHROPIC_DEFAULT_SONNET_MODEL="${ANTHROPIC_DEFAULT_SONNET_MODEL:-${_cwen_model}}"
  export ANTHROPIC_DEFAULT_HAIKU_MODEL="${ANTHROPIC_DEFAULT_HAIKU_MODEL:-${_cwen_model}}"
  export ANTHROPIC_DEFAULT_FABLE_MODEL="${ANTHROPIC_DEFAULT_FABLE_MODEL:-${_cwen_model}}"
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW="${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-${CWEN_CTX:-262144}}"
  export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="${CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS:-1}"
  unset _cwen_url _cwen_model
else
  _cwen_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  _cwen_bin="${_cwen_script_dir}/../bin/cwen"

  if ! _cwen_exports="$("${_cwen_bin}" claude -s "${CWEN_SESSION:-${COLAB_AI_SESSION:-cwen}}" --print-env)"; then
    unset _cwen_script_dir _cwen_bin _cwen_exports
    return 1 2>/dev/null || exit 1
  fi

  eval "${_cwen_exports}"
  unset _cwen_script_dir _cwen_bin _cwen_exports
fi

printf '[cwen] Claude Code configured -> %s (model=%s, auto_compact=%s)\n' \
  "${ANTHROPIC_BASE_URL}" "${ANTHROPIC_MODEL}" "${CLAUDE_CODE_AUTO_COMPACT_WINDOW}"
