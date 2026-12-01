---
name: gijiroku-local
description: 会議・打ち合わせの録音/録画ファイル(m4a/mp3/wav/mp4)から、Macローカルだけで議事録Markdownを作る。whisperXで文字起こし＋話者分離し、Whisperの幻覚定型句を除去、SPEAKER_00などの話者ラベルを実名に置換し、Ollama qwen3:8bで要約/決定事項/ToDo/未解決に構造化する。外部APIに音声も文字起こしも送らないので、社外秘の会議に使える。ユーザーが音声/動画ファイルを渡して「議事録にして」「文字起こしして話者を分けて」「ローカルで議事録を作って」「社外に出せない会議をまとめて」と言ったときに使う。テキスト貼り付けの整理や、クラウドAPIでの翻訳・字幕焼き込みは対象外。
---

# gijiroku-local（Macローカル完結の議事録生成）

音声 → whisperX（文字起こし＋話者分離）→ 幻覚フィルタ → 実名化 → Ollama qwen3:8b（要約）→ 議事録Markdown。
全工程がMac上で完結し、外部にデータを送らない。

## 前提（初回のみ）

| 要素 | 内容 | 確認コマンド |
|---|---|---|
| マシン | Apple Silicon Mac（メモリ16GB以上推奨） | `uname -m` が `arm64` |
| ffmpeg | `brew install ffmpeg` | `ffmpeg -version` |
| whisperX | Python 3.12 の venv `~/.venvs/whisperx/` に `pip install whisperx` | `~/.venvs/whisperx/bin/whisperx --help` |
| HuggingFaceトークン | pyannote の gated モデル利用に必要。HFでアカウント登録→ `pyannote/speaker-diarization-community-1` の利用同意→Readトークンを `~/.config/whisperx/hf_token` に保存 | `test -s ~/.config/whisperx/hf_token` |
| Ollama | cask 版 `brew install --cask ollama-app` を起動し `ollama pull qwen3:8b`（約5GB） | `curl -s localhost:11434/api/tags` |

まとめて点検する:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/gijiroku-local/scripts/healthcheck.sh
```

全項目 ✅ になるまで、表示される対処を行う。

## 手順

### 1. 尺と話者数を確認する

長尺（1時間超）はほぼ実時間かかる。処理時間の大半は話者分離なので、モデルを小さくしても速くならない。
話者数が分かるなら必ず指定する（自動推定は発言の少ない人を取りこぼす。実人数±1が目安）。

### 2. 固有名詞辞書を用意する（任意）

人名・社名・専門用語を1行1語で `glossary.txt` に書き、カレントディレクトリに置く。例は `scripts/glossary.example.txt`。
認識がその表記に寄るが完全ではないので、手順5の目視確認と併用する。

### 3. 実行する

```bash
S=${CLAUDE_PLUGIN_ROOT}/skills/gijiroku-local/scripts
# 基本（話者数 2〜4 人の例）
bash $S/gijiroku.sh meeting.m4a 2 4
# タイトル指定
TITLE="7月定例会議" bash $S/gijiroku.sh meeting.m4a 2 4
```

環境変数: `TITLE`（議事録タイトル）/ `GLOSSARY_FILE`（辞書パス）/ `WHISPERX_MODEL`（既定 large-v3。メモリ不足時のみ small）/ `OUTPUT_DIR`（保存先）。

### 4. 話者を実名化して再実行する

1回目の出力で `[SPEAKER_00]` が誰かを本文から判断し、対応表を渡して再実行する。

```bash
SPEAKERS="SPEAKER_00=田中,SPEAKER_01=佐藤" bash $S/gijiroku.sh meeting.m4a 2 4
```

誰の声か確証がないときは断定せず、ユーザーに確認する。

### 5. 目視確認する

- 幻覚フィルタの除去結果は作業フォルダの `removed_hallucinations.diff` にある。実発言が消えていないか見る
- 固有名詞の誤変換（同音異義）を辞書と照らして直す
- 要約に文字起こしにない情報が混ざっていないか見る

## 注意

- `WHISPERX_MODEL=turbo` は辞書（hotwords）を過剰挿入するので辞書併用時は使わない
- pyannote のモデルは gated 配布のため同梱できない。各自が HF で同意してトークンを取得する
- qwen3:8b はメモリ16GB機の上限目安。30b 系は載らない
- 長い会議は自動で分割要約→統合する

## 合格基準

- 議事録Markdownが保存され、frontmatter（title/date/source/pipeline）がある
- 話者ラベルが指定した実名に置換されている
- `removed_hallucinations.diff` に実発言の削除がない
- 要約の各見出し（要約/決定事項/ToDo/未解決・次回確認/主な発言・論点）が揃っている
