#!/usr/bin/env python3
"""Shared connection and session helpers for example clients (stdlib only)."""

import os
import shlex
import urllib.request
from pathlib import Path

DEFAULT_SESSION = "cwen"
DEFAULT_MODEL = "qwen4-35b-a3b-th"
DEFAULT_SYSTEM = "คุณเป็นผู้ช่วย AI ภาษาไทยที่ตอบชัดเจน กระชับ และเป็นธรรมชาติ"


def load_session_env(session: str) -> dict[str, str]:
    state_home = Path(
        os.environ.get("CWEN_HOME")
        or os.environ.get("COLAB_AI_HOME")
        or (Path.home() / ".cwen")
    )
    env_path = state_home / "sessions" / f"{session}.env"
    data: dict[str, str] = {}
    if not env_path.exists():
        return data
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, raw_val = line.split("=", 1)
        try:
            parts = shlex.split(raw_val)
            val = parts[0] if parts else ""
        except ValueError:
            val = raw_val.strip("'\"")
        data[key.strip()] = val
    return data


def is_healthy(base_url: str, timeout: float = 1.5) -> bool:
    u = base_url.rstrip("/")
    if u.endswith("/v1"):
        u = u[:-3]
    try:
        with urllib.request.urlopen(u + "/health", timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


def resolve_connection(
    session: str = DEFAULT_SESSION,
    base_url: str = "",
    api_key: str = "",
    model: str = "",
) -> tuple[str, str, str]:
    ses = load_session_env(session)
    url = base_url or os.environ.get("OPENAI_BASE_URL", "")
    key = api_key or os.environ.get("OPENAI_API_KEY", "") or ses.get("SES_API_KEY", "")
    mdl = model or ses.get("SES_SERVED_NAME", DEFAULT_MODEL)

    if not url:
        local_url = f"http://127.0.0.1:{ses.get('SES_PORT', '8081')}"
        public_url = ses.get("SES_PUBLIC_URL", "").rstrip("/")
        if is_healthy(local_url):
            url = local_url + "/v1"
        elif public_url:
            url = public_url + "/v1"
        else:
            url = local_url + "/v1"

    url = url.rstrip("/")
    if not url.endswith("/v1"):
        url += "/v1"
    return url, key, mdl


def build_headers(api_key: str) -> dict[str, str]:
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    return headers
