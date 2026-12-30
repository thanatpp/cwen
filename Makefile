SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

CWEN     := ./bin/cwen
SESSION  ?= cwen
GPU      ?= L4
TTL      ?= 60
CTX      ?=
KV       ?=
SPEC     ?= auto
FAST     ?= 0
PUBLIC   ?= 0
LOCAL    ?= 0
ACTION   ?= status
TARGET   ?= server
N        ?= 60
ARGS     ?=
URL      ?=
KEY      ?=
Q        ?= สวัสดี ช่วยแนะนำตัวสั้น ๆ

PUBLIC_FLAG := $(if $(filter 1 true yes,$(PUBLIC)),--public,)
FAST_FLAG   := $(if $(filter 1 true yes,$(FAST)),--fast,)
CTX_FLAG    := $(if $(strip $(CTX)),--ctx $(CTX),)
KV_FLAG     := $(if $(strip $(KV)),--kv-type $(KV),)
SPEC_FLAG   := $(if $(strip $(SPEC)),--spec $(SPEC),)
LOCAL_FLAG  := $(if $(filter 1 true yes,$(LOCAL)),--local,)

.PHONY: help sync install install-opencode check test \
        up up-t4 connect down public \
        sessions status logs usage \
        chat repl bench claude opencode

help: ## Show available commands
	@printf 'cwen — Qwen in Colab (Qwen4-35B-A3B-TH + llama.cpp, L4/T4)\n\n'
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  make %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@printf '\nComposable flags: GPU=L4|T4|G4|A100  CTX=262144  KV=q8_0|q4_0|f16  SPEC=auto|dflash2|mtp|off  FAST=1  PUBLIC=1  TTL=60  LOCAL=1\n'

sync: ## Install dependencies with uv (.venv: colab CLI + openai)
	uv sync

install: ## Symlink cwen into ~/.local/bin/cwen
	$(CWEN) install

install-opencode: ## Merge cwen provider into ~/.config/opencode/opencode.json
	$(CWEN) install opencode -s $(SESSION)

check: ## Check tools, SSH key, defaults, and Colab balance
	$(CWEN) check

up: ## Start Colab VM (flags: GPU, CTX, KV, SPEC, FAST=1, PUBLIC=1, TTL)
	$(CWEN) up -s $(SESSION) --gpu $(GPU) --ttl $(TTL) $(CTX_FLAG) $(KV_FLAG) $(SPEC_FLAG) $(FAST_FLAG) $(PUBLIC_FLAG) $(ARGS)

up-t4: ## Start T4 + --fast (overrides .env CTX/KV/SPEC safely; add PUBLIC=1 if needed)
	$(CWEN) up -s $(SESSION) --gpu T4 --fast --ctx auto --kv-type auto --spec auto --ttl $(TTL) $(PUBLIC_FLAG) $(ARGS)

connect: ## Connect CLI to Colab Web UI (make connect URL=https://... KEY=sk-...)
	$(CWEN) connect -s $(SESSION) "$(URL)" "$(KEY)"

down: ## Stop tunnel and destroy VM (LOCAL=1 clears local state only)
	$(CWEN) down -s $(SESSION) $(LOCAL_FLAG)

public: ## Manage Cloudflare public URL (ACTION=start|stop|status|url)
	$(CWEN) public $(ACTION) -s $(SESSION)

sessions: ## List all active Colab VMs
	$(CWEN) sessions

status: ## Show tunnel, public URL, context, VM, and VRAM
	$(CWEN) status -s $(SESSION)

logs: ## Tail remote logs (TARGET=server|tunnel, N=60)
	$(CWEN) logs -s $(SESSION) $(TARGET) $(N)

usage: ## Show Compute Units balance and burn rate
	$(CWEN) usage

chat: ## Send a quick chat prompt (Q="...")
	$(CWEN) chat -s $(SESSION) "$(Q)"

repl: ## Start interactive streaming REPL (TTFT + tok/s)
	uv run python examples/chat_client.py --session $(SESSION) --interactive

bench: ## Run 3-prompt Thai TTFT & tok/s benchmark
	uv run python examples/benchmark_tps.py --session $(SESSION)

claude: ## Launch Claude Code via llama-server (/v1/messages)
	$(CWEN) claude -s $(SESSION)

opencode: ## Generate config and launch OpenCode
	$(CWEN) opencode -s $(SESSION)

test: ## Run local smoke tests (0 Compute Units)
	bash tests/smoke_test.sh
