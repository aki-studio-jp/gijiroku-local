# gijiroku-local — Macローカル完結の議事録自動生成

音声ファイルから「文字起こし → 話者分離 → 要約 → 保存」まで、
**外部APIに一切データを送らず** Mac上だけで完結する議事録パイプライン。Claude Code のスキルとして呼び出せます。

**Windows の方へ**：GPU なしの Windows ノートで動く PowerShell 版があります。[Windows 版の ZIP をダウンロード](https://github.com/aki-studio-jp/gijiroku-local/releases/download/windows-v0.1.0/gijiroku-local-windows.zip)して展開し、中の README.md から進めてください（中身は [`windows/`](windows/) フォルダと同じです）。

## 構成

```
音声/動画ファイル
  → whisperX（faster-whisper: 文字起こし + pyannote: 話者分離）
      ↑ glossary.txt（固有名詞辞書 hotwords）で人名・専門用語の認識を補強
  → json_to_transcript.py（話者ラベル付きテキスト化）
  → 幻覚フィルタ（無音区間にWhisperが捏造する定型句を除去）
  → 話者の実名化（SPEAKERS= で SPEAKER_00→田中 のように置換）
  → Ollama qwen3:8b（議事録要約・完全ローカルLLM）
  → $OUTPUT_DIR/YYYY-MM-DD_<名前>_議事録.md（既定: カレントディレクトリ）
```

## 導入

```bash
git clone https://github.com/aki-studio-jp/gijiroku-local.git
claude --plugin-dir gijiroku-local
```

git を使わない場合は、GitHub のページの「Code」→「Download ZIP」で取得して展開し、そのフォルダを `--plugin-dir` に指定してください。

Claude Code 内で「この録音を議事録にして」と頼むとスキルが発動します。スクリプト単体でも使えます。

動く状態かの確認は `bash skills/gijiroku-local/scripts/healthcheck.sh`（ffmpeg/whisperX/HFトークン/Ollama/ディスクを一括点検）。
macOSアップデートや brew upgrade の後に実行してください。

## 導入がむずかしいとき

環境づくり（whisperX・HuggingFace・Ollama）でつまずいた方向けに、構築代行を受け付けています。手順書つきで、動くところまで伴走します。

https://coconala.com/services/4323442

## 使い方（スクリプト直接）

```bash
S=/path/to/gijiroku-local/skills/gijiroku-local/scripts

# 基本（話者数不明）
bash $S/gijiroku.sh meeting.m4a

# 話者数がわかっている場合（min max）— 分離精度が上がる。実人数±1が目安
bash $S/gijiroku.sh meeting.m4a 2 4

# 固有名詞辞書: カレントに glossary.txt（1行1語）を置くと自動使用
#（例は scripts/glossary.example.txt。人名・社名・専門用語を書く）

# 話者を実名にする（一度実行して誰がどのSPEAKERか確認してから）
SPEAKERS="SPEAKER_00=田中,SPEAKER_01=佐藤" bash $S/gijiroku.sh meeting.m4a 2 3

# タイトル・保存先指定
TITLE="7月定例会議" OUTPUT_DIR=./minutes bash $S/gijiroku.sh meeting.m4a

# メモリの少ない機種で遅すぎる場合のみモデルを下げる（内容語の誤りは増える）
WHISPERX_MODEL=small bash $S/gijiroku.sh meeting.m4a
```

## 必要環境（検証済み構成）

| 要素 | 内容 | 確認 |
|---|---|---|
| マシン | Apple Silicon Mac（検証: M4 / 16GB） | `uname -m` → arm64 |
| ffmpeg | `brew install ffmpeg`（core版） | `ffmpeg -version` |
| 文字起こし | whisperX 3.8 系。Python 3.12 で venv を作る: `python3.12 -m venv ~/.venvs/whisperx && ~/.venvs/whisperx/bin/pip install whisperx` | `~/.venvs/whisperx/bin/whisperx --help` |
| 話者分離 | pyannote/speaker-diarization-community-1。HuggingFace でアカウント登録→モデルページで利用同意→Readトークンを `~/.config/whisperx/hf_token` に保存 | `test -s ~/.config/whisperx/hf_token` |
| 要約LLM | Ollama（cask: `brew install --cask ollama-app`）+ `ollama pull qwen3:8b`（約5GB） | `curl -s localhost:11434/api/tags` |

## ハマりどころ

- **brew formula版のollamaは壊れている** → cask の `ollama-app` を使う
- faster-whisperはCTranslate2がMetal非対応のため **Apple SiliconでもCPU実行**。
  ただし実測では**処理時間の大半は話者分離（pyannote）で、ASRモデルを小さくしても大して速くならない**
  （42分の実会議: large-v3=41分 / medium=34分 / turbo=35分）。既定は large-v3（M4/16GBで動作確認済み）
- モデル比較の実測: medium は内容語の誤りが増える（「本番」→「漫画」等）。
  **turbo は hotwords を過剰挿入する副作用**（人名を215回捏造）があり辞書併用では使用禁止
- Whisperは無音/BGM区間で「ご視聴ありがとうございました」等を捏造する（42分中6箇所の実測）
  → 幻覚フィルタで句だけ除去（行ごと消すと同じ行に結合された実発言まで消えるので注意）
- **辞書（hotwords）使用時は、固有名詞の改善に加えて、誤認識や欠落にも注意**。42分の実会議・辞書7語の単一比較（2026-12-02）では、辞書ありで人名18か所の表記が改善した一方、幻覚の定型句は辞書なしの0回に対して4回（除去前の数）、実発言の欠落は約50秒（2か所）、文字起こしの工程の時間は約8%増だった。この比較だけでは辞書との因果関係や他の録音での再現性は判断できない。固有名詞の表記改善が必要な場合に辞書を試し、決定事項・金額・期限は元の録音で確認する
- pyannoteのモデルはgated配布。**HuggingFaceアカウント登録＋利用同意＋トークン**が必須で、
  モデルを同梱して再配布はできない
- qwen3系は思考モード（`<think>`）を持つ → API呼び出しで `"think": false` を指定
- Ollamaの既定コンテキストは短い → `num_ctx: 16384` を明示。
  それでも溢れる長会議は分割要約→統合（map-reduce）で対応
- メモリ16GB機で30bモデルは載らない。**qwen3:8b（約6GB消費）が上限目安**
- 起動時に `torchcodec is not installed correctly` / `libavutil.59.dylib` の警告が出ることがある（brew の ffmpeg が新しく、torchcodec が想定する版と合わない）。whisperX は自前で音声を読むので**無視してよい**。処理は正常に進む
- 発言の切り替わりが短い会議では、話者ラベルはセグメント単位でなく**単語単位**で見る必要がある（`json_to_transcript.py` で対応済み）。発話の間に無音がほとんどない録音は分離精度が落ちる

## 実会議での検証データ（2026-06-18 / M4 Mac 16GB）

素材: 実会議の環境音・5名・42分（公開されている打合せ音声）

| 項目 | 結果 |
|---|---|
| 話者検出 | 5名指定に対し5話者を正しく検出 |
| 処理時間 | 42分音声 → 41分（ほぼ実時間。「会議後に流しておく」運用） |
| 幻覚 | 6箇所混入 → フィルタで全除去 |
| 辞書 | 5氏名すべて正表記化（ただし完全ではないため実名化・目視確認と併用） |

## 動作確認

2026-10-09: M4 Mac 16GB / Claude Code 2.1 / whisperX 3.8 (large-v3) / Ollama qwen3:8b。
`claude --plugin-dir` で読み込んだ状態で「./samples/meeting_sample.m4a を議事録にして。話者は2人」と依頼し、スキルが自動発動→話者分離→実名化→要約→Markdown保存まで完走（約2分）。6発言（話者の交代5回）を全て正しく分離。

2026-12-01: 公開版を取り直して同じ依頼を再確認。スキルが自動発動→話者分離→要約→Markdown保存まで完走（約2分半）。実名化は `SPEAKERS=` を付けたスクリプト単体の実行で確認。

同梱の `samples/meeting_sample.m4a`（macOS の音声合成で作った2話者・68秒の架空会議）で、導入後の動作確認ができます。

## 費用

金銭コスト0円（全てOSS・ローカル実行）。pyannote のモデルは各自が HuggingFace の利用条件に同意して取得してください。

## 免責

文字起こし・要約には誤りが残ります。決定事項・金額・固有名詞は必ず元音声と照合してください。本ツールの利用により生じた損害について作者は責任を負いません。

## ライセンス

MIT（LICENSE 参照）。whisperX / pyannote / Ollama / qwen3 はそれぞれのライセンスに従います。
