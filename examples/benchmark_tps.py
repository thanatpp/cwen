#!/usr/bin/env python3
"""Streaming TTFT & decode tok/s benchmark for Qwen4-35B-A3B (Python stdlib only)."""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

from common import DEFAULT_SESSION, build_headers, resolve_connection

SUITE = [
    ("short_no_think", "สรุปข้อดีของ Mixture-of-Experts (MoE) 3 ข้อสั้น ๆ", "off"),
    ("prose_no_think", "เขียนบทความสั้น ๆ เรื่องการจัดการเวลาสำหรับโปรแกรมเมอร์ที่ทำงานระยะไกล ความยาวประมาณ 2 ย่อหน้า", "off"),
    ("reasoning_low", "ถ้าเครื่องพิมพ์ 3 เครื่องพิมพ์เอกสาร 300 แผ่นเสร็จใน 10 นาที เครื่องพิมพ์ 5 เครื่องจะพิมพ์ 500 แผ่นเสร็จในกี่นาที อธิบายสั้น ๆ", "low"),
]


def run_case(base_url: str, api_key: str, model: str, prompt: str, effort: str, max_tokens: int) -> dict:
    payload = {
        "model": model,
        "messages": [
            {"role": "system", "content": "คุณเป็นผู้ช่วย AI ภาษาไทยที่ตอบชัดเจนและกระชับ"},
            {"role": "user", "content": prompt},
        ],
        "temperature": 0.6,
        "top_p": 0.95,
        "presence_penalty": 1.5,
        "max_tokens": max_tokens,
        "stream": True,
        "stream_options": {"include_usage": True},
        "reasoning_effort": effort,
    }
    headers = build_headers(api_key)

    req = urllib.request.Request(
        f"{base_url}/chat/completions",
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers=headers,
        method="POST",
    )
    t0 = time.perf_counter()
    ttft = None
    usage = {}
    timings = {}
    with urllib.request.urlopen(req, timeout=300) as resp:
        for raw in resp:
            line = raw.decode("utf-8", errors="replace").strip()
            if not line.startswith("data:"):
                continue
            body = line[5:].strip()
            if body == "[DONE]":
                break
            chunk = json.loads(body)
            if chunk.get("usage"):
                usage = chunk["usage"]
            if chunk.get("timings"):
                timings = chunk["timings"]
            choices = chunk.get("choices") or []
            if choices and ttft is None:
                delta = choices[0].get("delta") or {}
                if delta.get("content") or delta.get("reasoning_content"):
                    ttft = time.perf_counter() - t0
    wall = max(time.perf_counter() - t0, 1e-6)
    ctok = usage.get("completion_tokens") or 0
    srv_tps = timings.get("predicted_per_second")
    if isinstance(srv_tps, (int, float)) and srv_tps > 0:
        tps = float(srv_tps)
        src = "srv"
    elif ttft is not None and wall - ttft > 0.05 and ctok:
        tps = ctok / (wall - ttft)
        src = "dec"
    else:
        tps = ctok / wall if ctok else 0.0
        src = "wall"
    return {"ttft": ttft or wall, "ctok": ctok, "wall": wall, "tps": tps, "src": src}


def main():
    parser = argparse.ArgumentParser(description="Benchmark TTFT and tok/s on Qwen4-35B-A3B")
    parser.add_argument("-s", "--session", default=DEFAULT_SESSION)
    parser.add_argument("--base-url", default="")
    parser.add_argument("--api-key", default="")
    parser.add_argument("--model", default="")
    parser.add_argument("--max-tokens", type=int, default=384)
    args = parser.parse_args()

    base_url, api_key, model = resolve_connection(
        session=args.session,
        base_url=args.base_url,
        api_key=args.api_key,
        model=args.model,
    )
    print(f"Benchmark target: {base_url} (model={model}, max_tokens={args.max_tokens})\n")
    print(f"{'Case':<18} {'Effort':<8} {'TTFT (s)':>9} {'Tokens':>8} {'Wall (s)':>9} {'Speed (tok/s)':>15}")
    print("-" * 72)

    speeds = []
    for name, prompt, effort in SUITE:
        try:
            r = run_case(base_url, api_key, model, prompt, effort, args.max_tokens)
        except (urllib.error.URLError, urllib.error.HTTPError) as e:
            print(f"[ERROR] {name}: {e}", file=sys.stderr)
            sys.exit(1)
        speeds.append(r["tps"])
        print(f"{name:<18} {effort:<8} {r['ttft']:>9.2f} {r['ctok']:>8} {r['wall']:>9.2f} {r['tps']:>10.1f} ({r['src']})")

    if speeds:
        avg_tps = sum(speeds) / len(speeds)
        print("-" * 72)
        print(f"{'Average decode':<46} {avg_tps:>10.1f} tok/s")


if __name__ == "__main__":
    main()
