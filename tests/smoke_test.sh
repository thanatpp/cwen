#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${PROJECT_ROOT}"

if [[ -x "${PROJECT_ROOT}/.venv/bin/python" ]]; then
  PYTHON="${PROJECT_ROOT}/.venv/bin/python"
elif command -v uv >/dev/null 2>&1; then
  PYTHON="uv run python"
else
  PYTHON="python3"
fi

TMP_DIR="$(mktemp -d)"
MOCK_PID=""
cleanup() {
  if [[ -n "${MOCK_PID}" ]]; then
    kill "${MOCK_PID}" 2>/dev/null || true
    wait "${MOCK_PID}" 2>/dev/null || true
  fi
  if [[ -d "${TMP_DIR}/qwen4_home" ]]; then
    QWEN4_HOME="${TMP_DIR}/qwen4_home" ./scripts/qwen4ctl.sh stop >/dev/null 2>&1 || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "=== 1. Bash syntax checks ==="
bash -n bin/cwen
bash -n run.sh
bash -n scripts/qwen4ctl.sh
bash -n tests/smoke_test.sh
bash -n assets/claude-code-env.sh
if grep -qE 'mktemp[^#]*XXXXXX[^"'"'"'[:space:]/)]' bin/cwen run.sh scripts/qwen4ctl.sh; then
  echo "FAIL: BSD-unsafe mktemp template with suffix after XXXXXX"
  exit 1
fi
echo "OK: bash -n passed"

echo "=== 2. uv project environment & Python checks ==="
if [[ -x "${PROJECT_ROOT}/.venv/bin/colab" ]]; then
  "${PROJECT_ROOT}/.venv/bin/colab" version >/dev/null
  echo "OK: .venv/bin/colab ready"
fi
# shellcheck disable=SC2086
${PYTHON} -c "import openai, urllib.request; print('OK: Python & openai', openai.__version__)"
# shellcheck disable=SC2086
${PYTHON} -m py_compile examples/common.py examples/chat_client.py examples/openai_sdk_example.py examples/benchmark_tps.py
# shellcheck disable=SC2086
${PYTHON} examples/chat_client.py --help >/dev/null
# shellcheck disable=SC2086
${PYTHON} examples/benchmark_tps.py --help >/dev/null
echo "OK: Python examples compiled and --help passed"

make -n up | grep -qE './bin/cwen up -s cwen --gpu L4 --ttl 60[[:space:]]+--spec auto'
make -n up SPEC=dflash2 | grep -q -- '--spec dflash2'
make -n up PUBLIC=1 FAST=1 CTX=262144 KV=q8_0 | grep -q -- '--ctx 262144 --kv-type q8_0 --spec auto --fast --public'
make -n up-t4 PUBLIC=1 | grep -q -- '--gpu T4 --fast --ctx auto --kv-type auto --spec auto --ttl 60 --public'
make -n down LOCAL=1 | grep -q -- './bin/cwen down -s cwen --local'
make -n install-opencode | grep -q -- './bin/cwen install opencode -s cwen'
echo "OK: Makefile composable flags verified"

echo "=== 3. scripts/qwen4ctl.sh smoke tests ==="
QHOME="${TMP_DIR}/qwen4_home"
QMODEL="${TMP_DIR}/models"
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--fast' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--kv-q4' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--kv-type' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--spec' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--spec-n-max' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--dflash2' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --version | grep 'qwen4ctl v' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh doctor >/dev/null
if QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh setup --quant IQ3_XXS --spec INVALID --skip-model --skip-llama >/dev/null 2>&1; then
  echo "FAIL: qwen4ctl setup accepted invalid --spec"
  exit 1
fi
if QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh start --quant IQ3_XXS --spec INVALID >/dev/null 2>&1; then
  echo "FAIL: qwen4ctl start accepted invalid --spec"
  exit 1
fi
QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh setup --quant IQ3_XXS --skip-model --skip-llama >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh status | grep 'STOPPED' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh stop >/dev/null

# Mock llama-server argv test (sparse placeholder files use 0 disk blocks)
mkdir -p "${QHOME}/bin/llama" "${QMODEL}/ngram" "${QMODEL}/MTP"
cat > "${QHOME}/bin/llama/llama-server" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${QWEN4_HOME}/captured_argv.txt"
port="8081"
prev=""
for a in "$@"; do
  [[ "${prev}" == "--port" ]] && port="${a}"
  prev="${a}"
done
exec python3 -c "
import http.server, json, sys
p = int(sys.argv[1])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = json.dumps({'status': 'ok'}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)
    def log_message(self, *a): pass
http.server.HTTPServer(('127.0.0.1', p), H).serve_forever()
" "${port}"
EOF
chmod +x "${QHOME}/bin/llama/llama-server"
# Ensure mock llama-server uses a working Python binary (skip broken pyenv shim)
# shellcheck disable=SC2086
${PYTHON} - "${QHOME}/bin/llama/llama-server" "${PROJECT_ROOT}/.venv/bin/python" <<'PY'
import sys
from pathlib import Path
srv = Path(sys.argv[1])
py = sys.argv[2] if Path(sys.argv[2]).exists() else "python3"
srv.write_text(srv.read_text(encoding="utf-8").replace("exec python3 ", f"exec {py} "), encoding="utf-8")
PY
# shellcheck disable=SC2086
${PYTHON} - "${QMODEL}" <<'PY'
from pathlib import Path
import sys
m = Path(sys.argv[1])
for rel, sz in [
    ("Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_XXS-00001-of-00002.gguf", 15537914144),
    ("ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf", 21760487616),
    ("MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf", 431124544),
]:
    p = m / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("wb") as f:
        f.truncate(sz)
PY
ln -sf "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf" "${QMODEL}/Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_XXS-00002-of-00002.gguf"

MOCK_SRV_PORT="$(${PYTHON} -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"

QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh start \
  --quant IQ3_XXS --ctx 262144 --kv-type q8_0 --spec dflash2 --no-warm-ngram --port "${MOCK_SRV_PORT}" --timeout 15 >/dev/null
grep -qx -- '-md' "${QHOME}/captured_argv.txt"
grep -qx -- "${QMODEL}/MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf" "${QHOME}/captured_argv.txt"
grep -qx -- '-ngld' "${QHOME}/captured_argv.txt"
grep -qx -- '99' "${QHOME}/captured_argv.txt"
grep -qx -- 'draft-dflash2' "${QHOME}/captured_argv.txt"
grep -qx -- '7' "${QHOME}/captured_argv.txt"
grep -qx -- 'q8_0' "${QHOME}/captured_argv.txt"
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh status | grep 'spec=dflash2' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh stop >/dev/null

QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh start \
  --quant IQ3_XXS --ctx 8192 --kv-type q8_0 --spec mtp --no-warm-ngram --port "${MOCK_SRV_PORT}" --timeout 15 >/dev/null
grep -qx -- 'draft-mtp' "${QHOME}/captured_argv.txt"
grep -qx -- '3' "${QHOME}/captured_argv.txt"
if grep -qx -- '-md' "${QHOME}/captured_argv.txt"; then
  echo "FAIL: --spec mtp should not pass -md"
  exit 1
fi
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh stop >/dev/null

QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${QMODEL}" ./scripts/qwen4ctl.sh start \
  --quant IQ3_XXS --ctx 8192 --kv-type q8_0 --spec off --no-warm-ngram --port "${MOCK_SRV_PORT}" --timeout 15 >/dev/null
if grep -qxE '(--spec-type|-md)' "${QHOME}/captured_argv.txt"; then
  echo "FAIL: --spec off should not pass --spec-type or -md"
  exit 1
fi
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh stop >/dev/null
echo "OK: qwen4ctl.sh smoke tests & DFlash2/MTP/off argv checks passed"

echo "=== 4. bin/cwen smoke tests & .env loader ==="
mkdir -p "${TMP_DIR}/bin"
cat > "${TMP_DIR}/bin/colab" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  version)  echo "Version: 0.8.1 (stub)" ;;
  sessions) echo "No active sessions (stub)" ;;
  usage)    echo "Usage: stub" ;;
  status)   exit 1 ;;
  new)      echo "STUB_REACHED_NEW:$*" >&2; exit 42 ;;
  *)        exit 0 ;;
esac
EOF
chmod +x "${TMP_DIR}/bin/colab"

CHOME="${TMP_DIR}/cwen_home"
DOTENV="${TMP_DIR}/test.env"
cat > "${DOTENV}" <<'EOF'
# test comment
CWEN_SESSION=smoke-ses
CWEN_GPU=t4
CWEN_FAST=1
CWEN_SPEC=dflash2
CWEN_PUBLIC=1
CWEN_TTL=45
COLAB_AI_PORT=8082
IGNORED_UNKNOWN_KEY=should_not_break
EOF

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen --help | grep -- '--public' >/dev/null
CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen --version | grep 'cwen v' >/dev/null
CHECK_OUT="$(PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen check 2>&1)"
printf '%s\n' "${CHECK_OUT}" | grep -q 'session=smoke-ses, gpu=T4, quant=auto, fast=1, public=1, ttl=45m'
printf '%s\n' "${CHECK_OUT}" | grep -q 'spec=dflash2, port=8082'
PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen status | grep 'Local   : STOPPED' >/dev/null
echo "OK: bin/cwen .env loading (CWEN_* + legacy COLAB_AI_*) and smoke tests passed"

echo "=== 5. bin/cwen guardrails (fake colab stub, no SSH key needed with --public --no-tunnel) ==="

if PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
   ./bin/cwen up --gpu INVALID --no-tunnel >/dev/null 2>&1; then
  echo "FAIL: invalid GPU was not rejected"
  exit 1
fi

if PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
   ./bin/cwen up --kv-type INVALID --no-tunnel >/dev/null 2>&1; then
  echo "FAIL: invalid --kv-type was not rejected"
  exit 1
fi

if PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
   ./bin/cwen up --spec INVALID --no-tunnel >/dev/null 2>&1; then
  echo "FAIL: invalid --spec was not rejected"
  exit 1
fi

set +e
STUB_OUT="$(HOME="${TMP_DIR}/empty_home" PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen up --gpu L4 --public --no-tunnel 2>&1)"
STUB_RC=$?
set -e
if [[ "${STUB_RC}" -ne 42 ]] || ! printf '%s\n' "${STUB_OUT}" | grep -q 'STUB_REACHED_NEW:new -s smoke-ses --gpu L4'; then
  echo "FAIL: expected --public --no-tunnel to bypass SSH key check and reach colab new (rc=${STUB_RC})"
  printf '%s\n' "${STUB_OUT}"
  exit 1
fi
echo "OK: guardrails and --public --no-tunnel SSH bypass verified"

echo "=== 6. Notebook integrity check ==="
# shellcheck disable=SC2086
${PYTHON} - <<'PY'
import ast
import json
from pathlib import Path

root = Path.cwd()
nb = json.loads((root / "notebooks" / "Qwen4_35B_TH_Colab.ipynb").read_text(encoding="utf-8"))
assert nb["nbformat"] == 4, f"Unexpected nbformat: {nb['nbformat']}"
code_cells = [c for c in nb["cells"] if c["cell_type"] == "code"]

install_src = "".join(code_cells[1]["source"])
marker_start = "cat <<'QWEN4CTL_SCRIPT_EOF' > /usr/local/bin/qwen4ctl\n"
marker_end = "\nQWEN4CTL_SCRIPT_EOF\n"
embedded = install_src.split(marker_start, 1)[1].split(marker_end, 1)[0] + "\n"
disk_script = (root / "scripts" / "qwen4ctl.sh").read_text(encoding="utf-8")
assert embedded == disk_script, "Notebook embedded qwen4ctl.sh does not match scripts/qwen4ctl.sh"

for i, c in enumerate(code_cells):
    src = "".join(c["source"])
    if src.lstrip().startswith("%%bash"):
        continue
    cleaned = "\n".join("" if ln.lstrip().startswith(("!", "%")) else ln for ln in src.splitlines())
    if cleaned.strip():
        ast.parse(cleaned, filename=f"code_cell_{i}")
print("OK: Qwen4_35B_TH_Colab.ipynb valid and matches scripts/qwen4ctl.sh byte-for-byte")

oc = json.loads((root / "assets" / "opencode.json").read_text(encoding="utf-8"))
prov = oc["provider"]["cwen"]
assert prov["options"]["baseURL"] == "{env:CWEN_BASE_URL}/v1", prov["options"]
assert prov["options"]["apiKey"] == "{env:CWEN_API_KEY}", prov["options"]
m = prov["models"]["qwen4-35b-a3b-th"]
assert m["limit"]["context"] == 262144, f"Unexpected OpenCode context: {m['limit']}"
print("OK: assets/opencode.json valid (env-var driven, cwen/qwen4-35b-a3b-th, context=262144)")
PY

echo "=== 7. Web UI connect / status / claude / opencode / down --local smoke test ==="
MOCK_PORT_FILE="${TMP_DIR}/mock_port"
# shellcheck disable=SC2086
${PYTHON} - "${MOCK_PORT_FILE}" <<'PY' >/dev/null 2>&1 &
import http.server
import json
import sys
from pathlib import Path

port_file = Path(sys.argv[1])
EXPECTED_KEY = "sk-test-123"

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            body = json.dumps({"status": "ok"}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/v1/models":
            if self.headers.get("Authorization") != f"Bearer {EXPECTED_KEY}":
                body = json.dumps({"error": "unauthorized"}).encode("utf-8")
                self.send_response(401)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            body = json.dumps({
                "object": "list",
                "data": [{
                    "id": "qwen4-35b-a3b-th",
                    "meta": {"n_ctx": 262144, "ftype": "IQ3_XXS - 3.5 bpw"},
                }],
            }).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args):
        pass

httpd = http.server.HTTPServer(("127.0.0.1", 0), Handler)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
MOCK_PID=$!
for _ in $(seq 1 30); do
  [[ -s "${MOCK_PORT_FILE}" ]] && break
  sleep 0.1
done
MOCK_PORT="$(cat "${MOCK_PORT_FILE}")"

if CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
   ./bin/cwen connect "http://127.0.0.1:${MOCK_PORT}" "wrong-key" >/dev/null 2>&1; then
  echo "FAIL: cwen connect accepted wrong API key"
  exit 1
fi

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen connect "http://127.0.0.1:${MOCK_PORT}/v1" "sk-test-123" >/dev/null
grep -q "SES_CTX=262144" "${CHOME}/sessions/smoke-ses.env"
grep -q "SES_QUANT=IQ3_XXS" "${CHOME}/sessions/smoke-ses.env"
grep -q "SES_PUBLIC_URL=http://127.0.0.1:${MOCK_PORT}" "${CHOME}/sessions/smoke-ses.env"

STATUS_OUT="$(CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen status)"
printf '%s\n' "${STATUS_OUT}" | grep -q '(healthy)'
printf '%s\n' "${STATUS_OUT}" | grep -q 'Context : 262144'

mkdir -p "${TMP_DIR}/empty_path"
PATH="${TMP_DIR}/empty_path:/usr/bin:/bin" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen opencode >/dev/null
# shellcheck disable=SC2086
${PYTHON} - "${CHOME}/sessions/smoke-ses.opencode.json" "${MOCK_PORT}" <<'PY'
import json, sys
from pathlib import Path
cfg = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
port = sys.argv[2]
prov = cfg["provider"]["cwen"]
assert prov["options"]["baseURL"] == f"http://127.0.0.1:{port}/v1", prov["options"]
assert prov["options"]["apiKey"] == "sk-test-123", prov["options"]
assert prov["models"]["qwen4-35b-a3b-th"]["limit"]["context"] == 262144
PY

CLAUDE_EXPORTS="$(CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen claude --print-env)"
printf '%s\n' "${CLAUDE_EXPORTS}" | grep -q "ANTHROPIC_BASE_URL=http://127.0.0.1:${MOCK_PORT}"
printf '%s\n' "${CLAUDE_EXPORTS}" | grep -q "ANTHROPIC_AUTH_TOKEN=sk-test-123"
printf '%s\n' "${CLAUDE_EXPORTS}" | grep -q "ANTHROPIC_DEFAULT_FABLE_MODEL=qwen4-35b-a3b-th"
printf '%s\n' "${CLAUDE_EXPORTS}" | grep -q "CLAUDE_CODE_AUTO_COMPACT_WINDOW=262144"

RUN_CLAUDE_EXPORTS="$(CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen run claude --print-env)"
printf '%s\n' "${RUN_CLAUDE_EXPORTS}" | grep -q "ANTHROPIC_DEFAULT_FABLE_MODEL=qwen4-35b-a3b-th"

(
  set -euo pipefail
  export CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" CWEN_SESSION="smoke-ses"
  # shellcheck disable=SC1091
  source assets/claude-code-env.sh >/dev/null
  [[ "${ANTHROPIC_BASE_URL}" == "http://127.0.0.1:${MOCK_PORT}" ]]
  [[ "${ANTHROPIC_AUTH_TOKEN}" == "sk-test-123" ]]
  [[ "${ANTHROPIC_DEFAULT_FABLE_MODEL}" == "qwen4-35b-a3b-th" ]]
  [[ "${CLAUDE_CODE_AUTO_COMPACT_WINDOW}" == "262144" ]]
)

# Standalone env mode (no session file needed)
(
  set -euo pipefail
  export CWEN_BASE_URL="http://127.0.0.1:${MOCK_PORT}/v1" CWEN_API_KEY="sk-env-999"
  # shellcheck disable=SC1091
  source assets/claude-code-env.sh >/dev/null
  [[ "${ANTHROPIC_BASE_URL}" == "http://127.0.0.1:${MOCK_PORT}" ]]
  [[ "${ANTHROPIC_AUTH_TOKEN}" == "sk-env-999" ]]
  [[ "${ANTHROPIC_DEFAULT_FABLE_MODEL}" == "qwen4-35b-a3b-th" ]]
)

# Global opencode.json merge + .bak backup (zero secrets)
GLOBAL_OC="${TMP_DIR}/global_opencode.json"
printf '{"theme":"dark","provider":{"other":{"name":"Keep Me"}},"model":"other/m1"}\n' > "${GLOBAL_OC}"
CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen install opencode --config "${GLOBAL_OC}" --no-profile >/dev/null
test -f "${GLOBAL_OC}.bak"
grep -q '"other/m1"' "${GLOBAL_OC}.bak"
# shellcheck disable=SC2086
${PYTHON} - "${GLOBAL_OC}" <<'PY'
import json, sys
from pathlib import Path
cfg = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert cfg["theme"] == "dark"
assert cfg["provider"]["other"]["name"] == "Keep Me"
cwen = cfg["provider"]["cwen"]
assert cwen["options"]["baseURL"] == "{env:CWEN_BASE_URL}/v1"
assert cwen["options"]["apiKey"] == "{env:CWEN_API_KEY}"
assert cwen["models"]["qwen4-35b-a3b-th"]["limit"]["context"] == 262144
assert cfg["model"] == "cwen/qwen4-35b-a3b-th"
assert "sk-test-123" not in json.dumps(cfg)
PY

# Offline run.sh zero-clone test (normalized URL + FABLE model)
RUN_SH_OUT="$(CWEN_RUN_SOURCE_DIR="${PROJECT_ROOT}" CWEN_HOME="${TMP_DIR}/runsh_home" \
  CWEN_BASE_URL="http://127.0.0.1:${MOCK_PORT}/v1" CWEN_API_KEY="sk-test-123" \
  bash run.sh run claude --print-env)"
printf '%s\n' "${RUN_SH_OUT}" | grep -q "ANTHROPIC_BASE_URL=http://127.0.0.1:${MOCK_PORT}"
printf '%s\n' "${RUN_SH_OUT}" | grep -q "ANTHROPIC_DEFAULT_FABLE_MODEL=qwen4-35b-a3b-th"

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen down --local >/dev/null
test ! -e "${CHOME}/sessions/smoke-ses.env"
test ! -e "${CHOME}/sessions/smoke-ses.opencode.json"

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen connect "http://127.0.0.1:${MOCK_PORT}/v1" "sk-test-123" >/dev/null
CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen disconnect >/dev/null
test ! -e "${CHOME}/sessions/smoke-ses.env"
echo "OK: Web UI connect / status / claude / opencode / install opencode / run.sh / down --local verified"

echo "=== ALL SMOKE TESTS PASSED ==="
