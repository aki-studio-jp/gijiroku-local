#!/usr/bin/env python3
# whisperXのJSON出力を話者ラベル付きテキストに変換
# - 単語ごとの speaker を優先し、1セグメント内で話者が替わる箇所で分割する
#   （セグメント単位の speaker だけだと、短い応答や交互の発言が前の話者に吸収される）
# - 同一話者の連続発言は結合
# - --filter-hallucinations: 話者で行を分けた後では、定型句が話者の境界で2行に割れて
#   行単位の除去をすり抜ける。発話をつないだ文字列で探し、当たった文字だけ削る
# 使い方: python3 json_to_transcript.py <whisperx出力.json> [--filter-hallucinations] [--count-file <path>]
import json
import re
import sys

# gijiroku.sh の sed と同じ定型句（変えるときは両方そろえる）
HALLUCINATION_RE = re.compile(
    r"((ご視聴|ご清聴)ありがとうございました|チャンネル登録(と高評価)?(よろしく)?お願いします)[。!！]*"
)
# これより長い間が空いた発話どうしはつながない（離れた語を定型句に見立てない）
MAX_GAP_SEC = 2.0


def fmt_time(sec):
    m, s = divmod(int(sec), 60)
    h, m = divmod(m, 60)
    return f"{h:02d}:{m:02d}:{s:02d}"


def iter_turns(data):
    """(start, end, speaker, text) を発話単位で返す。単語に speaker があればそれで区切る。"""
    for seg in data.get("segments", []):
        seg_speaker = seg.get("speaker", "SPEAKER_??")
        words = seg.get("words") or []
        if not any("speaker" in w for w in words):
            text = seg.get("text", "").strip()
            if text:
                yield seg.get("start", 0), seg.get("end"), seg_speaker, text
            continue
        cur_spk, cur_start, cur_end, buf = None, None, None, []
        for w in words:
            spk = w.get("speaker", cur_spk or seg_speaker)
            if spk != cur_spk and buf:
                yield cur_start, cur_end, cur_spk, "".join(buf)
                buf = []
            if not buf:
                cur_start = w.get("start", seg.get("start", 0))
                cur_end = None
            cur_spk = spk
            if w.get("end") is not None:
                cur_end = w["end"]
            buf.append(w.get("word", ""))
        if buf:
            yield cur_start, cur_end, cur_spk, "".join(buf)


def remove_hallucinations(turns):
    """発話をつないだ文字列で定型句を探し、当たった文字だけ削る。(turns, 件数) を返す。"""
    groups, prev_end = [], None
    for i, (start, end, _spk, _text) in enumerate(turns):
        near = prev_end is None or start is None or start - prev_end <= MAX_GAP_SEC
        if groups and near:
            groups[-1].append(i)
        else:
            groups.append([i])
        prev_end = end if end is not None else start
    count = 0
    for idxs in groups:
        joined, owner = "", []
        for i in idxs:
            joined += turns[i][3]
            owner += [i] * len(turns[i][3])
        drop = [False] * len(joined)
        for m in HALLUCINATION_RE.finditer(joined):
            count += 1
            for p in range(m.start(), m.end()):
                drop[p] = True
        if not any(drop):
            continue
        kept = {i: [] for i in idxs}
        for ch, i, d in zip(joined, owner, drop):
            if not d:
                kept[i].append(ch)
        for i in idxs:
            turns[i][3] = "".join(kept[i]).strip()
    return turns, count


def main():
    args = sys.argv[1:]
    do_filter = "--filter-hallucinations" in args
    count_file = None
    if "--count-file" in args:
        count_file = args[args.index("--count-file") + 1]
    path = next(a for a in args if not a.startswith("--") and a != count_file)
    data = json.load(open(path, encoding="utf-8"))
    turns = [[s, e, spk, t.strip()] for s, e, spk, t in iter_turns(data)]
    turns = [t for t in turns if t[3]]
    count = 0
    if do_filter:
        turns, count = remove_hallucinations(turns)
    if count_file:
        open(count_file, "w", encoding="utf-8").write(f"{count}\n")
    blocks = []
    for start, _end, speaker, text in turns:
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
