# gijiroku-local（Windows 版）— GPU なしの Windows ノートで動く、ローカル完結の議事録づくり

録音ファイルから「文字起こし → 話者分離 → 要約 → 保存」までを、Windows の PC の中だけで行います。録音も文字起こしも外部のサービスには送りません。WSL2（Windows 上の Linux）も、NVIDIA の GPU も要りません。

Mac 版（https://github.com/aki-studio-jp/gijiroku-local ）を PowerShell に移したものです。

## 向く人・向かない人

- **向く人**：録音を外に出せない会議の議事録を、会議のあとに流しておいて後で読む人。
- **向かない人**：会議のあと1時間以内に議事録が欲しい人。メモリが 16GB に満たない PC の人。

## かかる時間（実測）

検証機：DELL Inspiron 5515（Ryzen 7 5700U・メモリ 16GB・GPU は使わず CPU で実行）／Windows 11 Home／Windows PowerShell 5.1。2026-12-02 に測定。

| 音声 | かかった時間 |
|---|---|
| 同梱サンプル（68秒・話者2人） | 約4分20秒〜5分20秒（2回目以降） |
| 実際の会議（42.3分・話者5人） | 約1時間40分（辞書あり 100分54秒／辞書なし 99分50秒） |

- 初回だけ、モデルの取得で10分ほど余計にかかります。
- 実際の会議では、空きメモリが 0.07GB まで減りました（完走はしました）。処理中はブラウザなどほかのアプリを閉じてください。
- 42分より長い会議は試していません。

## 必要なもの

- Windows 11、メモリ 16GB 以上
- ディスクの空き：導入するものだけで約12GB（whisperX のモデル 5.3GB・Python の環境 2.1GB・要約モデル 4.9GB）。作業用の余裕も見て 20GB 以上をおすすめします
- HuggingFace のアカウント（無料。話者分離のモデルを取得するため）
- 初回のモデル取得のためのインターネット接続。取得後の処理は PC の中だけで行います

## 導入

このフォルダ（ZIP なら展開したフォルダ）を好きな場所に置き、スタートボタンを右クリック →「ターミナル」で Windows PowerShell を開いて進めます。管理者で開く必要はありません。

### 1. 必要なソフトを入れる

```powershell
winget install -e --id Python.Python.3.12 --scope user
winget install -e --id Gyan.FFmpeg
winget install -e --id Ollama.Ollama
```

入れ終わったら、**PowerShell をいったん閉じて開き直します**（開き直さないと、入れたソフトが見つかりません）。

### 2. 要約用のモデルを取得する（約5GB）

```powershell
ollama pull qwen3:8b
```

### 3. 文字起こしの環境を作る

```powershell
py -3.12 -m venv "$env:USERPROFILE\.venvs\whisperx"
& "$env:USERPROFILE\.venvs\whisperx\Scripts\python.exe" -m pip install whisperx
```

検証したときの whisperX の版は 3.8.6 です。

`python` と打つと Microsoft Store が開くことがあります。上のように `py -3.12` と、作った環境の `python.exe` を使ってください。

### 4. HuggingFace のトークンを保存する

話者分離のモデルは、利用条件に同意した人だけが取得できます。「同意した本人です」と示すための合言葉がトークンです。やることは「アカウントを作る → 同意する → トークンを作る → PC に保存する」の4つです。

**(1) アカウントを作る**

https://huggingface.co を開き、右上の「Sign Up」からメールアドレスで登録します（無料）。届いた確認メールのリンクを押すと完了です。

**(2) モデルの利用条件に同意する**

ログインした状態で https://huggingface.co/pyannote/speaker-diarization-community-1 を開きます。ページの上のほうに利用条件の枠が出るので、求められた項目を入力して同意のボタンを押します。枠が消えてモデルの説明が読めるようになれば同意済みです。

**(3) トークンを作る**

1. https://huggingface.co/settings/tokens を開き、新しいトークンを作るボタンを押します。
2. 種類は「Read」（読み取り専用）を選び、名前は何でも構いません（例：`gijiroku`）。
3. 作成すると `hf_` で始まる長い文字列が表示されます。**この画面でしか全体を見られない**ので、コピーのボタンを押し、次の (4) が終わるまで画面を閉じないでください。

**(4) PC に保存する**

1. PowerShell に次の2行を貼って Enter を押します。保存用のフォルダが作られ、メモ帳が開きます。

```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\.config\whisperx" | Out-Null
notepad "$env:USERPROFILE\.config\whisperx\hf_token"
```

2. 「ファイルが見つかりません。新しく作成しますか？」と聞かれたら「はい」を選びます。
3. 何も書かれていないメモ帳に、コピーしたトークンを貼ります（`Ctrl` + `V`）。**1行だけ**にし、前後に空白や改行を足さないでください。
4. `Ctrl` + `S` で保存して、メモ帳を閉じます。「名前を付けて保存」は使いません（ファイル名に `.txt` が付いてしまうためです）。
5. 保存できたかを確かめます。次を実行して、`Name` が `hf_token`、`Length` が 37 前後なら成功です（中身は表示されません）。

```powershell
Get-Item "$env:USERPROFILE\.config\whisperx\hf_token" | Select-Object Name, Length
```

うまくいかないときは次を確かめます。

- `Name` が `hf_token.txt` になっている：次の「5. 点検する」が直し方を表示します。
- `Length` が 0：貼り付けが保存されていません。(4) をやり直します。
- 「パスが見つかりません」と出る：(4) の2行をもう一度実行します。

トークンはパスワードと同じ扱いです。チャット・メール・スクリーンショットに載せないでください。人に見られたと思ったら、(3) のページで削除して作り直せます。

### 5. 点検する

このフォルダで PowerShell を開き（エクスプローラーでフォルダを開き、アドレス欄に `powershell` と打って Enter）、次を実行します。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\healthcheck.ps1
```

全項目が OK になれば準備完了です。NG の項目には直し方が表示されます。

`-ExecutionPolicy Bypass` は、この1回の実行だけスクリプトの実行を許可する指定です。PC の設定は変わりません。入手元を確かめたスクリプトにだけ使ってください。

### 6. サンプルで試す

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 .\samples\meeting_sample.m4a 2 2
```

初回は15分ほど、2回目以降は5分ほどで、このフォルダに `日付_meeting_sample_議事録.md` ができます。話者が2人に分かれ、要約・決定事項・ToDo が入っていれば成功です。途中の文字起こしなどは `work` フォルダに残ります。

## 使い方

```powershell
# 基本。録音ファイルの後ろの数字は、話者の最小人数と最大人数（実際の人数の前後1人が目安）
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 "C:\録音\定例 会議.m4a" 3 5

# 話者を実名にする（一度実行して、誰がどの SPEAKER かを確かめてから）
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 3 -Speakers "SPEAKER_00=田中,SPEAKER_01=佐藤"

# タイトルと保存先を指定する
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 4 -Title "12月定例会議" -OutputDir .\minutes

# 辞書を使う／使わない
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 4 -Glossary .\glossary.txt
powershell -NoProfile -ExecutionPolicy Bypass -File .\gijiroku.ps1 会議.m4a 2 4 -NoGlossary
```

- 空白や日本語を含むファイル名は `"` で囲みます。
- 処理中は PC がスリープしないようにしていますが、ノート PC のふたは閉じないでください。AC 電源につないで使います。
- 同じ日に同じ名前の録音をもう一度処理すると、前の議事録を上書きします。残したいときは `-OutputDir` で保存先を分けてください。
- 機密の会議では、OneDrive などの同期フォルダを保存先にしないでください。議事録と `work` フォルダの中身が同期されます。

## 辞書（固有名詞の一覧）は、あり・なしを見比べて使う

辞書は、人名や社名を1行に1語ずつ書いたテキストファイルです（例：`glossary.example.txt`）。実行するフォルダに `glossary.txt` という名前で置くと自動で使われます。

実際の会議（42.3分）で比べた結果です。

- **良くなった点**：人名が18か所で正しい表記になりました。
- **悪くなった点**：実際には無い「ご視聴ありがとうございました」が4回入り、うち2回は議事録に残りました。実際の発言も約50秒ぶん抜けました。
- **残った理由**：定型句が話者の境界で2行に分かれると、今の Windows 版では取り除けません（Mac 版は対応済み。Windows 版は次の版で対応する予定です）。

おすすめの使い方は次のとおりです。

1. まず `-NoGlossary` で作る。
2. 名前の誤りが気になるときだけ、人名に絞った辞書で作り直し、2つを見比べる。
3. どちらの場合も、決定事項・金額・期限・氏名は元の録音と照らし合わせる。

## つまずいたときは

| 症状 | 対処 |
|---|---|
| `python` と打つと Microsoft Store が開く | `py -3.12` か、`%USERPROFILE%\.venvs\whisperx\Scripts\python.exe` を使います |
| 入れたはずの `ffmpeg` や `ollama` が見つからない | PowerShell を閉じて開き直します |
| ffmpeg を入れ直しても点検が NG のまま | `Get-Command ffmpeg -All` を実行します。先頭に出るものが使われます。古いものや壊れたものが先にあるなら、そちらを消します |
| 開始直後に `torchcodec is not installed correctly`・`Could not load libtorchcodec` と、20行ほどの英語が表示される | エラーに見えますが、無視して構いません。そのまま待てば処理は進みます |
| `No --hf_token provided` と表示される | 無視して構いません。トークンは別の方法で渡しています |
| HuggingFace の「シンボリックリンク」「hf_xet」の警告 | 無視して構いません |
| 英語で `UserWarning: ...`（`gradient_checkpointing`、`std(): degrees of freedom` など）と表示される | 無視して構いません。最後に緑色で「完了」と出れば成功です |
| 「このシステムではスクリプトの実行が無効」と出る | 上の例のとおり `-ExecutionPolicy Bypass -File` を付けて実行します |
| それでもブロックされる | ダウンロードした ZIP を右クリック →「プロパティ」→「ブロックの解除」にチェックを入れて OK を押し、展開し直します（入手元を確かめた ZIP にだけ行ってください） |
| 話者分離のところで認証エラーになる | モデルのページで利用条件に同意したか、トークンが Read 権限か、ファイル名が `hf_token`（拡張子なし）かを確かめます |
| 途中で止まる・極端に遅い | ほかのアプリを閉じます。メモリが足りないと、ディスクで代用するため遅くなります |
| 文字化けする | `gijiroku.ps1` をメモ帳などで保存し直していないか確かめます。保存し直すと文字コードが変わり、壊れることがあります |

## 確かめていないこと

- 42分より長い会議、メモリ 16GB 未満の PC
- PowerShell 7（確かめたのは Windows PowerShell 5.1 です）
- ffmpeg がまったく入っていない PC（新しく入れた ffmpeg を優先させた状態では完走しました）
- Claude Code のスキルとして「議事録にして」と頼む使い方（確かめたのは、上のようにスクリプトを直接実行する使い方です）
- NVIDIA の GPU を使った高速化

## 同梱しているもの

| ファイル | 内容 |
|---|---|
| `gijiroku.ps1` | 議事録づくりの本体 |
| `healthcheck.ps1` | 動く状態かの点検 |
| `json_to_transcript.py`・`summarize_local.py` | 話者ごとの文字起こしと要約 |
| `glossary.example.txt` | 辞書の書き方の例 |
| `samples/meeting_sample.m4a` | 動作確認用の架空の会議（音声合成・68秒・話者2人） |

## 免責

文字起こしと要約には誤りが残ります。実測でも、原文に無い期限が要約に入った例がありました。決定事項・金額・期限・固有名詞は、必ず元の録音と照らし合わせてください。本ツールの利用により生じた損害について、作者は責任を負いません。

## ライセンス

MIT（LICENSE 参照）。whisperX・pyannote・Ollama・qwen3・FFmpeg は、それぞれのライセンスに従います。pyannote のモデルは、各自が HuggingFace の利用条件に同意して取得してください。
