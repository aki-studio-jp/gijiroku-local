#!/usr/bin/env python3
# whisperXのJSON出力を話者ラベル付きテキストに変換
# - 単語ごとの speaker を優先し、1セグメント内で話者が替わる箇所で分割する
#   （セグメント単位の speaker だけだと、短い応答や交互の発言が前の話者に吸収される）
# - 同一話者の連続発言は結合
# 使い方: python3 json_to_transcript.py <whisperx出力.json>
import json
import sys


def fmt_time(sec):
    m, s = divmod(int(sec), 60)
    h, m = divmod(m, 60)
    return f"{h:02d}:{m:02d}:{s:02d}"


def iter_turns(data):
    """(start, speaker, text) を発話単位で返す。単語に speaker があればそれで区切る。"""
    for seg in data.get("segments", []):
        seg_speaker = seg.get("speaker", "SPEAKER_??")
        words = seg.get("words") or []
        if not any("speaker" in w for w in words):
            text = seg.get("text", "").strip()
            if text:
                yield seg.get("start", 0), seg_speaker, text
            continue
        cur_spk, cur_start, buf = None, None, []
        for w in words:
            spk = w.get("speaker", cur_spk or seg_speaker)
            if spk != cur_spk and buf:
                yield cur_start, cur_spk, "".join(buf)
                buf = []
            if not buf:
                cur_start = w.get("start", seg.get("start", 0))
            cur_spk = spk
            buf.append(w.get("word", ""))
        if buf:
            yield cur_start, cur_spk, "".join(buf)


def main():
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    blocks = []
    for start, speaker, text in iter_turns(data):
        text = text.strip()
        if not text:
            continue
        # 単語分割では文末の句読点が次話者の先頭に付くため、前の発話へ戻す
        if blocks:
            lead = ""
            while text and text[0] in "。、！？!?":
                lead += text[0]
                text = text[1:]
            blocks[-1][2] += lead
            if not text:
                continue
        if blocks and blocks[-1][1] == speaker:
            blocks[-1][2] += text
        else:
            blocks.append([start, speaker, text])
    for start, speaker, text in blocks:
        print(f"[{fmt_time(start)}] [{speaker}] {text}")


if __name__ == "__main__":
    main()
