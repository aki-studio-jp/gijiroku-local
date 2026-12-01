#!/usr/bin/env python3
# ローカルLLM(Ollama qwen3:8b)で話者ラベル付き文字起こしを議事録に要約する
# 使い方: python3 summarize_local.py <transcript.txt> [タイトル]
import json
import re
import sys
import urllib.request

OLLAMA_URL = "http://localhost:11434/api/chat"
MODEL = "qwen3:8b"
CHUNK_CHARS = 9000  # num_ctx 16384 に収まる安全圏

# qwen3が混入させがちな簡体字→日本語漢字（プロンプト指示だけでは防げない）
KANJI_FIX = str.maketrans(
    "审应变发决议记说时实现报问间关点术业务东车马长门",
    "審応変発決議記説時実現報問間関点術業務東車馬長門",
)

SYSTEM_PROMPT = """あなたは日本語の議事録作成の専門家です。
話者ラベル([SPEAKER_00]等)付きの会議文字起こしから、正確で簡潔な議事録を作ります。
文字起こしに無い情報を創作してはいけません。不明な点は「不明」と書きます。
出力は日本語のみで、簡体字（中国語の漢字）は絶対に使いません。
出力をコードブロック(```)で囲んではいけません。Markdown本文のみを出力します。"""

SUMMARY_PROMPT = """次の会議文字起こしを議事録にまとめてください。
以下の見出し構成のMarkdownで出力してください。該当がない見出しは「なし」と書きます。

## 要約
(3行以内)

## 決定事項
- (箇条書き)

## ToDo
- [ ] 内容（担当: 誰 / 期限: いつ）※不明なら「不明」

## 未解決・次回確認
- (箇条書き)

## 主な発言・論点
- (話者ラベルごとの重要発言を箇条書き)

--- 文字起こし ---
{text}"""

MERGE_PROMPT = """次は同じ会議を分割して要約した複数の部分議事録です。
重複を統合し、同じ見出し構成(要約/決定事項/ToDo/未解決・次回確認/主な発言・論点)の
1つの議事録Markdownに統合してください。情報の創作は禁止です。

{text}"""


def call_ollama(prompt):
    payload = {
        "model": MODEL,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": prompt},
        ],
        "stream": False,
        "think": False,
        "options": {"num_ctx": 16384, "temperature": 0.2},
    }
    req = urllib.request.Request(
        OLLAMA_URL,
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=1800) as res:
        body = json.loads(res.read())
    content = body["message"]["content"]
    content = re.sub(r"<think>.*?</think>", "", content, flags=re.DOTALL).strip()
    content = re.sub(r"^```[a-zA-Z]*\n", "", content)
    content = re.sub(r"\n```$", "", content)
    return content.strip().translate(KANJI_FIX)


def split_chunks(text):
    if len(text) <= CHUNK_CHARS:
        return [text]
    lines = text.splitlines(keepends=True)
    chunks, buf = [], ""
    for line in lines:
        if len(buf) + len(line) > CHUNK_CHARS and buf:
            chunks.append(buf)
            buf = ""
        buf += line
    if buf:
        chunks.append(buf)
    return chunks


def main():
    if len(sys.argv) < 2:
        sys.exit("使い方: summarize_local.py <transcript.txt> [タイトル]")
    text = open(sys.argv[1], encoding="utf-8").read().strip()
    if not text:
        sys.exit("ERROR: 文字起こしが空です")

    chunks = split_chunks(text)
    if len(chunks) == 1:
        result = call_ollama(SUMMARY_PROMPT.format(text=chunks[0]))
    else:
        print(f"長文のため {len(chunks)} 分割で要約します", file=sys.stderr)
        partials = []
        for i, chunk in enumerate(chunks, 1):
            print(f"  部分要約 {i}/{len(chunks)}...", file=sys.stderr)
            partials.append(call_ollama(SUMMARY_PROMPT.format(text=chunk)))
        joined = "\n\n===== 部分議事録の区切り =====\n\n".join(partials)
        result = call_ollama(MERGE_PROMPT.format(text=joined))

    print(result)


if __name__ == "__main__":
    main()
