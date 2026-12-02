<#
healthcheck.ps1 — 環境健全性チェック（healthcheck.sh の Windows 版）。議事録生成が動く状態かを一括確認する
使い方: powershell -ExecutionPolicy Bypass -File .\healthcheck.ps1
Windows Update や Python / Ollama の更新の後、動作がおかしい時に最初に実行する
※このファイルは UTF-8（BOM 付き）で保存する（Windows PowerShell 5.1 が日本語を正しく読むため）
※HF トークンの中身は表示しない（有無と形式だけを確かめる）
#>
$ErrorActionPreference = 'Continue'
$script:PassCount = 0; $script:FailCount = 0; $script:WarnCount = 0

function Write-Ok([string]$Message) { Write-Host "  [OK] $Message" -ForegroundColor Green; $script:PassCount++ }
function Write-Ng([string]$Message, [string]$Fix) {
  Write-Host "  [NG] $Message" -ForegroundColor Red
  Write-Host "       → 対処: $Fix"
  $script:FailCount++
}
function Write-Caution([string]$Message, [string]$Tip) {
  Write-Host "  [注意] $Message" -ForegroundColor Yellow
  if ($Tip) { Write-Host "       → $Tip" }
  $script:WarnCount++
}

$Venv = Join-Path $env:USERPROFILE '.venvs\whisperx'
$Py = Join-Path $Venv 'Scripts\python.exe'
$OllamaUrl = 'http://localhost:11434'

Write-Host '=== gijiroku-local（Windows）健全性チェック ==='

# 1. ffmpeg（whisperX が音声の読み込みに使う）。見つかるだけでなく、実際に動く（終了コード 0）ことを確かめる
$ff = Get-Command ffmpeg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $ff) {
  Write-Ng 'ffmpeg が見つかりません' 'winget install -e --id Gyan.FFmpeg を実行し、PowerShell を開き直してください'
} else {
  $ffOut = @(); $ffCode = $null
  try { $ffOut = @(& $ff.Source -hide_banner -version 2>$null); $ffCode = $LASTEXITCODE } catch { $ffCode = $null }
  if ($ffCode -eq 0 -and $ffOut.Count -gt 0) {
    Write-Ok "ffmpeg 動作OK ($((($ffOut[0] -split ' ')[2])))"
  } else {
    Write-Ng "ffmpeg は見つかりましたが正常に動きません（$($ff.Source)、終了コード $ffCode）" 'winget install -e --id Gyan.FFmpeg を実行し、PowerShell を開き直してください'
  }
}

# 2. whisperX venv（読み込みに30秒ほどかかる）
if (Test-Path -LiteralPath $Py) {
  Write-Host '  ...whisperX の読み込みを確認中（30秒ほどかかります）'
  $outFile = [IO.Path]::GetTempFileName(); $errFile = [IO.Path]::GetTempFileName()
  $code = "import sys, importlib.metadata as m, whisperx; print(sys.version.split()[0], m.version('whisperx'))"
  $p = Start-Process -FilePath $Py -ArgumentList @('-X', 'utf8', '-c', "`"$code`"") -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru
  $null = $p.Handle; $p.WaitForExit()
  $info = (Get-Content -LiteralPath $outFile -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 1)
  if ($p.ExitCode -eq 0 -and $info) {
    $pyVer, $wxVer = $info -split ' '
    Write-Ok "whisperX venv 動作OK (Python $pyVer / whisperX $wxVer)"
  } else {
    $last = (Get-Content -LiteralPath $errFile -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Error' } | Select-Object -Last 1)
    Write-Ng "whisperX が壊れています $last" "py -3.12 -m venv `"$Venv`" で作り直し、& `"$Venv\Scripts\python.exe`" -m pip install whisperx を実行してください"
  }
  Remove-Item -LiteralPath $outFile, $errFile -ErrorAction SilentlyContinue
} else {
  Write-Ng "whisperX の venv がありません ($Venv)" "winget install -e --id Python.Python.3.12 --scope user の後、py -3.12 -m venv `"$Venv`" と & `"$Venv\Scripts\python.exe`" -m pip install whisperx を実行してください"
}

# 3. 議事録スクリプト本体（json_to_transcript.py / summarize_local.py）
$scriptsDir = $null
foreach ($c in @($env:GIJIROKU_SCRIPTS, $PSScriptRoot, (Join-Path $PSScriptRoot 'gijiroku-local\skills\gijiroku-local\scripts'))) {
  if ($c -and (Test-Path -LiteralPath (Join-Path $c 'json_to_transcript.py')) -and (Test-Path -LiteralPath (Join-Path $c 'summarize_local.py'))) { $scriptsDir = $c; break }
}
if ($scriptsDir) {
  Write-Ok "スクリプト本体あり ($scriptsDir)"
} else {
  Write-Ng 'json_to_transcript.py / summarize_local.py が見つかりません' 'ZIP をすべて展開し、2つの .py がこのファイルと同じフォルダにあるか確かめてください（環境変数 GIJIROKU_SCRIPTS でフォルダを指定することもできます）'
}

# 4. HuggingFace トークン（中身は表示しない）
$tokenFile = Join-Path $env:USERPROFILE '.config\whisperx\hf_token'
if (Test-Path -LiteralPath $tokenFile) {
  $t = ([IO.File]::ReadAllText($tokenFile)).Trim([char]0xFEFF, ' ', "`t", "`r", "`n")
  if (-not $t) {
    Write-Ng 'HF トークンのファイルが空です' "notepad `"$tokenFile`" で開き、Read トークンを貼り付けて保存してください"
  } elseif (-not $t.StartsWith('hf_') -or $t -match '\s') {
    Write-Ng 'HF トークンの形式が正しくないようです（hf_ で始まる1行の文字列のはず）' "notepad `"$tokenFile`" で開き、トークンだけを1行で貼り直してください"
  } else {
    Write-Ok 'HF トークン 設定済み'
  }
} elseif (Test-Path -LiteralPath "$tokenFile.txt") {
  Write-Ng 'HF トークンのファイル名が hf_token.txt になっています' "Rename-Item `"$tokenFile.txt`" hf_token を実行してください"
} else {
  Write-Ng 'HF トークンがありません' "HuggingFace で pyannote/speaker-diarization-community-1 に同意し、Read トークンを `"$tokenFile`" に保存してください"
}

# 5. Ollama（要約用ローカルLLM）
try {
  $null = Invoke-RestMethod -UseBasicParsing -Uri "$OllamaUrl/api/version" -TimeoutSec 3
  $tags = Invoke-RestMethod -UseBasicParsing -Uri "$OllamaUrl/api/tags" -TimeoutSec 5
  if (@($tags.models | Where-Object { $_.name -eq 'qwen3:8b' }).Count -gt 0) {
    Write-Ok 'Ollama 起動中・qwen3:8b あり'
  } else {
    Write-Ng 'Ollama は起動中ですが qwen3:8b がありません' 'ollama pull qwen3:8b を実行してください'
  }
} catch {
  Write-Ng 'Ollama が起動していません' 'スタートメニューから Ollama を起動してください（未導入なら winget install -e --id Ollama.Ollama）'
}

# 6. ディスク空き（モデルキャッシュ＋作業領域）
$drive = (Split-Path -Qualifier $env:USERPROFILE)
$freeGB = [math]::Floor((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$drive'").FreeSpace / 1GB)
if ($freeGB -ge 10) { Write-Ok "ディスク空き ${freeGB}GB ($drive)" }
else { Write-Ng "ディスク空きが ${freeGB}GB しかありません ($drive)" '10GB 以上空けてください（モデルキャッシュに必要）' }

# 7. メモリ（Windows 版で追加。whisperX は最大7GB超、qwen3:8b は約8GB を交互に使う）
$totalGB = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB
$availGB = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableBytes / 1GB
if ($totalGB -lt 15) { Write-Caution ('搭載メモリ {0:N1}GB。16GB 未満では動かない可能性があります' -f $totalGB) '-Model small で試してください' }
if ($availGB -lt 8) { Write-Caution ('いまの空きメモリ {0:N1}GB' -f $availGB) '実行前にブラウザ等を閉じると安定します' }
else { Write-Ok ('空きメモリ {0:N1}GB / 搭載 {1:N1}GB' -f $availGB, $totalGB) }

# 8. 電源（Windows 版で追加。CPU 実行のため 42分の会議で 1.5〜2時間かかる）
$bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
if ($bat -and $bat.BatteryStatus -eq 1) { Write-Caution 'バッテリー駆動中です' 'AC 電源につないでから実行してください' }

Write-Host ''
if ($script:FailCount -eq 0) {
  $msg = "すべて正常です（$($script:PassCount)項目）。gijiroku.ps1 を実行できます。"
  if ($script:WarnCount -gt 0) { $msg += "（注意 $($script:WarnCount)件）" }
  Write-Host $msg -ForegroundColor Green
  exit 0
} else {
  Write-Host "$($script:FailCount)件の問題があります。上の対処を実施後、再度このチェックを実行してください。" -ForegroundColor Red
  exit 1
}
