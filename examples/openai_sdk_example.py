#!/usr/bin/env python3
"""Example using the official OpenAI Python SDK (installed via `uv sync`).

Auto-loads endpoint & API key from ~/.cwen/sessions/<session>.env
or from OPENAI_BASE_URL / OPENAI_API_KEY environment variables.
"""

import os

from openai import OpenAI

from common import DEFAULT_SESSION, resolve_connection


def main():
    base_url, api_key, model = resolve_connection(
        session=os.environ.get("CWEN_SESSION") or os.environ.get("COLAB_AI_SESSION") or DEFAULT_SESSION
    )
    print(f"Using base_url={base_url}, model={model}")
    client = OpenAI(base_url=base_url, api_key=api_key or "EMPTY")

    # 1) Normal Thai chat (Centillex recommended sampling)
    resp = client.chat.completions.create(
        model=model,
        messages=[
            {"role": "system", "content": "คุณเป็นผู้ช่วย AI ภาษาไทยที่ตอบชัดเจน กระชับ"},
            {"role": "user", "content": "อธิบายความต่างระหว่าง RAG กับ Fine-tuning แบบสั้น ๆ"},
        ],
        temperature=0.6,
        top_p=0.95,
        presence_penalty=1.5,
        max_tokens=512,
    )
    print("\n=== Thinking Mode ===")
    print(resp.choices[0].message.content)

    # 2) Fast response (disable thinking)
    resp_fast = client.chat.completions.create(
        model=model,
        messages=[{"role": "user", "content": "ขอชื่อเมืองหลวงของไทยและญี่ปุ่นอย่างละ 1 บรรทัด"}],
        temperature=0.6,
        top_p=0.95,
        presence_penalty=1.5,
        max_tokens=128,
        extra_body={"reasoning_effort": "off"},
    )
    print("\n=== Fast Mode (no-think) ===")
    print(resp_fast.choices[0].message.content)


if __name__ == "__main__":
    main()
