#!/usr/bin/env bash
# Macローカル完結の議事録生成パイプライン
#   音声 → whisperX(文字起こし+話者分離) → Ollama qwen3:8b(要約) → 議事録Markdown保存
# 使い方:
#   gijiroku.sh <音声/動画ファイル> [min_speakers] [max_speakers]
#   ※話者数が分かるときは必ず指定する（自動推定は少数発言者を取りこぼしやすい。実人数±1が目安）
# 環境変数:
#   WHISPERX_MODEL  既定 large-v3。実測では処理時間の大半が話者分離のため、モデルを
#                   小さくしても大して速くならず精度だけ落ちる（42分音声: large-v3=41分/medium=34分）。
#                   メモリ不足時のみ small へ
#   TITLE           議事録タイトル（既定: ファイル名）
#   GLOSSARY_FILE   固有名詞辞書（1行1語: 人名・社名・専門用語）。認識をその表記に寄せる。
#                   未指定でも ./glossary.txt か ~/.config/whisperx/glossary.txt があれば自動使用
#   SPEAKERS        話者の実名対応（例: SPEAKERS="SPEAKER_00=田中,SPEAKER_01=佐藤"）。
#                   指定すると議事録・全文が実名表記になる
#   OUTPUT_DIR      議事録の保存先（既定: カレントディレクトリ）。作業ファイルは $OUTPUT_DIR/work/ 配下
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
VENV="$HOME/.venvs/whisperx"
KNOWLEDGE_DIR="${OUTPUT_DIR:-$PWD}"

INPUT="${1:?音声/動画ファイルを指定してください}"
MIN_SPK="${2:-}"
MAX_SPK="${3:-}"

BASENAME="$(basename "${INPUT%.*}")"
TITLE="${TITLE:-$BASENAME}"
DATE="$(date +%Y-%m-%d)"
WORK="$KNOWLEDGE_DIR/work/${DATE}_${BASENAME}"
mkdir -p "$WORK" "$KNOWLEDGE_DIR"

# Ollama起動確認
if ! curl -s http://localhost:11434/api/version > /dev/null; then
  echo "ERROR: Ollamaが起動していません。Ollama.appを起動してください。" >&2
  exit 1
fi

# HFトークン（pyannoteのgatedモデル用）
HF_TOKEN="${HF_TOKEN:-$(tr -d '[:space:]' < "$HOME/.config/whisperx/hf_token")}"

SPK_OPTS=()
[[ -n "$MIN_SPK" ]] && SPK_OPTS+=(--min_speakers "$MIN_SPK")
[[ -n "$MAX_SPK" ]] && SPK_OPTS+=(--max_speakers "$MAX_SPK")

# 固有名詞辞書（hotwords）: 指定ファイル → カレント → ~/.config の順
GLOSSARY_FILE="${GLOSSARY_FILE:-}"
if [[ -z "$GLOSSARY_FILE" ]]; then
  for cand in "./glossary.txt" "$HOME/.config/whisperx/glossary.txt"; do
    [[ -f "$cand" ]] && GLOSSARY_FILE="$cand" && break
  done
fi
if [[ -n "$GLOSSARY_FILE" && -f "$GLOSSARY_FILE" ]]; then
  HOTWORDS="$(grep -v '^#' "$GLOSSARY_FILE" | tr '\n' ',' | sed 's/,,*/,/g; s/^,//; s/,$//')"
  if [[ -n "$HOTWORDS" ]]; then
    SPK_OPTS+=(--hotwords "$HOTWORDS")
    echo "辞書使用: $GLOSSARY_FILE" >&2
  fi
fi

MODEL="${WHISPERX_MODEL:-large-v3}"
echo "=== [1/3] 文字起こし＋話者分離 (whisperX) ===" >&2
"$VENV/bin/whisperx" "$INPUT" \
  --model "$MODEL" \
  --language ja \
  --device cpu \
  --compute_type int8 \
  --diarize \
  --hf_token "$HF_TOKEN" \
  ${SPK_OPTS[@]+"${SPK_OPTS[@]}"} \
  --output_dir "$WORK" \
  --output_format all \
  --print_progress True

JSON="$(ls "$WORK"/*.json | head -1)"
echo "=== [2/3] 話者ラベル付きテキスト生成 ===" >&2
python3 "$HERE/json_to_transcript.py" "$JSON" > "$WORK/transcript_raw.txt"

# 幻覚フィルタ: Whisperが無音/BGM区間で捏造する定型句を「句だけ」除去する。
# 行ごと消すと同じ行に結合された実発言まで失うため、句を消した後に空になった行のみ削除。
# 1段目（Python）: 話者の境界で2行に割れた定型句も拾う。発話をつないだ文字列で探し、当たった文字だけ削る
# 2段目（sed）: 同じ定型句の保険。定型句を変えるときは json_to_transcript.py とそろえる
# grep は不一致で終了コード1を返すため、pipefail 下では || true が必須（幻覚ゼロの会議で落ちる）
python3 "$HERE/json_to_transcript.py" "$JSON" --filter-hallucinations \
  --count-file "$WORK/hallucination_count.txt" > "$WORK/transcript_pre.txt"
PY_COUNT=$(tr -d '[:space:]' < "$WORK/hallucination_count.txt")
SED_COUNT=$({ grep -oE '(ご視聴|ご清聴)ありがとうございました|チャンネル登録(と高評価)?(よろしく)?お願いします' "$WORK/transcript_pre.txt" || true; } | wc -l | tr -d ' ')
HALLUCINATION_COUNT=$((PY_COUNT + SED_COUNT))
sed -E 's/((ご視聴|ご清聴)ありがとうございました|チャンネル登録(と高評価)?(よろしく)?お願いします)[。!！]*//g' "$WORK/transcript_pre.txt" \
  | { grep -vE '^\[[0-9:]+\] \[[^]]+\][[:space:]]*$' || true; } > "$WORK/transcript.txt"
rm -f "$WORK/transcript_pre.txt" "$WORK/hallucination_count.txt" "$WORK/removed_hallucinations.diff"
if [[ "$HALLUCINATION_COUNT" -gt 0 ]]; then
  diff "$WORK/transcript_raw.txt" "$WORK/transcript.txt" > "$WORK/removed_hallucinations.diff" || true
  echo "幻覚定型句を${HALLUCINATION_COUNT}箇所除去（差分: $WORK/removed_hallucinations.diff、原文: transcript_raw.txt）" >&2
fi

# 話者の実名化（SPEAKERS="SPEAKER_00=田中,SPEAKER_01=佐藤"）
if [[ -n "${SPEAKERS:-}" ]]; then
  python3 - "$WORK/transcript.txt" "$SPEAKERS" <<'PY'
import sys
path, mapping = sys.argv[1], sys.argv[2]
pairs = dict(p.split("=", 1) for p in mapping.split(",") if "=" in p)
text = open(path, encoding="utf-8").read()
for k in sorted(pairs, key=len, reverse=True):
    text = text.replace(k, pairs[k])
open(path, "w", encoding="utf-8").write(text)
PY
  echo "話者を実名化: $SPEAKERS" >&2
fi

echo "=== [3/3] ローカルLLMで要約 (qwen3:8b) ===" >&2
python3 "$HERE/summarize_local.py" "$WORK/transcript.txt" "$TITLE" > "$WORK/summary.md"

OUT="$KNOWLEDGE_DIR/${DATE}_${BASENAME}_議事録.md"
{
  echo "---"
  echo "title: ${TITLE}"
  echo "date: ${DATE}"
  echo "type: 議事録"
  echo "source: $(basename "$INPUT")"
  echo "pipeline: whisperX(${MODEL}) + qwen3:8b (完全ローカル)"
  echo "---"
  echo
  echo "# ${TITLE}"
  echo
  cat "$WORK/summary.md"
  echo
  echo "## 全文文字起こし"
  echo
  echo '```'
  cat "$WORK/transcript.txt"
  echo '```'
} > "$OUT"

echo "完了: $OUT" >&2
