# cwen — Qwen in Colab

Run [`centillex/Qwen4-35B-A3B-GSQ-RCO-TH-GGUF`](https://huggingface.co/centillex/Qwen4-35B-A3B-GSQ-RCO-TH-GGUF) with **`llama.cpp` (CUDA)** on Google Colab **`L4`** or **`T4`** via [`google-colab-cli`](https://github.com/googlecolab/google-colab-cli) or the **Colab Web UI** — with Cloudflare Public HTTPS URL, native **Claude Code** (`/v1/messages`), and **OpenCode** support.

## Quick Start

### 1. Setup (one time)
```bash
make sync                                # uv sync (.venv with Python 3.12 + colab CLI + openai)
cp .env.example .env && chmod 600 .env   # optional: set HF_TOKEN, CWEN_CTX, CWEN_KV_TYPE
make check                               # verify tools, SSH key (Ed25519), defaults & CU balance
```

### 2. Start a Server

**Option A — CLI (`make up` / `make up-t4`)**
```bash
make up                          # L4 default (IQ3_XXS + MTP + n-gram RAM warm-up)
make up FAST=1                   # L4 max tok/s (IQ2_S + MTP + effort=low)
make up PUBLIC=1                 # add Cloudflare Public HTTPS URL + auto API key
make up CTX=262144 KV=q8_0       # L4 256K context (KV q8_0)
make up CTX=512000 KV=q4_0       # L4 500K context (KV q4_0)
make up-t4                       # T4 budget preset (IQ2_S + ctx auto 8192)
make up-t4 PUBLIC=1              # T4 + Public HTTPS URL
```

**Option B — Colab Web UI → Local CLI** *(useful if CLI L4 hits HTTP 503)*
1. Upload [`notebooks/Qwen4_35B_TH_Colab.ipynb`](./notebooks/Qwen4_35B_TH_Colab.ipynb) to [Google Colab](https://colab.research.google.com/) and pick `Runtime → Change runtime type → L4 GPU`.
2. Run **Cells 1–4** (defaults: `262144`, `q8_0`, public tunnel enabled).
3. Copy the command printed by Cell 4 and run it locally:
```bash
make connect URL="https://xxxx.trycloudflare.com" KEY="sk-qwen4-..."
```

### 3. Use & Stop
Default local endpoint: `http://127.0.0.1:8081/v1` *(port `8081` avoids Colab's built-in `8080`)*.

```bash
make chat Q="Summarize Mixture-of-Experts in 3 bullet points."
make repl                        # streaming REPL (shows TTFT + tok/s)
make bench                       # 3-prompt Thai benchmark
make claude                      # Claude Code (native /v1/messages)
make opencode                    # OpenCode with reasoning variants
uv run python examples/openai_sdk_example.py

make status                      # tunnel, public URL, context, VM & VRAM
make logs TARGET=server N=60     # tail logs (server | tunnel)
make down                        # destroy Colab VM (stops billing!)
make down LOCAL=1                # clear local Web UI connection only
```

## Commands

| `make` target | `./bin/cwen` equivalent | Description |
|---|---|---|
| `make sync` | — | Install dependencies with `uv sync` |
| `make install` | `install` | Symlink `cwen` into `~/.local/bin/cwen` |
| `make check` | `check` | Check tools, SSH key, defaults, and Colab balance |
| `make up [FLAGS]` | `up ...` | Start VM (`GPU`, `CTX`, `KV`, `FAST=1`, `PUBLIC=1`, `TTL`, `ARGS`) |
| `make up-t4 [PUBLIC=1]` | `up --gpu T4 --fast --ctx auto --kv-type auto` | Start T4 safely (overrides L4 `.env` `CTX`/`KV`) |
| `make connect URL=... KEY=...` | `connect <URL> [KEY]` | Attach CLI to a Colab Web UI tunnel |
| `make down [LOCAL=1]` | `down [--local\|--keep-vm]` | Stop VM or clear local state (`disconnect` alias) |
| `make public ACTION=...` | `public <start\|stop\|status\|url>` | Manage Cloudflare Quick Tunnel |
| `make sessions` / `status` / `logs` / `usage` | same | Inspect VMs, logs, and Compute Units |
| `make chat Q="..."` / `repl` / `bench` | `chat` / `examples/*.py` | Chat, streaming REPL, and TTFT/`tok/s` benchmark |
| `make claude` / `opencode` | `claude [--print-env]` / `opencode` | Launch Claude Code or OpenCode against active server |
| `make test` | `bash tests/smoke_test.sh` | Run local smoke tests (0 CU) |

## Quantization & Colab Cost

| Quant | Shard 1 | VRAM (base) | Recovery | Best for |
|---|---:|---:|---:|---|
| **`IQ2_S`** | 13.39 GB | 11.88 GB | 95.3% | `T4` 15 GB & `FAST=1` |
| **`Q2_K_XL`** | 14.46 GB | 12.96 GB | 96.0% | Tight `T4` (`--ctx 4096 --kv-type q8_0`) |
| **`IQ3_XXS`** | 15.54 GB | 14.03 GB | **100.2%** | **`L4` 24 GB default** |
| **`IQ3_S`** | 16.61 GB | 15.11 GB | 98.4% | `L4` 24 GB higher precision |

- All builds share Shard 2 `ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf` (`21.76 GB`) via SSD `mmap` — do **not** use `--no-mmap`/`--mlock` or store models on Google Drive (`/content/drive`).
- Approximate burn rates (dynamic on Colab): **L4** `~2.7 CU/hr` (~36 hr / 100 CU), **T4** `~1.3 CU/hr` (~75 hr / 100 CU). Session cap: ~12 hr (Pro / PAYG), ~24 hr (Pro+).

## Highlights

- **MTP speculative decoding on by default** — ~1.3x–1.5x faster decode using the built-in `0.49 GB` head (`--no-mtp` to disable).
- **L4 n-gram RAM warm-up** — pre-reads Shard 2 into OS page cache when RAM ≥ 36 GB (skipped automatically on T4).
- **Auto-tuned `llama-server` & KV cache** — selects `q8_0` on T4 / `ctx >= 32K` and `q4_0` on ≤24 GB GPUs at `ctx >= 384K` (`--kv-type` to override).
- **Secure public tunnel** — Cloudflare Quick Tunnel with an auto-generated `sk-qwen4-...` API key.
- **Direct coding clients** — `make claude` uses `llama-server`'s native `/v1/messages`; `make opencode` writes `~/.cwen/sessions/<session>.opencode.json` (`chmod 600`). No Docker or LiteLLM needed.

## Project Layout

```text
.
├── bin/cwen                        # Local CLI (up/down, connect, tunnel, claude, opencode)
├── scripts/qwen4ctl.sh             # Remote VM helper (llama.cpp CUDA, cloudflared, HF downloads)
├── notebooks/Qwen4_35B_TH_Colab.ipynb  # Self-contained Colab Web UI notebook
├── assets/                         # claude-code-env.sh wrapper & opencode.json template
├── examples/                       # common.py, chat_client.py, openai_sdk_example.py, benchmark_tps.py
├── tests/smoke_test.sh             # Local syntax, guardrail, Makefile, notebook & mock HTTP tests
├── Makefile                        # Composable command shortcuts
├── .env.example                    # Default CWEN_* settings (legacy COLAB_AI_* also accepted)
└── pyproject.toml / uv.lock        # uv project config (Python 3.12+)
```

## Test
```bash
make test
```
