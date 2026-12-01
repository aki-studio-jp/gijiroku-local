#!/usr/bin/env bash
# 環境健全性チェック — 議事録生成が動く状態かを一括確認する
# 使い方: bash healthcheck.sh
# macOSのアップデートや brew upgrade の後、動作がおかしい時に最初に実行する
set -uo pipefail

PASS=0; FAIL=0
ok()   { echo "  ✅ $1"; PASS=$((PASS+1)); }
ng()   { echo "  ❌ $1"; echo "     → 対処: $2"; FAIL=$((FAIL+1)); }

echo "=== gijiroku_local 健全性チェック ==="

# 1. ffmpeg（brew upgrade で依存が壊れることがある）
if ffmpeg -version >/dev/null 2>&1; then
  ok "ffmpeg 動作OK ($(ffmpeg -version 2>/dev/null | head -1 | awk '{print $3}'))"
else
  ng "ffmpeg が動きません" "brew reinstall ffmpeg を実行してください"
fi

# 2. whisperX venv
VENV="$HOME/.venvs/whisperx"
if [[ -x "$VENV/bin/whisperx" ]] && "$VENV/bin/python" -c "import whisperx" 2>/dev/null; then
  ok "whisperX venv 動作OK"
else
  ng "whisperX が壊れています" "README.md の「必要環境」に従って venv を作り直してください"
fi

# 3. HuggingFaceトークン
if [[ -s "$HOME/.config/whisperx/hf_token" ]]; then
  ok "HFトークン 設定済み"
else
  ng "HFトークンがありません" "README.md の「必要環境」に従い HuggingFace トークンを保存してください"
fi

# 4. Ollama（要約用ローカルLLM）
if curl -s http://localhost:11434/api/version >/dev/null 2>&1; then
  if curl -s http://localhost:11434/api/tags | grep -q "qwen3:8b"; then
    ok "Ollama 起動中・qwen3:8b あり"
  else
    ng "Ollamaは起動中ですが qwen3:8b がありません" "ollama pull qwen3:8b を実行してください"
  fi
else
  ng "Ollamaが起動していません" "Ollama.app を起動してください"
fi

# 5. ディスク空き（モデルキャッシュ＋作業領域）
FREE_GB=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [[ "${FREE_GB:-0}" -ge 10 ]]; then
  ok "ディスク空き ${FREE_GB}GB"
else
  ng "ディスク空きが${FREE_GB:-?}GBしかありません" "10GB以上空けてください（モデルキャッシュに必要）"
fi

echo
if [[ $FAIL -eq 0 ]]; then
  echo "🎉 すべて正常です（${PASS}項目）。gijiroku.sh を実行できます。"
else
  echo "⚠️  ${FAIL}件の問題があります。上の対処を実施後、再度このチェックを実行してください。"
  exit 1
fi
