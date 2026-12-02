<#
gijiroku.ps1 — Windows ネイティブ版 議事録生成パイプライン（gijiroku.sh の PowerShell 版）
  音声 → whisperX(文字起こし+話者分離) → 幻覚フィルタ → 実名化 → Ollama qwen3:8b(要約) → 議事録Markdown保存

使い方（PowerShell から。Windows PowerShell 5.1 で検証）:
  powershell -ExecutionPolicy Bypass -File .\gijiroku.ps1 <音声/動画ファイル> [min_speakers] [max_speakers]
  例) powershell -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 4
      powershell -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 3 -Speakers "SPEAKER_00=田中,SPEAKER_01=佐藤"
      powershell -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 4 -Title "7月定例会議" -OutputDir .\minutes
  ※話者数が分かるときは必ず指定する（自動推定は少数発言者を取りこぼしやすい。実人数±1が目安）
  ※-ExecutionPolicy Bypass はこの1回の実行だけスクリプト実行を許可する指定（設定は変わらない）

オプション（gijiroku.sh と同じ名前の環境変数でも指定できる。引数が優先）:
  -Model     / WHISPERX_MODEL  既定 large-v3。メモリ不足時のみ small（turbo は辞書併用で使用禁止）
  -Title     / TITLE           議事録タイトル（既定: ファイル名）
  -Glossary  / GLOSSARY_FILE   固有名詞辞書（1行1語、UTF-8）。指定したファイルが無ければエラーで止まる。
                               未指定なら .\glossary.txt → %USERPROFILE%\.config\whisperx\glossary.txt の順に自動使用
  -NoGlossary                  辞書を使わない（自動使用もしない。-Glossary より優先）
  -Speakers  / SPEAKERS        話者の実名対応 "SPEAKER_00=田中,SPEAKER_01=佐藤"
  -OutputDir / OUTPUT_DIR      保存先（既定: カレントフォルダ）。作業ファイルは <OutputDir>\work\ 配下
  HF_TOKEN（環境変数）          未設定なら %USERPROFILE%\.config\whisperx\hf_token を読む（画面には出さない）
  GIJIROKU_SCRIPTS（環境変数）   json_to_transcript.py / summarize_local.py のあるフォルダ。未設定なら
                               このファイルと同じフォルダ → .\gijiroku-local\skills\gijiroku-local\scripts の順に探す

Windows 版での対策（2026-12-02 Ryzen 7 5700U / Windows 11 で検証）:
  - このファイルは UTF-8（BOM 付き）で保存する。Windows PowerShell 5.1 は BOM なしを cp932 として読み、日本語が壊れる
  - Python は常に UTF-8 モード（PYTHONUTF8=1 と -X utf8）で動かし、出力はバイト列のままファイルへ保存する。
    PowerShell の「>」は使わない（5.1 では UTF-16 で保存され、要約スクリプトが UnicodeDecodeError で止まる）
  - HF トークンはコマンドラインに載せず、環境変数で whisperX に渡す（"No --hf_token provided" の警告は無害）
  - 「torchcodec is not installed correctly」の警告は無害（whisperX が ffmpeg で音声を読むため）
  - whisperX の前と要約の後に Ollama のモデルをメモリから外し、whisperX と qwen3:8b が同時にメモリを使わないようにする
  - CPU 実行のため 42分の会議で 1.5〜2時間かかる見込み。処理中は PC のスリープを抑止する
    （ふたを閉じるとスリープする設定なら閉じないこと）。ブラウザ等を閉じると安定する
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true, Position = 0)][string]$Audio,
  [Parameter(Position = 1)][string]$MinSpeakers = '',
  [Parameter(Position = 2)][string]$MaxSpeakers = '',
  [string]$Model = $(if ($env:WHISPERX_MODEL) { $env:WHISPERX_MODEL } else { 'large-v3' }),
  [string]$Title = $env:TITLE,
  [string]$Glossary = $env:GLOSSARY_FILE,
  [switch]$NoGlossary,
  [string]$Speakers = $env:SPEAKERS,
  [string]$OutputDir = $(if ($env:OUTPUT_DIR) { $env:OUTPUT_DIR } else { (Get-Location).Path })
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Venv = Join-Path $env:USERPROFILE '.venvs\whisperx'
$Py = Join-Path $Venv 'Scripts\python.exe'
$OllamaUrl = 'http://localhost:11434'
$OllamaModel = 'qwen3:8b'   # summarize_local.py の MODEL と合わせる

# 文字化け対策: 子プロセスの Python をすべて UTF-8 モードにする
$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'
$env:HF_HUB_DISABLE_SYMLINKS_WARNING = '1'

function Stop-WithError([string]$Message) {
  Write-Host "ERROR: $Message" -ForegroundColor Red
  exit 1
}

function Format-Elapsed([TimeSpan]$Span) {
  '{0}分{1:00}秒' -f [int][math]::Floor($Span.TotalMinutes), $Span.Seconds
}

# Windows のコマンドライン規則に沿って1つの引数を引用符で囲む（Start-Process は自動で囲まないため）
function ConvertTo-QuotedArg([string]$Arg) {
  if ($Arg -eq '') { return '""' }
  if ($Arg -notmatch '[\s"]') { return $Arg }
  $s = [regex]::Replace($Arg, '(\\*)"', [System.Text.RegularExpressions.MatchEvaluator] { param($m) ($m.Groups[1].Value * 2) + '\"' })
  $s = [regex]::Replace($s, '(\\+)$', [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value * 2 })
  return '"' + $s + '"'
}

# Python を実行する。PowerShell のパイプを通さないので、文字コードの変換も
# 標準エラー出力のエラー扱い（NativeCommandError）も起きない。
# -OutFile を指定すると標準出力をバイト列のまま（UTF-8 で）保存する。
function Invoke-Python([string[]]$PyArgs, [string]$OutFile = '') {
  $argLine = (@('-X', 'utf8') + $PyArgs | ForEach-Object { ConvertTo-QuotedArg $_ }) -join ' '
  $sp = @{ FilePath = $Py; ArgumentList = $argLine; NoNewWindow = $true; PassThru = $true }
  if ($OutFile) { $sp.RedirectStandardOutput = $OutFile }
  $p = Start-Process @sp
  $null = $p.Handle   # 終了コードを確実に取るため
  $p.WaitForExit()
  return $p.ExitCode
}

function Test-Ollama {
  try { $null = Invoke-RestMethod -UseBasicParsing -Uri "$OllamaUrl/api/version" -TimeoutSec 3; return $true } catch { return $false }
}

# Ollama のモデルが読み込まれていればメモリから外す（約8GB を空ける）
function Clear-OllamaModel {
  try {
    $ps = Invoke-RestMethod -UseBasicParsing -Uri "$OllamaUrl/api/ps" -TimeoutSec 5
    $loaded = @($ps.models | Where-Object { $_.name -eq $OllamaModel -or $_.model -eq $OllamaModel })
    if ($loaded.Count -gt 0) {
      $body = @{ model = $OllamaModel; keep_alive = 0 } | ConvertTo-Json
      $null = Invoke-RestMethod -UseBasicParsing -Uri "$OllamaUrl/api/generate" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 120
      Write-Host "  $OllamaModel をメモリから外しました"
    }
  } catch {
    Write-Warning "Ollama のモデルを外せませんでした: $($_.Exception.Message)"
  }
}

# ---------- 事前確認 ----------
if (-not (Test-Path -LiteralPath $Audio -PathType Leaf)) { Stop-WithError "音声/動画ファイルが見つかりません: $Audio" }
$AudioPath = (Resolve-Path -LiteralPath $Audio).Path
foreach ($n in @($MinSpeakers, $MaxSpeakers)) {
  if ($n -and $n -notmatch '^\d+$') { Stop-WithError "話者数は数字で指定してください: $n" }
}
# 辞書: -NoGlossary なら使わない。指定された辞書ファイルが無ければ、重い処理の前に止める
if ($NoGlossary) { $Glossary = '' }
elseif ($Glossary -and -not (Test-Path -LiteralPath $Glossary -PathType Leaf)) {
  Stop-WithError "辞書ファイルが見つかりません: $Glossary（辞書なしで実行するなら -NoGlossary を付けてください）"
}
if (-not (Test-Path -LiteralPath $Py)) { Stop-WithError "whisperX の venv がありません: $Venv（healthcheck.ps1 で確認してください）" }
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { Stop-WithError 'ffmpeg が見つかりません（healthcheck.ps1 で確認してください）' }

$ScriptsDir = $null
$cands = @($env:GIJIROKU_SCRIPTS, $PSScriptRoot, (Join-Path $PSScriptRoot 'gijiroku-local\skills\gijiroku-local\scripts'))
foreach ($c in $cands) {
  if ($c -and (Test-Path -LiteralPath (Join-Path $c 'json_to_transcript.py')) -and (Test-Path -LiteralPath (Join-Path $c 'summarize_local.py'))) { $ScriptsDir = $c; break }
}
if (-not $ScriptsDir) { Stop-WithError 'json_to_transcript.py / summarize_local.py が見つかりません（GIJIROKU_SCRIPTS でフォルダを指定できます）' }

# Ollama 起動確認（止まっていれば1回だけ起動を試みる）
if (-not (Test-Ollama)) {
  $app = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama app.exe'
  if (Test-Path -LiteralPath $app) {
    Write-Host 'Ollama を起動しています...'
    Start-Process -FilePath $app
    for ($i = 0; $i -lt 30 -and -not (Test-Ollama); $i++) { Start-Sleep -Seconds 1 }
  }
  if (-not (Test-Ollama)) { Stop-WithError 'Ollama が起動していません。スタートメニューから Ollama を起動してください。' }
}

# HF トークン（pyannote の gated モデル用）。中身は表示しない
if (-not $env:HF_TOKEN) {
  $tokenFile = Join-Path $env:USERPROFILE '.config\whisperx\hf_token'
  if (-not (Test-Path -LiteralPath $tokenFile)) { Stop-WithError "HF トークンがありません: $tokenFile（healthcheck.ps1 で確認してください）" }
  $env:HF_TOKEN = ([IO.File]::ReadAllText($tokenFile)).Trim([char]0xFEFF, ' ', "`t", "`r", "`n")
}

$BaseName = [IO.Path]::GetFileNameWithoutExtension($AudioPath)
if (-not $Title) { $Title = $BaseName }
$Date = Get-Date -Format 'yyyy-MM-dd'
$null = New-Item -ItemType Directory -Force -Path $OutputDir
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path
$Work = Join-Path $OutputDir "work\${Date}_$BaseName"
$null = New-Item -ItemType Directory -Force -Path $Work

# メモリと電源の注意（止めはしない）
try {
  $availGB = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableBytes / 1GB
  if ($availGB -lt 8) { Write-Host ('注意: 空きメモリ {0:N1}GB。ブラウザ等を閉じると安定します（whisperX は最大7GB超を使います）' -f $availGB) -ForegroundColor Yellow }
  $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($bat -and $bat.BatteryStatus -eq 1) { Write-Host '注意: バッテリー駆動中です。AC 電源につなぐと速く安定します' -ForegroundColor Yellow }
} catch {}

# 処理中のスリープ抑止（このプロセスが終われば自動で元に戻る）
$Power = $null
try {
  if (-not ('Gijiroku.PowerState' -as [type])) {
    Add-Type -Namespace 'Gijiroku' -Name 'PowerState' -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'
  }
  $Power = [Gijiroku.PowerState]
  [void]$Power::SetThreadExecutionState([uint32]2147483649)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
} catch { $Power = $null }

$Total = [Diagnostics.Stopwatch]::StartNew()
try {
  # ---------- [1/3] 文字起こし＋話者分離 ----------
  $wxArgs = @('-m', 'whisperx', $AudioPath,
    '--model', $Model, '--language', 'ja', '--device', 'cpu', '--compute_type', 'int8', '--diarize')
  if ($MinSpeakers) { $wxArgs += @('--min_speakers', $MinSpeakers) }
  if ($MaxSpeakers) { $wxArgs += @('--max_speakers', $MaxSpeakers) }

  # 固有名詞辞書（hotwords）: 指定ファイル → カレント → %USERPROFILE%\.config の順（-NoGlossary なら使わない）
  if ($NoGlossary) {
    Write-Host '辞書: 使いません（-NoGlossary）'
  } elseif (-not $Glossary) {
    foreach ($c in @((Join-Path (Get-Location).Path 'glossary.txt'), (Join-Path $env:USERPROFILE '.config\whisperx\glossary.txt'))) {
      if (Test-Path -LiteralPath $c) { $Glossary = $c; break }
    }
  }
  if ($Glossary -and (Test-Path -LiteralPath $Glossary)) {
    $words = [IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Glossary).Path, $Utf8NoBom) |
      ForEach-Object { $_.Trim([char]0xFEFF).Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
    $hot = ($words -join ',')
    if ($hot) {
      $wxArgs += @('--hotwords', $hot)
      Write-Host "辞書使用: $Glossary"
    }
  }
  $wxArgs += @('--output_dir', $Work, '--output_format', 'all', '--print_progress', 'True')

  Write-Host "=== [1/3] 文字起こし＋話者分離 (whisperX $Model) ===" -ForegroundColor Cyan
  Clear-OllamaModel
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $WxStart = Get-Date
  $code = Invoke-Python $wxArgs
  if ($code -ne 0) { Stop-WithError "whisperX が失敗しました（終了コード $code）" }
  Write-Host "  所要 $(Format-Elapsed $sw.Elapsed)"

  # 今回の実行で書かれた JSON だけを使う（別名の JSON や前回の残りは使わない）
  $Json = Join-Path $Work "$BaseName.json"
  if (-not (Test-Path -LiteralPath $Json -PathType Leaf)) { Stop-WithError "whisperX の JSON 出力が見つかりません: $Json" }
  if ((Get-Item -LiteralPath $Json).LastWriteTime -lt $WxStart) { Stop-WithError "whisperX の JSON が今回の実行で更新されていません（前回の残り）: $Json" }

  # ---------- [2/3] 話者ラベル付きテキスト ----------
  Write-Host '=== [2/3] 話者ラベル付きテキスト生成 ===' -ForegroundColor Cyan
  $RawTxt = Join-Path $Work 'transcript_raw.txt'
  $Txt = Join-Path $Work 'transcript.txt'
  $code = Invoke-Python @((Join-Path $ScriptsDir 'json_to_transcript.py'), $Json) -OutFile $RawTxt
  if ($code -ne 0) { Stop-WithError "json_to_transcript.py が失敗しました（終了コード $code）" }

  # 幻覚フィルタ: Whisper が無音/BGM 区間で捏造する定型句を「句だけ」除去する。
  # 行ごと消すと同じ行に結合された実発言まで失うため、句を消した後に空になった行のみ削除。
  $find = '(ご視聴|ご清聴)ありがとうございました|チャンネル登録(と高評価)?(よろしく)?お願いします'
  $raw = [IO.File]::ReadAllLines($RawTxt, $Utf8NoBom)
  $hallucinationCount = 0
  $clean = New-Object System.Collections.Generic.List[string]
  $diff = New-Object System.Collections.Generic.List[string]
  foreach ($line in $raw) {
    $hallucinationCount += [regex]::Matches($line, $find).Count
    $fixed = [regex]::Replace($line, "($find)[。!！]*", '')
    if ($fixed -ne $line) {
      $diff.Add("< $line")
      $diff.Add($(if ($fixed -match '^\[[0-9:]+\] \[[^\]]+\]\s*$') { '> （行ごと削除）' } else { "> $fixed" }))
    }
    if ($fixed -notmatch '^\[[0-9:]+\] \[[^\]]+\]\s*$') { $clean.Add($fixed) }
  }
  [IO.File]::WriteAllLines($Txt, [string[]]$clean, $Utf8NoBom)
  $DiffFile = Join-Path $Work 'removed_hallucinations.diff'
  if ($hallucinationCount -gt 0) {
    [IO.File]::WriteAllLines($DiffFile, [string[]]$diff, $Utf8NoBom)
    Write-Host "幻覚定型句を${hallucinationCount}箇所除去（差分: $DiffFile、原文: transcript_raw.txt）"
  } elseif (Test-Path -LiteralPath $DiffFile) {
    Remove-Item -LiteralPath $DiffFile   # 今回は0件なので、前回の差分を残さない
  }

  # 話者の実名化（-Speakers "SPEAKER_00=田中,SPEAKER_01=佐藤"）
  if ($Speakers) {
    $pairs = @{}
    foreach ($p in ($Speakers -split ',')) {
      $kv = $p -split '=', 2
      if ($kv.Count -eq 2 -and $kv[0].Trim()) { $pairs[$kv[0].Trim()] = $kv[1].Trim() }
    }
    $text = [IO.File]::ReadAllText($Txt, $Utf8NoBom)
    foreach ($k in ($pairs.Keys | Sort-Object { $_.Length } -Descending)) { $text = $text.Replace($k, $pairs[$k]) }
    [IO.File]::WriteAllText($Txt, $text, $Utf8NoBom)
    Write-Host "話者を実名化: $Speakers"
  }

  # ---------- [3/3] 要約 ----------
  Write-Host "=== [3/3] ローカルLLMで要約 ($OllamaModel) ===" -ForegroundColor Cyan
  $Summary = Join-Path $Work 'summary.md'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $code = Invoke-Python @((Join-Path $ScriptsDir 'summarize_local.py'), $Txt, $Title) -OutFile $Summary
  if ($code -ne 0) {
    Clear-OllamaModel   # 失敗したときもモデルをメモリから外す
    Stop-WithError "summarize_local.py が失敗しました（終了コード $code）"
  }
  Write-Host "  所要 $(Format-Elapsed $sw.Elapsed)"
  Clear-OllamaModel

  # ---------- 議事録 Markdown 保存 ----------
  $Out = Join-Path $OutputDir "${Date}_${BaseName}_議事録.md"
  $md = New-Object System.Collections.Generic.List[string]
  $md.AddRange([string[]]@('---', "title: $Title", "date: $Date", 'type: 議事録',
      "source: $([IO.Path]::GetFileName($AudioPath))", "pipeline: whisperX($Model) + $OllamaModel (完全ローカル)", '---', '',
      "# $Title", ''))
  $md.AddRange([IO.File]::ReadAllLines($Summary, $Utf8NoBom))
  $md.AddRange([string[]]@('', '## 全文文字起こし', '', '```'))
  $md.AddRange([IO.File]::ReadAllLines($Txt, $Utf8NoBom))
  $md.Add('```')
  [IO.File]::WriteAllLines($Out, [string[]]$md, $Utf8NoBom)

  Write-Host "完了: $Out（合計 $(Format-Elapsed $Total.Elapsed)）" -ForegroundColor Green
}
finally {
  if ($Power) { [void]$Power::SetThreadExecutionState([uint32]2147483648) }   # ES_CONTINUOUS（スリープ抑止を解除）
}
