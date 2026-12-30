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
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "=== 1. Bash syntax checks ==="
bash -n bin/cwen
bash -n scripts/qwen4ctl.sh
bash -n tests/smoke_test.sh
bash -n assets/claude-code-env.sh
if grep -qE 'mktemp[^#]*XXXXXX[^"'"'"'[:space:]/)]' bin/cwen scripts/qwen4ctl.sh; then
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

make -n up | grep -q './bin/cwen up -s cwen --gpu L4 --ttl 60'
make -n up PUBLIC=1 FAST=1 CTX=262144 KV=q8_0 | grep -q -- '--ctx 262144 --kv-type q8_0 --fast --public'
make -n up-t4 PUBLIC=1 | grep -q -- '--gpu T4 --fast --ctx auto --kv-type auto --ttl 60 --public'
make -n down LOCAL=1 | grep -q -- './bin/cwen down -s cwen --local'
echo "OK: Makefile composable flags verified"

echo "=== 3. scripts/qwen4ctl.sh smoke tests ==="
QHOME="${TMP_DIR}/qwen4_home"
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--fast' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--kv-q4' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --help | grep -- '--kv-type' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh --version | grep 'qwen4ctl v' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh doctor >/dev/null
QWEN4_HOME="${QHOME}" QWEN4_MODEL_DIR="${TMP_DIR}/models" ./scripts/qwen4ctl.sh setup --quant IQ3_XXS --skip-model --skip-llama >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh status | grep 'STOPPED' >/dev/null
QWEN4_HOME="${QHOME}" ./scripts/qwen4ctl.sh stop >/dev/null
echo "OK: qwen4ctl.sh smoke tests passed"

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
CWEN_PUBLIC=1
CWEN_TTL=45
COLAB_AI_PORT=8082
IGNORED_UNKNOWN_KEY=should_not_break
EOF

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen --help | grep -- '--public' >/dev/null
CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen --version | grep 'cwen v' >/dev/null
CHECK_OUT="$(PATH="${TMP_DIR}/bin:${PATH}" CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen check 2>&1)"
printf '%s\n' "${CHECK_OUT}" | grep -q 'session=smoke-ses, gpu=T4, quant=auto, fast=1, public=1, ttl=45m'
printf '%s\n' "${CHECK_OUT}" | grep -q 'port=8082'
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
m = oc["provider"]["cwen"]["models"]["qwen4-35b-a3b-th"]
assert m["limit"]["context"] == 262144, f"Unexpected OpenCode context: {m['limit']}"
print("OK: assets/opencode.json valid (cwen/qwen4-35b-a3b-th, context=262144)")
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
printf '%s\n' "${CLAUDE_EXPORTS}" | grep -q "CLAUDE_CODE_AUTO_COMPACT_WINDOW=262144"

(
  set -euo pipefail
  export CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" CWEN_SESSION="smoke-ses"
  # shellcheck disable=SC1091
  source assets/claude-code-env.sh >/dev/null
  [[ "${ANTHROPIC_BASE_URL}" == "http://127.0.0.1:${MOCK_PORT}" ]]
  [[ "${ANTHROPIC_AUTH_TOKEN}" == "sk-test-123" ]]
  [[ "${CLAUDE_CODE_AUTO_COMPACT_WINDOW}" == "262144" ]]
)

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen down --local >/dev/null
test ! -e "${CHOME}/sessions/smoke-ses.env"
test ! -e "${CHOME}/sessions/smoke-ses.opencode.json"

CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" \
  ./bin/cwen connect "http://127.0.0.1:${MOCK_PORT}/v1" "sk-test-123" >/dev/null
CWEN_HOME="${CHOME}" CWEN_ENV_FILE="${DOTENV}" ./bin/cwen disconnect >/dev/null
test ! -e "${CHOME}/sessions/smoke-ses.env"
echo "OK: Web UI connect / status / claude --print-env / opencode / down --local verified"

echo "=== ALL SMOKE TESTS PASSED ==="
