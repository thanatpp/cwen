#!/usr/bin/env python3
"""Minimal streaming Thai chat client & REPL (Python stdlib only)."""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

from common import DEFAULT_SESSION, DEFAULT_SYSTEM, build_headers, resolve_connection


def send_chat(base_url: str, api_key: str, model: str, messages: list, args, no_think: bool) -> str:
    url = f"{base_url}/chat/completions"
    payload = {
        "model": model,
        "messages": messages,
        "temperature": args.temperature,
        "top_p": args.top_p,
        "presence_penalty": args.presence_penalty,
        "max_tokens": args.max_tokens,
        "stream": not args.no_stream,
    }
    if not args.no_stream:
        payload["stream_options"] = {"include_usage": True}
    if no_think:
        payload["reasoning_effort"] = "off"
    elif args.effort:
        payload["reasoning_effort"] = args.effort

    headers = build_headers(api_key)

    req = urllib.request.Request(
        url,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers=headers,
        method="POST",
    )

    t0 = time.perf_counter()
    first_tok_t = None
    in_think = False
    answer_chunks = []
    usage = None
    timings = None

    try:
        with urllib.request.urlopen(req, timeout=300) as resp:
            if args.no_stream:
                data = json.loads(resp.read().decode("utf-8"))
                elapsed = max(time.perf_counter() - t0, 1e-6)
                msg = data["choices"][0]["message"]
                reasoning = msg.get("reasoning_content")
                content = msg.get("content") or ""
                if reasoning:
                    print("--- thinking ---\n" + reasoning.strip() + "\n--- answer ---")
                print(content.strip())
                usage = data.get("usage")
                timings = data.get("timings")
                answer_chunks.append(content)
            else:
                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line.startswith("data:"):
                        continue
                    chunk_str = line[5:].strip()
                    if chunk_str == "[DONE]":
                        break
                    chunk = json.loads(chunk_str)
                    if chunk.get("usage"):
                        usage = chunk["usage"]
                    if chunk.get("timings"):
                        timings = chunk["timings"]
                    choices = chunk.get("choices") or []
                    if not choices:
                        continue
                    delta = choices[0].get("delta") or {}
                    r_txt = delta.get("reasoning_content") or ""
                    c_txt = delta.get("content") or ""
                    if (r_txt or c_txt) and first_tok_t is None:
                        first_tok_t = time.perf_counter()
                    if r_txt:
                        if not in_think:
                            print("--- thinking ---", flush=True)
                            in_think = True
                        print(r_txt, end="", flush=True)
                    if c_txt:
                        if in_think:
                            print("\n--- answer ---", flush=True)
                            in_think = False
                        print(c_txt, end="", flush=True)
                        answer_chunks.append(c_txt)
                print()
                elapsed = max(time.perf_counter() - t0, 1e-6)
    except urllib.error.HTTPError as e:
        print(f"\n[ERROR] HTTP {e.code}: {e.read().decode('utf-8', errors='replace')}", file=sys.stderr)
        sys.exit(1)
    except urllib.error.URLError as e:
        print(f"\n[ERROR] Cannot connect to {url}: {e.reason}", file=sys.stderr)
        print("Check './bin/cwen status' (make sure local tunnel or --public URL is active).", file=sys.stderr)
        sys.exit(1)

    ctok = (usage or {}).get("completion_tokens") or 0
    srv_tps = (timings or {}).get("predicted_per_second")
    ttft_str = f"TTFT={first_tok_t - t0:.2f}s, " if first_tok_t is not None else ""
    if isinstance(srv_tps, (int, float)) and srv_tps > 0:
        speed_str = f"speed={srv_tps:.1f} tok/s (server)"
    elif ctok and first_tok_t is not None and (elapsed - (first_tok_t - t0)) > 0.05:
        decode_t = elapsed - (first_tok_t - t0)
        speed_str = f"speed={ctok / decode_t:.1f} tok/s (stream)"
    elif ctok:
        speed_str = f"speed={ctok / elapsed:.1f} tok/s (wall)"
    else:
        speed_str = f"wall={elapsed:.2f}s"
    print(f"[{ttft_str}tokens={ctok}, {speed_str}]")
    return "".join(answer_chunks).strip()


def main():
    parser = argparse.ArgumentParser(description="Streaming Thai chat client for Qwen4-35B-A3B on Colab")
    parser.add_argument("prompt", nargs="*", help="Prompt text (omit when using --interactive)")
    parser.add_argument("-s", "--session", default=DEFAULT_SESSION, help=f"cwen session name (default: {DEFAULT_SESSION})")
    parser.add_argument("--base-url", default="", help="OpenAI-compatible base URL (e.g. https://xxx.trycloudflare.com/v1)")
    parser.add_argument("--api-key", default="", help="Bearer API key")
    parser.add_argument("--model", default="", help="Model name/alias")
    parser.add_argument("--system", default=DEFAULT_SYSTEM, help="System prompt")
    parser.add_argument("--temperature", type=float, default=0.6)
    parser.add_argument("--top-p", type=float, default=0.95)
    parser.add_argument("--presence-penalty", type=float, default=1.5)
    parser.add_argument("--max-tokens", type=int, default=1024)
    parser.add_argument("--effort", default="", choices=["", "off", "low", "high", "xhigh"])
    parser.add_argument("--no-think", action="store_true", help="Disable thinking (reasoning_effort='off')")
    parser.add_argument("--no-stream", action="store_true", help="Disable SSE streaming")
    parser.add_argument("-i", "--interactive", action="store_true", help="Interactive multi-turn REPL")
    args = parser.parse_args()

    base_url, api_key, model = resolve_connection(
        session=args.session,
        base_url=args.base_url,
        api_key=args.api_key,
        model=args.model,
    )

    if args.interactive:
        no_think = args.no_think
        messages = [{"role": "system", "content": args.system}]
        print(f"Connected target: {base_url} (model={model})")
        print("Commands: /exit  /clear  /think (toggle thinking mode)")
        while True:
            try:
                user_text = input("\nคุณ> ").strip()
            except (EOFError, KeyboardInterrupt):
                print("\nBye!")
                break
            if not user_text:
                continue
            if user_text in ("/exit", "/quit"):
                break
            if user_text == "/clear":
                messages = [{"role": "system", "content": args.system}]
                print("[cleared history]")
                continue
            if user_text == "/think":
                no_think = not no_think
                print(f"[thinking: {'OFF' if no_think else 'ON'}]")
                continue
            messages.append({"role": "user", "content": user_text})
            print("AI> ", end="", flush=True)
            reply = send_chat(base_url, api_key, model, messages, args, no_think)
            messages.append({"role": "assistant", "content": reply})
    else:
        prompt_text = " ".join(args.prompt).strip()
        if not prompt_text:
            parser.error("Provide a prompt or use --interactive (-i)")
        messages = [
            {"role": "system", "content": args.system},
            {"role": "user", "content": prompt_text},
        ]
        send_chat(base_url, api_key, model, messages, args, args.no_think)


if __name__ == "__main__":
    main()
