#!/usr/bin/env bash
set -euo pipefail

VERSION="1.0.0"
REPO_ID="centillex/Qwen4-35B-A3B-GSQ-RCO-TH-GGUF"
NGRAM_REL="ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf"
NGRAM_EXPECTED_BYTES="21760487616"
DFLASH2_REPO_ID="unsloth/Qwen4-35B-A3B-GGUF"
DFLASH2_REL="MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf"
DFLASH2_EXPECTED_BYTES="431124544"
PINNED_LLAMA_TAG="b13800"
PINNED_AIDOCK_TAG="v1.2.0"

# Default paths (auto-detect Google Colab /content vs local machine)
if [[ -d "/content" ]]; then
  DEFAULT_HOME="/content/.qwen4ctl"
  DEFAULT_MODEL_DIR="/content/models/qwen4-35b-th"
else
  DEFAULT_HOME="${HOME}/.qwen4ctl"
  DEFAULT_MODEL_DIR="${HOME}/models/qwen4-35b-th"
fi

STATE_DIR="${QWEN4_HOME:-$DEFAULT_HOME}"
BIN_DIR="${STATE_DIR}/bin"
LLAMA_DIR="${BIN_DIR}/llama"
LLAMA_SERVER="${LLAMA_DIR}/llama-server"
CLOUDFLARED="${BIN_DIR}/cloudflared"
CONFIG_FILE="${STATE_DIR}/config.env"
RUNTIME_FILE="${STATE_DIR}/runtime.env"
SERVER_PID_FILE="${STATE_DIR}/llama-server.pid"
TUNNEL_PID_FILE="${STATE_DIR}/cloudflared.pid"
SERVER_LOG="${STATE_DIR}/llama-server.log"
TUNNEL_LOG="${STATE_DIR}/cloudflared.log"
TUNNEL_URL_FILE="${STATE_DIR}/tunnel.url"

# Runtime config defaults (overridden by config.env)
MODEL_DIR="${QWEN4_MODEL_DIR:-$DEFAULT_MODEL_DIR}"
QUANT="auto"
PORT="8081"
HOST="0.0.0.0"
NGL="99"
CTX_SIZE=""
EFFORT="high"
TEMP="0.6"
TOP_P="0.95"
PRESENCE_PENALTY="1.5"
PARALLEL="1"
ALIAS_NAME="qwen4-35b-a3b-th"
KV_TYPE="auto"
FA_MODE="on"
BATCH_SIZE="2048"
UBATCH_SIZE="auto"
THREADS="auto"
SPEC_MODE="auto"
SPEC_N_MAX=""
WARM_NGRAM="auto"

mkdir -p "${STATE_DIR}" "${BIN_DIR}"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()  { printf '[qwen4ctl] %s\n' "$*"; }
warn()  { printf '[qwen4ctl][WARN] %s\n' "$*" >&2; }
err()   { printf '[qwen4ctl][ERROR] %s\n' "$*" >&2; }
die()   { err "$*"; exit 1; }

load_config() {
  local KV_Q8="" MTP=""
  if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
  fi
  if [[ ( -z "${KV_TYPE:-}" || "${KV_TYPE}" == "auto" ) && -n "${KV_Q8:-}" ]]; then
    case "${KV_Q8}" in
      1) KV_TYPE="q8_0" ;;
      0) KV_TYPE="f16" ;;
    esac
  fi
  if [[ -z "${SPEC_MODE:-}" && -n "${MTP:-}" ]]; then
    case "${MTP}" in
      0) SPEC_MODE="off" ;;
      1) SPEC_MODE="auto" ;;
    esac
  fi
  if [[ -n "${QWEN4_MODEL_DIR:-}" ]]; then
    MODEL_DIR="${QWEN4_MODEL_DIR}"
  fi
}

save_config() {
  mkdir -p "${STATE_DIR}"
  cat > "${CONFIG_FILE}" <<EOF
MODEL_DIR=$(printf '%q' "${MODEL_DIR}")
QUANT=$(printf '%q' "${QUANT}")
PORT=$(printf '%q' "${PORT}")
HOST=$(printf '%q' "${HOST}")
NGL=$(printf '%q' "${NGL}")
CTX_SIZE=$(printf '%q' "${CTX_SIZE}")
EFFORT=$(printf '%q' "${EFFORT}")
TEMP=$(printf '%q' "${TEMP}")
TOP_P=$(printf '%q' "${TOP_P}")
PRESENCE_PENALTY=$(printf '%q' "${PRESENCE_PENALTY}")
PARALLEL=$(printf '%q' "${PARALLEL}")
ALIAS_NAME=$(printf '%q' "${ALIAS_NAME}")
KV_TYPE=$(printf '%q' "${KV_TYPE}")
FA_MODE=$(printf '%q' "${FA_MODE}")
BATCH_SIZE=$(printf '%q' "${BATCH_SIZE}")
UBATCH_SIZE=$(printf '%q' "${UBATCH_SIZE}")
THREADS=$(printf '%q' "${THREADS}")
SPEC_MODE=$(printf '%q' "${SPEC_MODE}")
SPEC_N_MAX=$(printf '%q' "${SPEC_N_MAX}")
WARM_NGRAM=$(printf '%q' "${WARM_NGRAM}")
EOF
}

quant_filename() {
  case "$1" in
    IQ2_S)   printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ2_S-00001-of-00002.gguf' ;;
    Q2_K_XL) printf 'Qwen4-35B-A3B-GSQ-RCO-TH-Q2_K_XL-00001-of-00002.gguf' ;;
    IQ3_XXS) printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_XXS-00001-of-00002.gguf' ;;
    IQ3_S)   printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_S-00001-of-00002.gguf' ;;
    *) return 1 ;;
  esac
}

quant_shard2_linkname() {
  case "$1" in
    IQ2_S)   printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ2_S-00002-of-00002.gguf' ;;
    Q2_K_XL) printf 'Qwen4-35B-A3B-GSQ-RCO-TH-Q2_K_XL-00002-of-00002.gguf' ;;
    IQ3_XXS) printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_XXS-00002-of-00002.gguf' ;;
    IQ3_S)   printf 'Qwen4-35B-A3B-GSQ-RCO-TH-IQ3_S-00002-of-00002.gguf' ;;
    *) return 1 ;;
  esac
}

quant_expected_bytes() {
  case "$1" in
    IQ2_S)   printf '13386391840' ;;
    Q2_K_XL) printf '14462927136' ;;
    IQ3_XXS) printf '15537914144' ;;
    IQ3_S)   printf '16613949728' ;;
    *) return 1 ;;
  esac
}

quant_vram_gb() {
  case "$1" in
    IQ2_S)   printf '11.88' ;;
    Q2_K_XL) printf '12.96' ;;
    IQ3_XXS) printf '14.03' ;;
    IQ3_S)   printf '15.11' ;;
    *) return 1 ;;
  esac
}

is_valid_quant() {
  quant_filename "$1" >/dev/null 2>&1
}

file_size_bytes() {
  local path="$1"
  if [[ ! -f "${path}" ]]; then
    printf '0'
    return 0
  fi
  if stat -c%s "${path}" >/dev/null 2>&1; then
    stat -c%s "${path}"
  else
    stat -f%z "${path}"
  fi
}

free_disk_gb() {
  local target="$1"
  while [[ ! -d "${target}" && "${target}" != "/" ]]; do
    target="$(dirname "${target}")"
  done
  df -Pk "${target}" 2>/dev/null | awk 'NR==2 {printf "%d", $4 / 1048576}'
}

system_ram_gb() {
  if [[ -r /proc/meminfo ]]; then
    awk '/MemTotal:/ {printf "%.1f", $2 / 1048576}' /proc/meminfo
  elif command -v sysctl >/dev/null 2>&1; then
    local bytes
    bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
    awk -v b="${bytes}" 'BEGIN {printf "%.1f", b / 1073741824}'
  else
    printf 'unknown'
  fi
}

has_nvidia_gpu() {
  command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1
}

gpu_name() {
  nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n 1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

gpu_vram_total_mib() {
  nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

gpu_vram_free_mib() {
  nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

gpu_compute_cap() {
  nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

gpu_driver_version() {
  nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

gpu_max_cuda_version() {
  nvidia-smi 2>/dev/null | grep -oE 'CUDA Version:[[:space:]]*[0-9]+\.[0-9]+' | head -n 1 | awk '{print $3}' || true
}

recommend_quant_for_vram() {
  local vram_mib="${1:-0}"
  if [[ -z "${vram_mib}" || ! "${vram_mib}" =~ ^[0-9]+$ ]]; then
    printf ''
  elif (( vram_mib >= 22000 )); then
    printf 'IQ3_XXS'
  elif (( vram_mib >= 14500 )); then
    printf 'IQ2_S'
  else
    printf ''
  fi
}

recommend_ctx_for_vram() {
  local vram_mib="${1:-0}"
  if [[ -z "${vram_mib}" || ! "${vram_mib}" =~ ^[0-9]+$ ]]; then
    printf '8192'
  elif (( vram_mib >= 22000 )); then
    printf '262144'
  elif (( vram_mib >= 14500 )); then
    printf '8192'
  else
    printf '4096'
  fi
}

recommend_spec_for_vram() {
  local vram_mib="${1:-0}"
  if [[ -n "${vram_mib}" && "${vram_mib}" =~ ^[0-9]+$ ]] && (( vram_mib >= 22000 )); then
    printf 'dflash2'
  else
    printf 'mtp'
  fi
}

detect_physical_cores() {
  local cores=""
  if command -v lscpu >/dev/null 2>&1; then
    cores="$(lscpu -p=CORE,SOCKET 2>/dev/null | grep -v '^#' | sort -u | wc -l | tr -d '[:space:]' || true)"
  fi
  if [[ -z "${cores}" || ! "${cores}" =~ ^[0-9]+$ || "${cores}" -eq 0 ]] && [[ -r /proc/cpuinfo ]]; then
    cores="$(awk '/^core id/{print $4}' /proc/cpuinfo 2>/dev/null | sort -u | wc -l | tr -d '[:space:]' || true)"
  fi
  if [[ -z "${cores}" || ! "${cores}" =~ ^[0-9]+$ || "${cores}" -eq 0 ]] && command -v nproc >/dev/null 2>&1; then
    cores="$(nproc 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  if [[ -z "${cores}" || ! "${cores}" =~ ^[0-9]+$ || "${cores}" -eq 0 ]]; then
    cores="4"
  fi
  (( cores < 2 )) && cores="2"
  (( cores > 8 )) && cores="8"
  printf '%s' "${cores}"
}

recommend_ubatch_for_vram() {
  local vram_mib="${1:-0}"
  if [[ -n "${vram_mib}" && "${vram_mib}" =~ ^[0-9]+$ ]] && (( vram_mib >= 22000 )); then
    printf '1024'
  else
    printf '512'
  fi
}

version_ge() {
  # Returns 0 if $1 >= $2 (numeric major.minor comparison)
  awk -v a="$1" -v b="$2" 'BEGIN {
    split(a, av, "."); split(b, bv, ".");
    amaj=av[1]+0; amin=av[2]+0; bmaj=bv[1]+0; bmin=bv[2]+0;
    if (amaj > bmaj || (amaj == bmaj && amin >= bmin)) exit 0; else exit 1;
  }'
}

is_pid_running() {
  local pid_file="$1"
  if [[ ! -f "${pid_file}" ]]; then
    return 1
  fi
  local pid
  pid="$(cat "${pid_file}" 2>/dev/null || true)"
  if [[ -z "${pid}" || ! "${pid}" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  kill -0 "${pid}" 2>/dev/null
}

read_pid() {
  local pid_file="$1"
  if [[ -f "${pid_file}" ]]; then
    cat "${pid_file}" 2>/dev/null || true
  fi
}

stop_pid_gracefully() {
  local name="$1"
  local pid_file="$2"
  local pid
  pid="$(read_pid "${pid_file}")"
  if [[ -z "${pid}" ]] || ! kill -0 "${pid}" 2>/dev/null; then
    rm -f "${pid_file}"
    return 1
  fi

  info "Stopping ${name} (PID ${pid})..."
  kill -TERM "${pid}" 2>/dev/null || true
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if ! kill -0 "${pid}" 2>/dev/null; then
      rm -f "${pid_file}"
      info "${name} stopped."
      return 0
    fi
    sleep 1
  done

  warn "${name} did not exit after 10s, sending SIGKILL..."
  kill -KILL "${pid}" 2>/dev/null || true
  sleep 1
  rm -f "${pid_file}"
  info "${name} force-stopped."
  return 0
}

check_llama_cuda_ok() {
  local bin="${1:-$LLAMA_SERVER}"
  if [[ ! -x "${bin}" ]]; then
    return 1
  fi
  local out
  out="$(LD_LIBRARY_PATH="$(dirname "${bin}")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "${bin}" --list-devices 2>&1 || true)"
  printf '%s' "${out}" | grep -qi 'CUDA'
}

generate_api_key() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import secrets; print("sk-qwen4-" + secrets.token_hex(16))'
  elif command -v openssl >/dev/null 2>&1; then
    printf 'sk-qwen4-%s\n' "$(openssl rand -hex 16)"
  else
    printf 'sk-qwen4-%s%s\n' "$(date +%s)" "$$"
  fi
}

load_runtime() {
  RT_API_KEY=""
  RT_PORT="${PORT}"
  RT_QUANT="${QUANT}"
  RT_CTX_SIZE="${CTX_SIZE}"
  RT_EFFORT="${EFFORT}"
  RT_SPEC="${SPEC_MODE:-auto}"
  RT_SPEC_N_MAX="${SPEC_N_MAX:-}"
  if [[ -f "${RUNTIME_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${RUNTIME_FILE}"
  fi
}

ensure_shard2_symlink() {
  local q="$1"
  local mdir="$2"
  local ngram_path="${mdir}/${NGRAM_REL}"
  local link_name
  link_name="$(quant_shard2_linkname "${q}")"
  local link_path="${mdir}/${link_name}"
  if [[ -f "${ngram_path}" ]]; then
    ln -sf "${NGRAM_REL}" "${link_path}"
    return 0
  fi
  return 1
}

uv_pip_install() {
  export PATH="${HOME}/.local/bin:${PATH}"
  if ! command -v uv >/dev/null 2>&1; then
    info "Installing uv on Colab VM..."
    curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1 || true
    export PATH="${HOME}/.local/bin:${PATH}"
  fi
  if command -v uv >/dev/null 2>&1; then
    uv pip install --system -q -U "$@"
  else
    python3 -m pip install -q -U "$@"
  fi
}

download_hf_file() {
  local repo="$1"
  local filename="$2"
  local local_dir="$3"
  local token="${4:-}"

  HF_REPO="${repo}" HF_FILE="${filename}" HF_DIR="${local_dir}" HF_TOKEN_VAL="${token}" \
    python3 - <<'PY'
import os
from huggingface_hub import hf_hub_download

repo = os.environ["HF_REPO"]
filename = os.environ["HF_FILE"]
local_dir = os.environ["HF_DIR"]
token = os.environ.get("HF_TOKEN_VAL") or None

# Enable hf_transfer only if installed
try:
    import hf_transfer  # noqa: F401
    os.environ.setdefault("HF_HUB_ENABLE_HF_TRANSFER", "1")
except Exception:
    pass

path = hf_hub_download(
    repo_id=repo,
    filename=filename,
    local_dir=local_dir,
    token=token,
)
print(f"[qwen4ctl] Downloaded: {path}")
PY
}

ensure_hf_file() {
  local repo="$1"
  local rel="$2"
  local exp="$3"
  local label="$4"
  local token="${5:-}"
  local path="${MODEL_DIR}/${rel}"
  local sz
  sz="$(file_size_bytes "${path}")"
  if [[ "${sz}" == "${exp}" ]]; then
    info "${label} already complete (${sz} bytes)."
    return 0
  fi
  if ! python3 -c "import huggingface_hub" >/dev/null 2>&1; then
    info "Ensuring huggingface_hub is installed (via uv)..."
    uv_pip_install huggingface_hub
    # Optional accelerator (non-fatal if wheel unavailable)
    uv_pip_install hf_transfer >/dev/null 2>&1 || true
  fi
  info "Downloading ${label}: ${rel} (~$(awk -v b="${exp}" 'BEGIN {printf "%.2f", b/1073741824}') GiB)..."
  download_hf_file "${repo}" "${rel}" "${MODEL_DIR}" "${token}"
  sz="$(file_size_bytes "${path}")"
  [[ "${sz}" == "${exp}" ]] || die "${label} size mismatch: got ${sz}, expected ${exp}."
  info "${label} verified (${sz} bytes)."
}

# ---------------------------------------------------------------------------
# llama.cpp 3-tier CUDA installer
# ---------------------------------------------------------------------------
install_llama_tier1_official() {
  local max_cuda="$1"
  local cuda_ver="12.8"
  if [[ -n "${max_cuda}" ]] && version_ge "${max_cuda}" "13.5"; then
    cuda_ver="13.5"
  fi

  info "Tier 1: Looking up official ggml-org/llama.cpp Ubuntu CUDA ${cuda_ver} release..."
  local tag=""
  # 1) Query latest 5 releases via GitHub API
  tag="$(curl -fsSL --max-time 15 "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=5" 2>/dev/null | \
    python3 -c "
import sys, json
ver = '${cuda_ver}'
try:
    releases = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for r in releases:
    t = r.get('tag_name', '')
    names = [a.get('name', '') for a in r.get('assets', [])]
    want = f'llama-{t}-bin-ubuntu-cuda-{ver}-x64.tar.gz'
    cudart = f'cudart-llama-{t}-bin-ubuntu-cuda-{ver}-x64.tar.gz'
    if want in names and cudart in names:
        print(t)
        break
" 2>/dev/null || true)"

  # 2) Fallback: nightly-tag.txt (no GitHub API rate limit)
  if [[ -z "${tag}" ]]; then
    local nt
    nt="$(curl -fsSL --max-time 10 "https://github.com/ggml-org/llama.cpp/releases/latest/download/nightly-tag.txt" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ -n "${nt}" && "${nt}" =~ ^b[0-9]+$ ]]; then
      tag="${nt}"
    fi
  fi

  # 3) Fallback: pinned verified release
  if [[ -z "${tag}" ]]; then
    tag="${PINNED_LLAMA_TAG}"
  fi

  info "Tier 1: Trying ggml-org/llama.cpp ${tag} (CUDA ${cuda_ver})..."
  local base_url="https://github.com/ggml-org/llama.cpp/releases/download/${tag}"
  local bin_tar="llama-${tag}-bin-ubuntu-cuda-${cuda_ver}-x64.tar.gz"
  local rt_tar="cudart-llama-${tag}-bin-ubuntu-cuda-${cuda_ver}-x64.tar.gz"
  local tmp_dir
  tmp_dir="$(mktemp -d)"

  if ! curl -fL --retry 2 --max-time 300 -o "${tmp_dir}/${bin_tar}" "${base_url}/${bin_tar}" || \
     ! curl -fL --retry 2 --max-time 300 -o "${tmp_dir}/${rt_tar}" "${base_url}/${rt_tar}"; then
    rm -rf "${tmp_dir}"
    warn "Tier 1 download failed for ${tag} (CUDA ${cuda_ver})."
    return 1
  fi

  rm -rf "${LLAMA_DIR}"
  mkdir -p "${LLAMA_DIR}" "${tmp_dir}/bin_ext" "${tmp_dir}/rt_ext"
  tar -xzf "${tmp_dir}/${bin_tar}" -C "${tmp_dir}/bin_ext"
  tar -xzf "${tmp_dir}/${rt_tar}" -C "${tmp_dir}/rt_ext"

  # Flatten extracted files into LLAMA_DIR so $ORIGIN rpath finds .so libs
  find "${tmp_dir}/bin_ext" -mindepth 1 -maxdepth 2 \( -type f -o -type l \) -exec cp -a {} "${LLAMA_DIR}/" \;
  find "${tmp_dir}/rt_ext" -mindepth 1 -maxdepth 2 \( -type f -o -type l \) -exec cp -a {} "${LLAMA_DIR}/" \;
  chmod +x "${LLAMA_DIR}/llama-server" "${LLAMA_DIR}/llama-cli" 2>/dev/null || true
  rm -rf "${tmp_dir}"

  if check_llama_cuda_ok "${LLAMA_SERVER}"; then
    info "Tier 1 succeeded: llama.cpp ${tag} (CUDA ${cuda_ver}) is ready."
    return 0
  fi

  warn "Tier 1 binary failed CUDA smoke-test (glibc or driver mismatch)."
  return 1
}

install_llama_tier2_aidock() {
  info "Tier 2: Trying ai-dock/llama.cpp-cuda prebuilt Linux CUDA 12.8 binary..."
  local tag=""
  local final_url
  final_url="$(curl -fsSLI --max-time 15 -o /dev/null -w '%{url_effective}' "https://github.com/ai-dock/llama.cpp-cuda/releases/latest" 2>/dev/null || true)"
  if [[ -n "${final_url}" ]]; then
    tag="$(basename "${final_url}")"
  fi
  if [[ -z "${tag}" || "${tag}" == "latest" ]]; then
    tag="${PINNED_AIDOCK_TAG}"
  fi

  local url="https://github.com/ai-dock/llama.cpp-cuda/releases/download/${tag}/llama.cpp-${tag}-cuda-12.8-amd64.tar.gz"
  local tmp_dir
  tmp_dir="$(mktemp -d)"

  info "Tier 2: Downloading ${url}..."
  if ! curl -fL --retry 2 --max-time 300 -o "${tmp_dir}/aidock.tar.gz" "${url}"; then
    rm -rf "${tmp_dir}"
    warn "Tier 2 download failed."
    return 1
  fi

  rm -rf "${LLAMA_DIR}"
  mkdir -p "${LLAMA_DIR}" "${tmp_dir}/ext"
  tar -xzf "${tmp_dir}/aidock.tar.gz" -C "${tmp_dir}/ext"

  local srv_path
  srv_path="$(find "${tmp_dir}/ext" -type f -name 'llama-server' | head -n 1 || true)"
  if [[ -z "${srv_path}" ]]; then
    rm -rf "${tmp_dir}"
    warn "Tier 2 archive did not contain llama-server."
    return 1
  fi
  cp -a "$(dirname "${srv_path}")/." "${LLAMA_DIR}/"
  chmod +x "${LLAMA_DIR}/llama-server" "${LLAMA_DIR}/llama-cli" 2>/dev/null || true
  rm -rf "${tmp_dir}"

  if check_llama_cuda_ok "${LLAMA_SERVER}"; then
    info "Tier 2 succeeded: ai-dock/llama.cpp-cuda ${tag} is ready."
    return 0
  fi

  warn "Tier 2 binary failed CUDA smoke-test."
  return 1
}

install_llama_tier3_build() {
  info "Tier 3: Compiling llama.cpp from source with CUDA..."
  command -v git >/dev/null 2>&1 || die "git is required to compile llama.cpp."
  command -v cmake >/dev/null 2>&1 || die "cmake is required to compile llama.cpp."
  command -v nvcc >/dev/null 2>&1 || die "nvcc (CUDA toolkit) is required to compile llama.cpp."

  local sm
  sm="$(gpu_compute_cap | tr -d '.')"
  [[ -n "${sm}" ]] || sm="75"
  local jobs
  jobs="$(nproc 2>/dev/null || echo 4)"

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  info "Cloning ggml-org/llama.cpp (shallow) for SM ${sm} using ${jobs} threads..."
  git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "${tmp_dir}/llama.cpp"
  cmake -S "${tmp_dir}/llama.cpp" -B "${tmp_dir}/llama.cpp/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DGGML_CUDA=ON \
    -DCMAKE_CUDA_ARCHITECTURES="${sm}" \
    -DCMAKE_INSTALL_RPATH='$ORIGIN' \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
  cmake --build "${tmp_dir}/llama.cpp/build" -j "${jobs}" --target llama-server llama-cli

  rm -rf "${LLAMA_DIR}"
  mkdir -p "${LLAMA_DIR}"
  cp -a "${tmp_dir}/llama.cpp/build/bin/." "${LLAMA_DIR}/"
  rm -rf "${tmp_dir}"

  if check_llama_cuda_ok "${LLAMA_SERVER}"; then
    info "Tier 3 succeeded: source-built llama.cpp (SM ${sm}) is ready."
    return 0
  fi

  die "Compiled llama-server failed CUDA smoke-test."
}

install_cloudflared() {
  if [[ -x "${CLOUDFLARED}" ]]; then
    info "cloudflared already installed: ${CLOUDFLARED}"
    return 0
  fi
  local arch
  arch="$(uname -m)"
  local cf_arch=""
  case "${arch}" in
    x86_64|amd64) cf_arch="amd64" ;;
    aarch64|arm64) cf_arch="arm64" ;;
    *) warn "Unsupported architecture '${arch}' for automatic cloudflared install."; return 0 ;;
  esac
  local os
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  if [[ "${os}" != "linux" ]]; then
    warn "Skipping cloudflared auto-install on non-Linux OS (${os})."
    return 0
  fi
  info "Installing cloudflared (${os}-${cf_arch})..."
  local url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${cf_arch}"
  if curl -fL --retry 2 --max-time 120 -o "${CLOUDFLARED}.tmp" "${url}"; then
    mv "${CLOUDFLARED}.tmp" "${CLOUDFLARED}"
    chmod +x "${CLOUDFLARED}"
    info "cloudflared installed: ${CLOUDFLARED}"
  else
    rm -f "${CLOUDFLARED}.tmp"
    warn "Failed to download cloudflared (public tunnel will be unavailable until installed)."
  fi
}

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------
cmd_help() {
  cat <<EOF
qwen4ctl v${VERSION} — ตัวช่วยรัน ${REPO_ID} บน Google Colab / Linux CUDA

การใช้งาน (Usage):
  qwen4ctl <command> [options]

คำสั่งหลัก:
  install                 ติดตั้ง qwen4ctl ลง /usr/local/bin/qwen4ctl
  doctor                  ตรวจสอบ GPU / VRAM / RAM / Disk / driver และแนะนำ quant
  setup [options]         ติดตั้ง llama.cpp (CUDA), cloudflared และดาวน์โหลดโมเดล
    --quant Q             auto | IQ2_S | Q2_K_XL | IQ3_XXS | IQ3_S (ค่าเริ่มต้น: auto)
    --spec MODE           auto | dflash2 | mtp | off (auto: L4->dflash2, T4->mtp)
    --dflash2             ชอร์ตคัตของ --spec dflash2 (โหลด Q8_0 drafter ~411 MiB)
    --mtp                 ชอร์ตคัตของ --spec mtp
    --no-mtp | --no-spec  ชอร์ตคัตของ --spec off
    --model-dir DIR       โฟลเดอร์เก็บไฟล์โมเดล (ค่าเริ่มต้น: ${DEFAULT_MODEL_DIR})
    --hf-token TOKEN      Hugging Face token (ถ้าจำเป็น)
    --skip-model          ข้ามการดาวน์โหลดไฟล์โมเดล
    --skip-llama          ข้ามการติดตั้ง llama.cpp
    --force-build         บังคับติดตั้ง/คอมไพล์ llama.cpp ใหม่
  start [options]         เปิด llama-server แบบ background (พร้อมใช้ผ่าน Colab cell)
    --quant Q             เลือก quant ที่จะเปิด
    --ctx N               context size (ค่าเริ่มต้น: auto — L4=262144, T4=8192)
    --port P              port (ค่าเริ่มต้น: 8081)
    --host H              bind host (ค่าเริ่มต้น: 0.0.0.0)
    --ngl N               GPU layers (ค่าเริ่มต้น: 99)
    --effort LEVEL        reasoning effort: high | xhigh | low | off (ค่าเริ่มต้น: high)
    --temp F              temperature (ค่าเริ่มต้น: 0.6 ตามคำแนะนำ Centillex)
    --top-p F             top-p (ค่าเริ่มต้น: 0.95)
    --presence-penalty F  presence penalty กันวนลูป (ค่าเริ่มต้น: 1.5)
    --parallel N          จำนวน slot พร้อมกัน (ค่าเริ่มต้น: 1)
    --batch-size N        logical batch size -b (ค่าเริ่มต้น: 2048)
    --ubatch-size N       physical micro-batch -ub (ค่าเริ่มต้น: auto — L4=1024, T4=512)
    --threads N           CPU threads -t (ค่าเริ่มต้น: auto — ตาม physical cores จำกัด 2..8)
    --kv-q8               บังคับบีบ KV cache เป็น q8_0 (ค่าเริ่มต้น: auto — เปิดบน T4 หรือ ctx >= 32768)
    --kv-q4               บังคับบีบ KV cache เป็น q4_0 (แนะนำสำหรับ 384K–500K บน L4)
    --kv-type TYPE        กำหนด KV cache dtype: auto | f16 | q8_0 | q4_0
    --no-kv-q8            ปิดการบีบ KV cache q8_0
    --no-fa               ปิด Flash Attention (ค่าเริ่มต้น: -fa on)
    --spec MODE           speculative decoding: auto | dflash2 | mtp | off (auto: L4->dflash2, T4->mtp)
    --spec-n-max N        จำนวน draft token สูงสุด (ค่าเริ่มต้น: dflash2=7, mtp=3)
    --dflash2             เปิด DFlash2 speculative decoding (--spec dflash2)
    --mtp                 เปิด Multi-Token Prediction (--spec mtp)
    --no-mtp | --no-spec  ปิด speculative decoding (--spec off)
    --fast                โหมดเน้น tok/s สูงสุด (ใช้ IQ2_S ถ้ามี + -fa on + effort=low)
    --warm-ngram          อุ่น n-gram Shard 2 (21.76 GB) ขึ้น OS page cache ก่อนรัน (เหมาะกับ L4 RAM 53GB)
    --no-warm-ngram       ข้ามการอุ่น n-gram page cache (ค่าเริ่มต้น: auto — อุ่นเมื่อ RAM >= 36GB)
    --public              เปิด Cloudflare Quick Tunnel ออกอินเทอร์เน็ต (สร้าง API key อัตโนมัติ)
    --api-key KEY         กำหนด API key เอง
    --no-auth             ไม่ตั้ง API key (ไม่แนะนำเมื่อเปิด --public)
    --timeout S           เวลารอ server พร้อมใช้งาน (วินาที, ค่าเริ่มต้น: 420)
  stop                    ปิด cloudflared และ llama-server เพื่อคืน VRAM
  restart [start opts]    รีสตาร์ท server
  status                  แสดงสถานะ server, tunnel, GPU VRAM, RAM และ Disk
  tunnel <subcmd>         จัดการ Cloudflare Quick Tunnel: start | stop | status | url
  chat "<prompt>" [opts]  ทดสอบส่งข้อความแชทผ่าน OpenAI-compatible API
    --system TEXT         กำหนด system prompt
    --no-think            ส่ง reasoning_effort="off" เฉพาะ request นี้
    --max-tokens N        จำกัดจำนวน token สูงสุด (ค่าเริ่มต้น: 1024)
  logs [server|tunnel] [N] ดู log ล่าสุด N บรรทัด (ค่าเริ่มต้น: 50)
  switch <QUANT>          ดาวน์โหลดเฉพาะ Shard 1 ของ quant ใหม่ (ใช้ n-gram Shard 2 เดิม)
  clean [--all]           ปิด service และล้าง log (--all ลบไฟล์โมเดลทั้งหมด)
  --help | -h             แสดงวิธีใช้งาน
  --version | -v          แสดงเวอร์ชัน

Environment variables:
  QWEN4_HOME              โฟลเดอร์เก็บ binary/config/log (ค่าเริ่มต้น: ${DEFAULT_HOME})
  QWEN4_MODEL_DIR         โฟลเดอร์เก็บโมเดล (ค่าเริ่มต้น: ${DEFAULT_MODEL_DIR})
EOF
}

cmd_install() {
  local src
  src="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  local dest="/usr/local/bin/qwen4ctl"
  if [[ ! -w "$(dirname "${dest}")" ]]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo cp "${src}" "${dest}"
      sudo chmod +x "${dest}"
    else
      die "No write permission to $(dirname "${dest}") and sudo is unavailable."
    fi
  else
    cp "${src}" "${dest}"
    chmod +x "${dest}"
  fi
  info "Installed to ${dest}. You can now run: qwen4ctl --help"
}

cmd_doctor() {
  load_config
  printf '=== qwen4ctl doctor (v%s) ===\n' "${VERSION}"
  printf 'State dir : %s\n' "${STATE_DIR}"
  printf 'Model dir : %s\n' "${MODEL_DIR}"
  if [[ "${MODEL_DIR}" == /content/drive* ]]; then
    warn "Model dir is on Google Drive FUSE (/content/drive) — n-gram mmap will be very slow! Use /content/models instead."
  fi

  local os_info glibc_ver
  os_info="$(uname -srm)"
  printf 'OS / Arch : %s\n' "${os_info}"
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    local pretty
    pretty="$(grep '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '"' || true)"
    [[ -n "${pretty}" ]] && printf 'Distro    : %s\n' "${pretty}"
  fi
  if command -v ldd >/dev/null 2>&1; then
    glibc_ver="$(ldd --version 2>&1 | head -n 1 || true)"
    [[ -n "${glibc_ver}" ]] && printf 'glibc     : %s\n' "${glibc_ver}"
  fi

  printf 'System RAM: %s GB\n' "$(system_ram_gb)"
  printf 'Disk free : %s GB (at %s)\n' "$(free_disk_gb "${MODEL_DIR}")" "${MODEL_DIR}"

  if has_nvidia_gpu; then
    local gname vtot vfree cc drv maxcuda rec_q rec_c
    gname="$(gpu_name)"
    vtot="$(gpu_vram_total_mib)"
    vfree="$(gpu_vram_free_mib)"
    cc="$(gpu_compute_cap)"
    drv="$(gpu_driver_version)"
    maxcuda="$(gpu_max_cuda_version)"
    printf 'GPU       : %s (SM %s)\n' "${gname}" "${cc:-?}"
    printf 'VRAM      : %s MiB total / %s MiB free\n' "${vtot:-?}" "${vfree:-?}"
    printf 'Driver    : %s (max CUDA %s)\n' "${drv:-?}" "${maxcuda:-?}"

    rec_q="$(recommend_quant_for_vram "${vtot}")"
    rec_c="$(recommend_ctx_for_vram "${vtot}")"
    if [[ -n "${rec_q}" ]]; then
      printf 'Recommend : --quant %s --ctx %s' "${rec_q}" "${rec_c}"
      if (( vtot >= 38000 )); then
        printf ' (A100/H100 class: IQ3_XXS or IQ3_S, very comfortable)'
      elif (( vtot >= 22000 )); then
        printf ' (L4 24GB class: IQ3_XXS recommended)'
      else
        printf ' (T4 15GB class: IQ2_S safe default; Q2_K_XL is tight at -c 4096)'
      fi
      printf '\n'
    else
      warn "VRAM ${vtot} MiB is below 15 GB minimum (~11.88 GB weights + KV cache needed for IQ2_S)."
    fi
  else
    warn "No NVIDIA GPU detected (nvidia-smi missing or no GPU attached)."
    printf 'Tip       : On Google Colab, select Runtime -> Change runtime type -> GPU (T4 / L4 / A100).\n'
  fi

  if [[ -x "${LLAMA_SERVER}" ]]; then
    if check_llama_cuda_ok "${LLAMA_SERVER}"; then
      printf 'llama.cpp : OK (CUDA enabled) at %s\n' "${LLAMA_SERVER}"
    else
      warn "llama.cpp exists at ${LLAMA_SERVER} but CUDA smoke-test failed."
    fi
  else
    printf 'llama.cpp : not installed (run: qwen4ctl setup)\n'
  fi

  if [[ -x "${CLOUDFLARED}" ]]; then
    printf 'cloudflared: OK at %s\n' "${CLOUDFLARED}"
  else
    printf 'cloudflared: not installed (run: qwen4ctl setup)\n'
  fi

  local ngram_path="${MODEL_DIR}/${NGRAM_REL}"
  if [[ -f "${ngram_path}" ]]; then
    printf 'Shard 2   : %s (%s bytes)\n' "${NGRAM_REL}" "$(file_size_bytes "${ngram_path}")"
  else
    printf 'Shard 2   : missing (%s)\n' "${NGRAM_REL}"
  fi

  local df_path="${MODEL_DIR}/${DFLASH2_REL}"
  if [[ -f "${df_path}" ]]; then
    local df_sz df_ok="OK"
    df_sz="$(file_size_bytes "${df_path}")"
    [[ "${df_sz}" == "${DFLASH2_EXPECTED_BYTES}" ]] || df_ok="SIZE MISMATCH (expected ${DFLASH2_EXPECTED_BYTES})"
    printf 'DFlash2   : %s (%s bytes, %s)\n' "${DFLASH2_REL}" "${df_sz}" "${df_ok}"
  else
    printf 'DFlash2   : missing (%s)\n' "${DFLASH2_REL}"
  fi

  local q
  for q in IQ2_S Q2_K_XL IQ3_XXS IQ3_S; do
    local s1 s2
    s1="${MODEL_DIR}/$(quant_filename "${q}")"
    s2="${MODEL_DIR}/$(quant_shard2_linkname "${q}")"
    if [[ -f "${s1}" ]]; then
      local sz exp ok="OK"
      sz="$(file_size_bytes "${s1}")"
      exp="$(quant_expected_bytes "${q}")"
      [[ "${sz}" == "${exp}" ]] || ok="SIZE MISMATCH (expected ${exp})"
      local lstat="link missing"
      [[ -e "${s2}" ]] && lstat="link OK"
      printf 'Shard 1   : %-7s present (%s bytes, %s, %s)\n' "${q}" "${sz}" "${ok}" "${lstat}"
    fi
  done
  return 0
}

cmd_setup() {
  load_config
  local opt_quant="auto"
  local opt_spec="${SPEC_MODE:-auto}"
  local opt_model_dir="${MODEL_DIR}"
  local hf_token="${HF_TOKEN:-}"
  local skip_model="0"
  local skip_llama="0"
  local force_build="0"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --quant)       opt_quant="${2:-}"; shift 2 ;;
      --spec)        opt_spec="${2:-}"; shift 2 ;;
      --dflash2)     opt_spec="dflash2"; shift ;;
      --mtp)         opt_spec="mtp"; shift ;;
      --no-mtp|--no-spec) opt_spec="off"; shift ;;
      --model-dir)   opt_model_dir="${2:-}"; shift 2 ;;
      --hf-token)    hf_token="${2:-}"; shift 2 ;;
      --skip-model)  skip_model="1"; shift ;;
      --skip-llama)  skip_llama="1"; shift ;;
      --force-build) force_build="1"; shift ;;
      -h|--help)     cmd_help; exit 0 ;;
      *) die "Unknown setup option: $1" ;;
    esac
  done

  case "${opt_spec}" in
    auto|dflash2|mtp|off) ;;
    *) die "Invalid --spec '${opt_spec}'. Choose: auto | dflash2 | mtp | off" ;;
  esac

  MODEL_DIR="${opt_model_dir}"
  if [[ "${MODEL_DIR}" == /content/drive* ]]; then
    warn "Using Google Drive (/content/drive) for model storage severely degrades n-gram mmap speed."
    warn "Strongly recommended: --model-dir /content/models/qwen4-35b-th"
  fi

  local vtot="" max_cuda=""
  if has_nvidia_gpu; then
    vtot="$(gpu_vram_total_mib)"
    max_cuda="$(gpu_max_cuda_version)"
    info "Detected GPU: $(gpu_name) (${vtot} MiB VRAM, max CUDA ${max_cuda:-unknown})"
  else
    warn "No NVIDIA GPU detected via nvidia-smi."
  fi

  if [[ "${opt_quant}" == "auto" ]]; then
    if [[ -n "${vtot}" ]]; then
      opt_quant="$(recommend_quant_for_vram "${vtot}")"
    fi
    if [[ -z "${opt_quant}" ]]; then
      die "Cannot auto-select quant (need NVIDIA GPU with >= 15 GB VRAM). Pass --quant explicitly (e.g. --quant IQ2_S) if intended."
    fi
    info "Auto-selected quantization: ${opt_quant} ($(quant_vram_gb "${opt_quant}") GB weights on GPU)"
  else
    is_valid_quant "${opt_quant}" || die "Invalid quant '${opt_quant}'. Choose: auto | IQ2_S | Q2_K_XL | IQ3_XXS | IQ3_S"
  fi
  QUANT="${opt_quant}"

  local resolved_spec="${opt_spec}"
  if [[ "${resolved_spec}" == "auto" ]]; then
    resolved_spec="$(recommend_spec_for_vram "${vtot}")"
  fi

  mkdir -p "${MODEL_DIR}" "${BIN_DIR}"

  # Disk space check (~35-38 GB total for Shard 1 + Shard 2 [+ ~0.4 GB DFlash2])
  if [[ "${skip_model}" == "0" ]]; then
    local s1_path="${MODEL_DIR}/$(quant_filename "${QUANT}")"
    local s2_path="${MODEL_DIR}/${NGRAM_REL}"
    local df_path="${MODEL_DIR}/${DFLASH2_REL}"
    local need_bytes=0
    if [[ "$(file_size_bytes "${s1_path}")" != "$(quant_expected_bytes "${QUANT}")" ]]; then
      need_bytes=$(( need_bytes + $(quant_expected_bytes "${QUANT}") ))
    fi
    if [[ "$(file_size_bytes "${s2_path}")" != "${NGRAM_EXPECTED_BYTES}" ]]; then
      need_bytes=$(( need_bytes + NGRAM_EXPECTED_BYTES ))
    fi
    if [[ "${resolved_spec}" == "dflash2" && "$(file_size_bytes "${df_path}")" != "${DFLASH2_EXPECTED_BYTES}" ]]; then
      need_bytes=$(( need_bytes + DFLASH2_EXPECTED_BYTES ))
    fi
    local need_gb=$(( (need_bytes / 1073741824) + 3 ))
    local avail_gb
    avail_gb="$(free_disk_gb "${MODEL_DIR}")"
    if (( need_bytes > 0 && avail_gb < need_gb )); then
      die "Not enough free disk space at ${MODEL_DIR}: ${avail_gb} GB free, need ~${need_gb} GB (Shard 1 + Shard 2 + margin)."
    fi
    info "Disk check OK: ${avail_gb} GB free at ${MODEL_DIR}."
  fi

  # Install llama.cpp (3-tier fallback)
  if [[ "${skip_llama}" == "0" ]]; then
    if [[ "${force_build}" == "0" ]] && check_llama_cuda_ok "${LLAMA_SERVER}"; then
      info "Working CUDA llama-server already installed at ${LLAMA_SERVER}."
    else
      if [[ "${force_build}" == "1" ]]; then
        install_llama_tier3_build
      elif install_llama_tier1_official "${max_cuda}"; then
        :
      elif install_llama_tier2_aidock; then
        :
      else
        install_llama_tier3_build
      fi
    fi
  fi

  # Install cloudflared
  install_cloudflared

  # Download model files
  if [[ "${skip_model}" == "0" ]]; then
    ensure_hf_file "${REPO_ID}" "$(quant_filename "${QUANT}")" "$(quant_expected_bytes "${QUANT}")" "Shard 1 (${QUANT})" "${hf_token}"
    ensure_hf_file "${REPO_ID}" "${NGRAM_REL}" "${NGRAM_EXPECTED_BYTES}" "Shard 2 (n-gram Q8_0)" "${hf_token}"

    ensure_shard2_symlink "${QUANT}" "${MODEL_DIR}"
    info "Linked Shard 2 -> $(quant_shard2_linkname "${QUANT}")"

    if [[ "${resolved_spec}" == "dflash2" ]]; then
      ensure_hf_file "${DFLASH2_REPO_ID}" "${DFLASH2_REL}" "${DFLASH2_EXPECTED_BYTES}" "DFlash2 drafter (Q8_0)" "${hf_token}"
    fi
  fi

  if [[ -z "${CTX_SIZE}" ]]; then
    CTX_SIZE="$(recommend_ctx_for_vram "${vtot}")"
  fi
  SPEC_MODE="${opt_spec}"
  save_config
  info "Setup complete! Default quant=${QUANT}, ctx=${CTX_SIZE}, spec=${opt_spec}, model_dir=${MODEL_DIR}"
  info "Start server with: qwen4ctl start   (or add --public for Cloudflare HTTPS URL)"
}

cmd_tunnel() {
  load_config
  load_runtime
  local sub="${1:-status}"
  shift || true

  case "${sub}" in
    start)
      if is_pid_running "${TUNNEL_PID_FILE}"; then
        local existing_url=""
        [[ -f "${TUNNEL_URL_FILE}" ]] && existing_url="$(cat "${TUNNEL_URL_FILE}")"
        info "Tunnel already running (PID $(read_pid "${TUNNEL_PID_FILE}")): ${existing_url:-URL pending}"
        return 0
      fi
      if [[ ! -x "${CLOUDFLARED}" ]]; then
        install_cloudflared
      fi
      [[ -x "${CLOUDFLARED}" ]] || die "cloudflared is not installed at ${CLOUDFLARED}."
      if ! is_pid_running "${SERVER_PID_FILE}"; then
        warn "llama-server does not appear to be running on port ${RT_PORT}."
      fi

      rm -f "${TUNNEL_URL_FILE}"
      : > "${TUNNEL_LOG}"
      nohup "${CLOUDFLARED}" tunnel --no-autoupdate --url "http://127.0.0.1:${RT_PORT}" \
        </dev/null >>"${TUNNEL_LOG}" 2>&1 &
      local tpid=$!
      echo "${tpid}" > "${TUNNEL_PID_FILE}"

      info "Starting Cloudflare Quick Tunnel (PID ${tpid})..."
      local i url=""
      for i in $(seq 1 30); do
        if ! kill -0 "${tpid}" 2>/dev/null; then
          rm -f "${TUNNEL_PID_FILE}"
          err "cloudflared exited unexpectedly. Last log lines:"
          tail -n 30 "${TUNNEL_LOG}" >&2 || true
          return 1
        fi
        url="$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "${TUNNEL_LOG}" | head -n 1 || true)"
        if [[ -n "${url}" ]]; then
          echo "${url}" > "${TUNNEL_URL_FILE}"
          info "Public URL     : ${url}"
          info "OpenAI Base URL: ${url}/v1"
          [[ -n "${RT_API_KEY:-}" ]] && info "API Key        : ${RT_API_KEY}"
          return 0
        fi
        sleep 1
      done
      warn "Tunnel process running (PID ${tpid}), but URL not printed within 30s. Check: qwen4ctl logs tunnel"
      return 0
      ;;
    stop)
      if stop_pid_gracefully "cloudflared" "${TUNNEL_PID_FILE}"; then
        rm -f "${TUNNEL_URL_FILE}"
      else
        rm -f "${TUNNEL_URL_FILE}"
        info "Tunnel is not running."
      fi
      ;;
    url)
      if is_pid_running "${TUNNEL_PID_FILE}" && [[ -f "${TUNNEL_URL_FILE}" ]]; then
        cat "${TUNNEL_URL_FILE}"
      else
        die "Tunnel is not running."
      fi
      ;;
    status)
      if is_pid_running "${TUNNEL_PID_FILE}"; then
        local u=""
        [[ -f "${TUNNEL_URL_FILE}" ]] && u="$(cat "${TUNNEL_URL_FILE}")"
        printf 'Tunnel : RUNNING (PID %s)\n' "$(read_pid "${TUNNEL_PID_FILE}")"
        [[ -n "${u}" ]] && printf 'URL    : %s\n' "${u}" && printf 'OpenAI : %s/v1\n' "${u}"
      else
        printf 'Tunnel : STOPPED\n'
      fi
      ;;
    *)
      die "Usage: qwen4ctl tunnel <start|stop|status|url>"
      ;;
  esac
}

cmd_start() {
  load_config
  local opt_quant="${QUANT}"
  local opt_ctx="${CTX_SIZE}"
  local opt_port="${PORT}"
  local opt_host="${HOST}"
  local opt_ngl="${NGL}"
  local opt_effort="${EFFORT}"
  local opt_temp="${TEMP}"
  local opt_top_p="${TOP_P}"
  local opt_presence="${PRESENCE_PENALTY}"
  local opt_parallel="${PARALLEL}"
  local opt_kv_type="${KV_TYPE:-auto}"
  local opt_fa="${FA_MODE}"
  local opt_batch="${BATCH_SIZE}"
  local opt_ubatch="${UBATCH_SIZE}"
  local opt_threads="${THREADS}"
  local opt_spec="${SPEC_MODE:-auto}"
  local opt_spec_n_max="${SPEC_N_MAX:-}"
  local opt_warm_ngram="${WARM_NGRAM}"
  local opt_fast="0"
  local explicit_quant="0"
  local explicit_effort="0"
  local explicit_spec="0"
  local opt_public="0"
  local opt_api_key=""
  local opt_no_auth="0"
  local opt_timeout="420"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --quant)            opt_quant="${2:-}"; explicit_quant="1"; shift 2 ;;
      --ctx)              opt_ctx="${2:-}"; shift 2 ;;
      --port)             opt_port="${2:-}"; shift 2 ;;
      --host)             opt_host="${2:-}"; shift 2 ;;
      --ngl)              opt_ngl="${2:-}"; shift 2 ;;
      --effort)           opt_effort="${2:-}"; explicit_effort="1"; shift 2 ;;
      --temp)             opt_temp="${2:-}"; shift 2 ;;
      --top-p)            opt_top_p="${2:-}"; shift 2 ;;
      --presence-penalty) opt_presence="${2:-}"; shift 2 ;;
      --parallel)         opt_parallel="${2:-}"; shift 2 ;;
      --batch-size)       opt_batch="${2:-}"; shift 2 ;;
      --ubatch-size)      opt_ubatch="${2:-}"; shift 2 ;;
      --threads)          opt_threads="${2:-}"; shift 2 ;;
      --kv-type)          opt_kv_type="${2:-}"; shift 2 ;;
      --kv-q4)            opt_kv_type="q4_0"; shift ;;
      --kv-q8)            opt_kv_type="q8_0"; shift ;;
      --no-kv-q8)         opt_kv_type="f16"; shift ;;
      --no-fa)            opt_fa="off"; shift ;;
      --fa)               opt_fa="on"; shift ;;
      --spec)             opt_spec="${2:-}"; explicit_spec="1"; shift 2 ;;
      --spec-n-max)       opt_spec_n_max="${2:-}"; shift 2 ;;
      --dflash2)          opt_spec="dflash2"; explicit_spec="1"; shift ;;
      --mtp)              opt_spec="mtp"; explicit_spec="1"; shift ;;
      --no-mtp|--no-spec) opt_spec="off"; explicit_spec="1"; shift ;;
      --fast)             opt_fast="1"; shift ;;
      --warm-ngram)       opt_warm_ngram="1"; shift ;;
      --no-warm-ngram)    opt_warm_ngram="0"; shift ;;
      --public)           opt_public="1"; shift ;;
      --api-key)          opt_api_key="${2:-}"; shift 2 ;;
      --no-auth)          opt_no_auth="1"; shift ;;
      --timeout)          opt_timeout="${2:-}"; shift 2 ;;
      -h|--help)          cmd_help; exit 0 ;;
      *) die "Unknown start option: $1" ;;
    esac
  done

  if is_pid_running "${SERVER_PID_FILE}"; then
    info "llama-server is already running (PID $(read_pid "${SERVER_PID_FILE}"))."
    info "Use 'qwen4ctl status', 'qwen4ctl restart', or 'qwen4ctl stop'."
    return 0
  fi

  [[ -x "${LLAMA_SERVER}" ]] || die "llama-server not found at ${LLAMA_SERVER}. Run: qwen4ctl setup"

  local vtot=""
  if has_nvidia_gpu; then
    vtot="$(gpu_vram_total_mib)"
  fi

  if [[ "${opt_fast}" == "1" ]]; then
    if [[ "${explicit_quant}" == "0" ]]; then
      if [[ -f "${MODEL_DIR}/$(quant_filename "IQ2_S")" ]]; then
        opt_quant="IQ2_S"
        info "--fast preset: selected IQ2_S for maximum tok/s."
      else
        warn "--fast preset: IQ2_S not downloaded yet; keeping quant='${opt_quant}'. (Run 'qwen4ctl switch IQ2_S' for fastest speed.)"
      fi
    fi
    if [[ "${explicit_effort}" == "0" ]]; then
      opt_effort="low"
    fi
  fi

  if [[ "${opt_quant}" == "auto" ]]; then
    if [[ -n "${vtot}" ]]; then
      opt_quant="$(recommend_quant_for_vram "${vtot}")"
    fi
    [[ -n "${opt_quant}" ]] || die "Cannot auto-select quant. Run 'qwen4ctl setup' or pass --quant."
  fi
  is_valid_quant "${opt_quant}" || die "Invalid quant '${opt_quant}'. Choose: IQ2_S | Q2_K_XL | IQ3_XXS | IQ3_S"

  if [[ -z "${opt_ctx}" || "${opt_ctx}" == "auto" ]]; then
    opt_ctx="$(recommend_ctx_for_vram "${vtot}")"
  fi

  local resolved_ubatch="${opt_ubatch}"
  if [[ -z "${resolved_ubatch}" || "${resolved_ubatch}" == "auto" ]]; then
    resolved_ubatch="$(recommend_ubatch_for_vram "${vtot}")"
  fi

  local resolved_threads="${opt_threads}"
  if [[ -z "${resolved_threads}" || "${resolved_threads}" == "auto" ]]; then
    resolved_threads="$(detect_physical_cores)"
  fi

  local resolved_kv_type="${opt_kv_type}"
  if [[ -z "${resolved_kv_type}" || "${resolved_kv_type}" == "auto" ]]; then
    if [[ -n "${vtot}" && "${vtot}" =~ ^[0-9]+$ ]] && (( vtot < 28000 )) && \
       [[ "${opt_ctx}" =~ ^[0-9]+$ ]] && (( opt_ctx >= 393216 )); then
      resolved_kv_type="q4_0"
    elif [[ -n "${vtot}" && "${vtot}" =~ ^[0-9]+$ ]] && (( vtot < 22000 )); then
      resolved_kv_type="q8_0"
    elif [[ "${opt_ctx}" =~ ^[0-9]+$ ]] && (( opt_ctx >= 32768 )); then
      resolved_kv_type="q8_0"
    else
      resolved_kv_type="f16"
    fi
  fi
  case "${resolved_kv_type}" in
    f16|q8_0|q4_0) ;;
    *) die "Invalid --kv-type '${resolved_kv_type}'. Choose: auto | f16 | q8_0 | q4_0" ;;
  esac

  case "${opt_effort}" in
    high|xhigh|low|off) ;;
    *) die "Invalid --effort '${opt_effort}'. Choose: high | xhigh | low | off" ;;
  esac

  case "${opt_spec}" in
    auto|dflash2|mtp|off) ;;
    *) die "Invalid --spec '${opt_spec}'. Choose: auto | dflash2 | mtp | off" ;;
  esac

  if [[ -n "${opt_spec_n_max}" ]]; then
    if [[ ! "${opt_spec_n_max}" =~ ^[0-9]+$ ]] || (( opt_spec_n_max < 1 || opt_spec_n_max > 16 )); then
      die "Invalid --spec-n-max '${opt_spec_n_max}'. Must be an integer between 1 and 16."
    fi
  fi

  local resolved_spec="${opt_spec}"
  if [[ "${resolved_spec}" == "auto" ]]; then
    resolved_spec="$(recommend_spec_for_vram "${vtot}")"
  fi

  local resolved_spec_n_max="0"
  case "${resolved_spec}" in
    dflash2) resolved_spec_n_max="${opt_spec_n_max:-7}" ;;
    mtp)     resolved_spec_n_max="${opt_spec_n_max:-3}" ;;
    off)     resolved_spec_n_max="0" ;;
  esac

  local s1_path="${MODEL_DIR}/$(quant_filename "${opt_quant}")"
  local s2_link="${MODEL_DIR}/$(quant_shard2_linkname "${opt_quant}")"
  local df_path="${MODEL_DIR}/${DFLASH2_REL}"
  [[ -f "${s1_path}" ]] || die "Shard 1 not found: ${s1_path}. Run: qwen4ctl setup --quant ${opt_quant}"
  if [[ ! -e "${s2_link}" ]]; then
    ensure_shard2_symlink "${opt_quant}" "${MODEL_DIR}" || \
      die "Shared Shard 2 not found at ${MODEL_DIR}/${NGRAM_REL}. Run: qwen4ctl setup --quant ${opt_quant}"
  fi
  if [[ "${resolved_spec}" == "dflash2" && "$(file_size_bytes "${df_path}")" != "${DFLASH2_EXPECTED_BYTES}" ]]; then
    ensure_hf_file "${DFLASH2_REPO_ID}" "${DFLASH2_REL}" "${DFLASH2_EXPECTED_BYTES}" "DFlash2 drafter (Q8_0)" "${HF_TOKEN:-}"
  fi

  # API key protection for public tunnel
  if [[ "${opt_public}" == "1" && -z "${opt_api_key}" && "${opt_no_auth}" == "0" ]]; then
    opt_api_key="$(generate_api_key)"
    info "Generated API key for public tunnel (disable with --no-auth): ${opt_api_key}"
  fi

  # Save active runtime settings (chmod 600 to protect API key)
  umask 077
  cat > "${RUNTIME_FILE}" <<EOF
RT_API_KEY=$(printf '%q' "${opt_api_key}")
RT_PORT=$(printf '%q' "${opt_port}")
RT_QUANT=$(printf '%q' "${opt_quant}")
RT_CTX_SIZE=$(printf '%q' "${opt_ctx}")
RT_EFFORT=$(printf '%q' "${opt_effort}")
RT_SPEC=$(printf '%q' "${resolved_spec}")
RT_SPEC_N_MAX=$(printf '%q' "${resolved_spec_n_max}")
EOF
  chmod 600 "${RUNTIME_FILE}"
  umask 022

  # Persist preferred non-secret defaults
  QUANT="${opt_quant}"
  PORT="${opt_port}"
  HOST="${opt_host}"
  NGL="${opt_ngl}"
  CTX_SIZE="${opt_ctx}"
  EFFORT="${opt_effort}"
  TEMP="${opt_temp}"
  TOP_P="${opt_top_p}"
  PRESENCE_PENALTY="${opt_presence}"
  PARALLEL="${opt_parallel}"
  KV_TYPE="${opt_kv_type}"
  FA_MODE="${opt_fa}"
  BATCH_SIZE="${opt_batch}"
  UBATCH_SIZE="${opt_ubatch}"
  THREADS="${opt_threads}"
  SPEC_MODE="${opt_spec}"
  SPEC_N_MAX="${opt_spec_n_max}"
  WARM_NGRAM="${opt_warm_ngram}"
  save_config

  local -a args=(
    -m "${s1_path}"
    -ngl "${opt_ngl}"
    -c "${opt_ctx}"
    -b "${opt_batch}"
    -ub "${resolved_ubatch}"
    -t "${resolved_threads}"
    -np "${opt_parallel}"
    --host "${opt_host}"
    --port "${opt_port}"
    --alias "${ALIAS_NAME}"
    --jinja
    --reasoning-effort "${opt_effort}"
    --temp "${opt_temp}"
    --top-p "${opt_top_p}"
    --presence-penalty "${opt_presence}"
  )

  case "${resolved_kv_type}" in
    q4_0) args+=(-fa on -ctk q4_0 -ctv q4_0) ;;
    q8_0) args+=(-fa on -ctk q8_0 -ctv q8_0) ;;
    f16)
      if [[ "${opt_fa}" == "off" ]]; then
        args+=(-fa off)
      else
        args+=(-fa on)
      fi
      ;;
  esac

  case "${resolved_spec}" in
    dflash2)
      args+=(-md "${df_path}" -ngld "${opt_ngl}" --spec-type draft-dflash2 --spec-draft-n-max "${resolved_spec_n_max}")
      ;;
    mtp)
      args+=(--spec-type draft-mtp --spec-draft-n-max "${resolved_spec_n_max}")
      ;;
    off)
      ;;
  esac

  if [[ -n "${opt_api_key}" ]]; then
    args+=(--api-key "${opt_api_key}")
  fi

  # Optional OS page-cache warm-up for Shard 2 n-gram (safe reclaimable cache, zero OOM risk)
  local ram_gb
  ram_gb="$(system_ram_gb)"
  local should_warm="0"
  if [[ "${opt_warm_ngram}" == "1" ]]; then
    should_warm="1"
  elif [[ "${opt_warm_ngram}" == "auto" ]]; then
    if awk -v r="${ram_gb}" 'BEGIN {exit (r+0 >= 36.0) ? 0 : 1}'; then
      should_warm="1"
    fi
  fi
  if [[ "${should_warm}" == "1" && -f "${MODEL_DIR}/${NGRAM_REL}" ]]; then
    info "Warming Shard 2 n-gram into OS page cache (RAM=${ram_gb} GB)..."
    local t_start t_end
    t_start="$(date +%s)"
    cat "${MODEL_DIR}/${NGRAM_REL}" >/dev/null 2>&1 || warn "n-gram warm-up skipped (read failed)."
    t_end="$(date +%s)"
    info "n-gram page-cache warm-up finished in $(( t_end - t_start ))s."
  elif [[ "${opt_warm_ngram}" == "auto" ]]; then
    info "Skipping n-gram RAM warm-up (RAM=${ram_gb} GB < 36 GB; keeps T4 safe from RAM pressure)."
  fi

  : > "${SERVER_LOG}"
  local resolved_fa="${opt_fa}"
  [[ "${resolved_kv_type}" == "q4_0" || "${resolved_kv_type}" == "q8_0" ]] && resolved_fa="on"
  info "Launching llama-server (quant=${opt_quant}, ctx=${opt_ctx}, b=${opt_batch}, ub=${resolved_ubatch}, t=${resolved_threads}, fa=${resolved_fa}, kv=${resolved_kv_type}, effort=${opt_effort}, spec=${resolved_spec}(k=${resolved_spec_n_max}), port=${opt_port})..."
  LD_LIBRARY_PATH="${LLAMA_DIR}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    nohup "${LLAMA_SERVER}" "${args[@]}" </dev/null >>"${SERVER_LOG}" 2>&1 &
  local spid=$!
  echo "${spid}" > "${SERVER_PID_FILE}"

  local elapsed=0
  while (( elapsed < opt_timeout )); do
    if ! kill -0 "${spid}" 2>/dev/null; then
      rm -f "${SERVER_PID_FILE}"
      err "llama-server crashed during startup! Last 40 lines of ${SERVER_LOG}:"
      tail -n 40 "${SERVER_LOG}" >&2 || true
      exit 1
    fi
    if curl -fsS --max-time 2 "http://127.0.0.1:${opt_port}/health" >/dev/null 2>&1; then
      info "llama-server is READY (PID ${spid}, took ~${elapsed}s)!"
      break
    fi
    if (( elapsed > 0 && elapsed % 20 == 0 )); then
      local vram_info=""
      if has_nvidia_gpu; then
        local vfree vtot vused
        vfree="$(gpu_vram_free_mib)"
        vtot="$(gpu_vram_total_mib)"
        if [[ "${vfree}" =~ ^[0-9]+$ && "${vtot}" =~ ^[0-9]+$ ]]; then
          vused=$(( vtot - vfree ))
          vram_info=" | VRAM ${vused}/${vtot} MiB"
        fi
      fi
      info "Still loading model... (${elapsed}s / ${opt_timeout}s${vram_info})"
    fi
    sleep 2
    elapsed=$(( elapsed + 2 ))
  done

  if (( elapsed >= opt_timeout )); then
    warn "Health check timed out after ${opt_timeout}s (PID ${spid} may still be loading). Check: qwen4ctl logs server"
    return 1
  fi

  info "Local URL      : http://127.0.0.1:${opt_port}"
  info "OpenAI Base URL: http://127.0.0.1:${opt_port}/v1"
  [[ -n "${opt_api_key}" ]] && info "API Key        : ${opt_api_key}"

  if [[ "${opt_public}" == "1" ]]; then
    cmd_tunnel start
  fi
}

cmd_stop() {
  local stopped_any="0"
  if stop_pid_gracefully "cloudflared" "${TUNNEL_PID_FILE}"; then
    stopped_any="1"
  fi
  rm -f "${TUNNEL_URL_FILE}"

  if stop_pid_gracefully "llama-server" "${SERVER_PID_FILE}"; then
    stopped_any="1"
  fi
  rm -f "${RUNTIME_FILE}"

  if [[ "${stopped_any}" == "0" ]]; then
    info "Nothing is running."
  fi

  if has_nvidia_gpu; then
    info "GPU memory: $(gpu_vram_free_mib) MiB free / $(gpu_vram_total_mib) MiB total"
  fi
  return 0
}

cmd_restart() {
  cmd_stop
  cmd_start "$@"
}

cmd_status() {
  load_config
  load_runtime
  printf '=== qwen4ctl status ===\n'
  if is_pid_running "${SERVER_PID_FILE}"; then
    local spid
    spid="$(read_pid "${SERVER_PID_FILE}")"
    local health="loading"
    if curl -fsS --max-time 2 "http://127.0.0.1:${RT_PORT}/health" >/dev/null 2>&1; then
      health="healthy"
    fi
    printf 'Server  : RUNNING (PID %s, %s)\n' "${spid}" "${health}"
    printf 'Model   : %s (%s, ctx=%s, effort=%s, spec=%s)\n' "${REPO_ID}" "${RT_QUANT}" "${RT_CTX_SIZE:-auto}" "${RT_EFFORT}" "${RT_SPEC:-auto}"
    printf 'Local   : http://127.0.0.1:%s  (OpenAI: http://127.0.0.1:%s/v1)\n' "${RT_PORT}" "${RT_PORT}"
    if [[ -n "${RT_API_KEY:-}" ]]; then
      printf 'Auth    : API key enabled (%s)\n' "${RT_API_KEY}"
    else
      printf 'Auth    : none\n'
    fi
  else
    printf 'Server  : STOPPED\n'
  fi

  if is_pid_running "${TUNNEL_PID_FILE}"; then
    local turl=""
    [[ -f "${TUNNEL_URL_FILE}" ]] && turl="$(cat "${TUNNEL_URL_FILE}")"
    printf 'Tunnel  : RUNNING (PID %s) %s\n' "$(read_pid "${TUNNEL_PID_FILE}")" "${turl}"
    [[ -n "${turl}" ]] && printf 'Public  : %s/v1\n' "${turl}"
  else
    printf 'Tunnel  : STOPPED\n'
  fi

  if has_nvidia_gpu; then
    printf 'GPU     : %s | VRAM %s free / %s MiB total\n' "$(gpu_name)" "$(gpu_vram_free_mib)" "$(gpu_vram_total_mib)"
  else
    printf 'GPU     : none detected\n'
  fi
  printf 'RAM     : %s GB total | Disk free: %s GB (%s)\n' "$(system_ram_gb)" "$(free_disk_gb "${MODEL_DIR}")" "${MODEL_DIR}"
  return 0
}

cmd_logs() {
  local target="${1:-server}"
  local lines="${2:-50}"
  case "${target}" in
    server|llama)
      [[ -f "${SERVER_LOG}" ]] || die "No server log yet at ${SERVER_LOG}."
      tail -n "${lines}" "${SERVER_LOG}"
      ;;
    tunnel|cf|cloudflared)
      [[ -f "${TUNNEL_LOG}" ]] || die "No tunnel log yet at ${TUNNEL_LOG}."
      tail -n "${lines}" "${TUNNEL_LOG}"
      ;;
    *)
      die "Usage: qwen4ctl logs [server|tunnel] [lines]"
      ;;
  esac
}

cmd_chat() {
  load_config
  load_runtime
  if ! is_pid_running "${SERVER_PID_FILE}"; then
    die "llama-server is not running. Start it first with: qwen4ctl start"
  fi

  local prompt=""
  local system_msg="คุณเป็นผู้ช่วย AI ภาษาไทยที่ตอบชัดเจน กระชับ และเป็นธรรมชาติ"
  local no_think="0"
  local max_tokens="1024"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --system)     system_msg="${2:-}"; shift 2 ;;
      --no-think)   no_think="1"; shift ;;
      --max-tokens) max_tokens="${2:-}"; shift 2 ;;
      -h|--help)    cmd_help; exit 0 ;;
      *)
        if [[ -z "${prompt}" ]]; then
          prompt="$1"
        else
          prompt="${prompt} $1"
        fi
        shift
        ;;
    esac
  done

  [[ -n "${prompt}" ]] || die "Usage: qwen4ctl chat \"<prompt>\" [--system TEXT] [--no-think] [--max-tokens N]"

  CHAT_URL="http://127.0.0.1:${RT_PORT}/v1/chat/completions" \
  CHAT_MODEL="${ALIAS_NAME}" \
  CHAT_API_KEY="${RT_API_KEY:-}" \
  CHAT_SYSTEM="${system_msg}" \
  CHAT_PROMPT="${prompt}" \
  CHAT_NO_THINK="${no_think}" \
  CHAT_MAX_TOKENS="${max_tokens}" \
  CHAT_TEMP="${TEMP}" \
  CHAT_TOP_P="${TOP_P}" \
  CHAT_PRESENCE="${PRESENCE_PENALTY}" \
  python3 - <<'PY'
import json
import os
import sys
import time
import urllib.request
import urllib.error

url = os.environ["CHAT_URL"]
payload = {
    "model": os.environ["CHAT_MODEL"],
    "messages": [
        {"role": "system", "content": os.environ["CHAT_SYSTEM"]},
        {"role": "user", "content": os.environ["CHAT_PROMPT"]},
    ],
    "temperature": float(os.environ["CHAT_TEMP"]),
    "top_p": float(os.environ["CHAT_TOP_P"]),
    "presence_penalty": float(os.environ["CHAT_PRESENCE"]),
    "max_tokens": int(os.environ["CHAT_MAX_TOKENS"]),
}
if os.environ["CHAT_NO_THINK"] == "1":
    payload["reasoning_effort"] = "off"

headers = {"Content-Type": "application/json"}
api_key = os.environ.get("CHAT_API_KEY", "")
if api_key:
    headers["Authorization"] = f"Bearer {api_key}"

req = urllib.request.Request(
    url,
    data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
    headers=headers,
    method="POST",
)
t0 = time.perf_counter()
try:
    with urllib.request.urlopen(req, timeout=300) as resp:
        data = json.loads(resp.read().decode("utf-8"))
except urllib.error.HTTPError as e:
    print(f"[ERROR] HTTP {e.code}: {e.read().decode('utf-8', errors='replace')}", file=sys.stderr)
    sys.exit(1)
elapsed = max(time.perf_counter() - t0, 1e-6)

msg = data["choices"][0]["message"]
reasoning = msg.get("reasoning_content")
content = msg.get("content", "")
if reasoning:
    print("--- thinking ---")
    print(reasoning.strip())
    print("--- answer ---")
print(content.strip())
usage = data.get("usage")
if usage:
    ctok = usage.get("completion_tokens") or 0
    timings = data.get("timings") or {}
    srv_tps = timings.get("predicted_per_second")
    if isinstance(srv_tps, (int, float)) and srv_tps > 0:
        speed_str = f", speed={srv_tps:.1f} tok/s (server)"
    elif ctok:
        speed_str = f", speed={ctok / elapsed:.1f} tok/s (wall)"
    else:
        speed_str = ""
    print(f"\n[tokens: prompt={usage.get('prompt_tokens')}, completion={ctok}, total={usage.get('total_tokens')}{speed_str}]")
PY
}

cmd_switch() {
  load_config
  local new_q="${1:-}"
  local hf_token="${2:-${HF_TOKEN:-}}"
  [[ -n "${new_q}" ]] || die "Usage: qwen4ctl switch <IQ2_S|Q2_K_XL|IQ3_XXS|IQ3_S> [hf_token]"
  is_valid_quant "${new_q}" || die "Invalid quant '${new_q}'. Choose: IQ2_S | Q2_K_XL | IQ3_XXS | IQ3_S"

  local s1_rel s1_exp s1_path s1_sz
  s1_rel="$(quant_filename "${new_q}")"
  s1_exp="$(quant_expected_bytes "${new_q}")"
  s1_path="${MODEL_DIR}/${s1_rel}"
  s1_sz="$(file_size_bytes "${s1_path}")"

  mkdir -p "${MODEL_DIR}"
  if [[ "${s1_sz}" != "${s1_exp}" ]]; then
    local need_gb=$(( (s1_exp / 1073741824) + 2 ))
    local avail_gb
    avail_gb="$(free_disk_gb "${MODEL_DIR}")"
    if (( avail_gb < need_gb )); then
      die "Not enough disk space for ${new_q}: ${avail_gb} GB free, need ~${need_gb} GB."
    fi
  fi
  ensure_hf_file "${REPO_ID}" "${s1_rel}" "${s1_exp}" "Shard 1 (${new_q})" "${hf_token}"

  ensure_shard2_symlink "${new_q}" "${MODEL_DIR}" || \
    warn "Shared Shard 2 not found yet at ${MODEL_DIR}/${NGRAM_REL}. Run 'qwen4ctl setup --quant ${new_q}'."

  QUANT="${new_q}"
  save_config
  info "Switched default quant to ${new_q}."
  info "Run 'qwen4ctl restart' to load the new model."
}

cmd_clean() {
  load_config
  local remove_all="0"
  if [[ "${1:-}" == "--all" ]]; then
    remove_all="1"
  fi
  cmd_stop
  rm -f "${SERVER_LOG}" "${TUNNEL_LOG}" "${TUNNEL_URL_FILE}"
  info "Cleared logs."
  if [[ "${remove_all}" == "1" ]]; then
    if [[ -d "${MODEL_DIR}" ]]; then
      info "Removing downloaded model files at ${MODEL_DIR}..."
      rm -rf "${MODEL_DIR}"
      info "Model files removed."
    fi
  fi
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
main() {
  local cmd="${1:-help}"
  shift || true
  case "${cmd}" in
    install)           cmd_install "$@" ;;
    doctor)            cmd_doctor "$@" ;;
    setup)             cmd_setup "$@" ;;
    start)             cmd_start "$@" ;;
    stop)              cmd_stop "$@" ;;
    restart)           cmd_restart "$@" ;;
    status)            cmd_status "$@" ;;
    tunnel)            cmd_tunnel "$@" ;;
    logs)              cmd_logs "$@" ;;
    chat)              cmd_chat "$@" ;;
    switch)            cmd_switch "$@" ;;
    clean)             cmd_clean "$@" ;;
    -h|--help|help)    cmd_help ;;
    -v|--version|version) printf 'qwen4ctl v%s\n' "${VERSION}" ;;
    *)
      err "Unknown command: ${cmd}"
      cmd_help
      exit 1
      ;;
  esac
}

main "$@"
