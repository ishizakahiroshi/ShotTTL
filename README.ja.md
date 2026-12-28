# ShotTTL

[English README](README.md)

スクリーンショットに寿命をつける。

<p align="center">
  <img src="assets/ShotTTL.png" alt="ShotTTL" width="720">
</p>

ShotTTL は、スクリーンショットフォルダが散らかり続けるのを防ぐ小さなツールです。残したい期間を指定してスクリプトを実行すると、古いスクリーンショットをゴミ箱へ移動します。

スクリーンショットを撮るツールではありません。Snipping Tool、macOS標準スクリーンショット、GNOME Screenshot、Flameshot など、今使っている撮影ツールはそのまま使えます。

<p align="center">
  <img src="assets/how-it-works.png" alt="ShotTTL の仕組み: 散らかったスクショフォルダから最近のものだけ残し、古いものはゴミ箱へ" width="860">
</p>

## 使うとどうなるか

いつも通りスクリーンショットを撮ります。

```text
Pictures/Screenshots/
  09-12-error.png
  09-18-before-fix.png
  10-03-after-fix.png
  last-week-random.png
```

まずは dry-run で確認します。

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h --dry-run
```

消える候補だけが表示されます。

```text
Would remove: ~/Pictures/Screenshots/last-week-random.png
ShotTTL dry-run completed.
Candidates: 1
Would free: 2.4 MB
No files were deleted.
```

問題なさそうなら `--dry-run` を外します。

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

デフォルトでは古いスクリーンショットがゴミ箱へ移動され、最近のスクリーンショットはそのまま残ります。

```mermaid
flowchart LR
    A[いつも通り撮る] --> B[ShotTTLを実行]
    B --> C{TTLより古い?}
    C -->|いいえ| D[残す]
    C -->|はい| E[ゴミ箱へ]
```

## クイックスタート

インストーラーなし。常駐アプリなし。アカウント作成なし。スクリプトを実行するだけです。

### Windows

まずは安全に確認します。

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60 -DryRun
```

「このシステムではスクリプトの実行が無効になっている」と表示された場合（Windows の初期設定です）は、次のように起動します。設定が変わるのは、この 1 回の実行だけです。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\shotttl.ps1 -RetentionMinutes 60 -DryRun
```

実際に整理します。デフォルトはゴミ箱への移動です。

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60
```

### macOS / Linux

まずは安全に確認します。

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h --dry-run
```

実際に整理します。デフォルトはゴミ箱への移動です。

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

## AI エージェントで自動セットアップ

AI コーディングエージェント（Claude Code / Codex / Cursor など）を使っているなら、セットアップを丸ごと任せられます。このリポジトリをクローンし、**ShotTTL フォルダの中で**エージェントを起動して、以下のプロンプトを貼り付けてください。OS を自動判定し、まず安全な dry-run を実行してから定期実行を設定します。

```text
このリポジトリの ShotTTL を使って、スクリーンショットフォルダを自動で整理する設定をして。

1. 私の OS（Windows / macOS / Linux）を判定する。
2. スクリーンショットフォルダを特定する。不明なら先に私に確認する。
3. まず保持期間 24h で dry-run を実行し、消える候補を見せる。
4. 私が確認したら、1時間ごとに Trash モード（明示的に指示しない限り完全削除はしない）で
   実行されるようスケジュール登録する。OS に応じたガイドに従うこと:
   - Windows: タスクスケジューラ + scripts/windows/run-hidden.vbs（docs/task-scheduler-windows.md）
   - Linux:   cron（docs/cron-linux.md）
   - macOS:   launchd LaunchAgent（docs/launchd-macos.md）
5. 登録したスケジュールの内容と、解除するコマンドを教える。

安全第一: Trash モードのみ、実削除の前に必ず確認、スクリーンショットフォルダ以外には触れないこと。
```

プロンプトに一言足すだけで、いずれも調整できます。

- 保持期間: 「保持期間は60分で」
- 削除方式: 「Trash ではなく完全削除で」
- 実行タイミング: 「30分ごとに実行」「毎日9時に1回」「8時〜20時の間だけ実行」

タイミングを指定しなければ、エージェントは1時間ごとの実行で登録します。

## 何が便利か

- 必要な期間のスクリーンショットだけを残せる
- AI エージェントやバグ報告で増えたスクショをまとめて整理できる
- 古い画像を手で選んで消す作業を減らせる
- dry-run で確認してから実行できる
- デフォルトはゴミ箱、完全削除は明示指定時だけ
- Windows / macOS / Linux で使える
- PowerShell と Bash の読めるスクリプトだけで動く

## よくある使い方

直近1時間だけ残す:

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60
```

直近24時間だけ残す:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

7日より古いものを消す前に確認する:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 7d --dry-run
```

Windows で PowerShell の黒い画面を出さずに実行する:

```text
wscript.exe .\scripts\windows\run-hidden.vbs -RetentionMinutes 60
```

保持時間や対象フォルダも同じように指定できます。

例:

```text
wscript.exe .\scripts\windows\run-hidden.vbs -TargetDir "C:\Captures\Screenshots" -RetentionMinutes 1440
```

タスクスケジューラで動かす場合は、**Program/script** に以下を指定します。

```text
wscript.exe
```

**Add arguments** には以下を指定します。

```text
"C:\path\to\ShotTTL\scripts\windows\run-hidden.vbs" -RetentionMinutes 60
```

## 対象ファイル

ShotTTL は以下の画像ファイルだけを対象にします。

```text
.png  .jpg  .jpeg  .webp  .bmp  .gif
```

整理対象かどうかは、ファイルの最終更新時刻で判定します。指定した TTL より古いファイルだけが候補になります。

## 安全設計

ShotTTL は削除系ツールなので、安全側に倒しています。

- デフォルトは Trash モードです。
- 完全削除は `-DeleteMode Delete` または `--delete` 指定時だけです。
- Windows の Trash モードは、ゴミ箱が無いかもしれないドライブのフォルダを指定すると、何も消さずに終了コード 1 で止まります。取り外せるドライブ（USB メモリなど）、割り当てたネットワークドライブ、そのほかの種類や種類が分からないドライブ、`subst` で作ったドライブ文字（フォルダに付けた文字も、ディスク全体に付けた文字も）が当たります。そのドライブのゴミ箱を使わない設定にしている場合も止まります。こうした場所では、Windows がゴミ箱に入れずに完全に消すためです。Trash モードの dry-run も同じように止まります。完全に消えてよい場合だけ `-DeleteMode Delete` を指定してください。Windows がローカルディスクとして扱うドライブは、今までどおり使えます。
- 実行前に dry-run で対象を確認できます。
- ホームフォルダ、Desktop、Downloads、Documents、Pictures など広すぎるフォルダは拒否します。これらの**直下のサブフォルダ**（例: `Documents\Reports`）も同様に拒否します。例外は、下の「[オプション](#オプション)」の `-TargetDir` / `--target` に挙げたスクリーンショット専用フォルダのみです。
- `-IncludeSubfolders` / `--include-subfolders` を付けたときは、これらの拒否するフォルダを中に含むフォルダ（例: `C:\Users` や `/home`）も拒否します。サブフォルダとして、そこまで掃除が届くためです。
- Windows では、Desktop・Documents・Pictures・Downloads の実際の場所（OneDrive でバックアップしている場合や、別のドライブへ移した場合）も拒否します。OneDrive フォルダの中の同じ 4 つのフォルダと、OneDrive フォルダそのものも拒否します。これらのフォルダやホームフォルダが junction やシンボリックリンクの場合は、リンク先のフォルダも同じように拒否します。実際の Pictures と Desktop の中の `Screenshots` フォルダと、各 OneDrive フォルダの中の `Pictures\Screenshots`・`Desktop\Screenshots` は許可したままです。
- macOS / Linux では、これらのフォルダを実体（同じフォルダかどうか）でも比べます。大文字小文字を区別しないディスクで `~/documents` のように書いた場合も拒否します。`~/.config/user-dirs.dirs` の XDG ユーザーフォルダ（例: 言語ごとの名前のピクチャやドキュメント）も、その下のサブフォルダも拒否します。`~/Pictures` や `~/Desktop` と同じく、例外は XDG のピクチャまたはデスクトップの直下にある、名前がちょうど `Screenshots` のフォルダだけです（例: `~/ピクチャ/Screenshots`）。言語ごとの名前のスクリーンショット用フォルダ（例: `~/Bilder/Bildschirmfotos`）は拒否するので、そこを対象にした定時実行は何も消さずに終了コード 1 で終わります。その場合は、そこの `Screenshots` フォルダか、`~/screenshots` のような別のフォルダにスクリーンショットを保存し、そのフォルダを `--target` に指定してください。このファイルは文字列として読むだけで、実行はしません。
- target に Reparse Point / symlink を指定された場合は拒否します。Windows では、パスの途中に junction やシンボリックリンクがある場合と、フォルダにマウントしたドライブの中の場合も拒否します。Unix ではホームフォルダより下のパス途中の中間 symlink（例: `~/Pictures` 自体が symlink）も拒否し、許可・拒否判定のすり抜けを防ぎます。スクリーンショット用のフォルダも例外ではありません。`~/Pictures` や `~/.claude` が symlink（データ用のドライブへのリンクや、dotfiles 管理の道具が作ったリンクなど）の場合、`~/Pictures/Screenshots` や `~/.claude/screenshots` も拒否します。`--target` を付けない定時実行は、拒否したフォルダを飛ばして次の既定のスクリーンショットフォルダを使い、使える既定のフォルダがほかに無いときは掃除せずに終了コード 1 で終わります。`~/.claude` が symlink の場合は、リンク先の実際のフォルダを `--target` に指定できます（デスクトップ・ダウンロード・ドキュメント・ピクチャの中でないこと）。`~/Pictures` が symlink の場合は、リンク先の実際のフォルダが本物のピクチャフォルダなので、その中の Screenshots も拒否します。`~/screenshots` のような別のフォルダにスクリーンショットを保存し、そのフォルダを `--target` に指定してください。Windows では `-IncludeSubfolders` 時に reparse point ディレクトリ（junction / ディレクトリ symlink）へ降りません。
- Windows では Hidden/System ファイルをスキップします。
- macOS / Linux ではドットファイルと隠しディレクトリ配下をスキップします。
- サブフォルダは明示指定時だけ対象にします。
- Linux ではゴミ箱コマンドが無い場合、勝手に `rm` へフォールバックしません。
- macOS のゴミ箱モードは `~/.Trash` への `mv` で実装しています。Finder の「**元に戻す（Put Back）**」メニューは利用できません（Put Back のメタデータは Finder 自身が移動したときだけ書き込まれるため）。ゴミ箱からドラッグして手動で取り出すことは可能です。

## オプション

### Windows

```powershell
.\scripts\windows\shotttl.ps1 `
  -TargetDir "$env:USERPROFILE\Pictures\Screenshots" `
  -RetentionMinutes 1440 `
  -DeleteMode Trash
```

- `-TargetDir`: 整理対象のスクリーンショットフォルダ。省略時は次の順で自動検出します: `%USERPROFILE%\OneDrive\Pictures\Screenshots` → `%USERPROFILE%\Pictures\Screenshots` → `%USERPROFILE%\Desktop\Screenshots` → `%USERPROFILE%\.claude\screenshots`。junction やシンボリックリンクは拒否します。空の値（`-TargetDir ""`）を渡すとエラーになり、何も消さずに終了コード 1 で終わります。
- `-RetentionMinutes`: 指定した分数以内に更新されたファイルを残します。1～525600 分（最長 365 日）で指定します。既定値は `1440` 分です。
- `-DeleteMode`: `Trash` または `Delete`。デフォルトは `Trash`。`Trash` は、ゴミ箱が無いかもしれないドライブでは終了コード 1 で止まります（「[安全設計](#安全設計)」を参照）。
- `-DryRun`: ファイルを消さず、対象候補だけを表示・ログ出力します。
- `-IncludeSubfolders`: サブフォルダも対象にします。デフォルトは無効。
- `-Quiet`: 標準出力を減らします。ログは残ります。
- `-CreateTargetIfMissing`: 対象フォルダが存在しない場合に作成します。
- `-CopyTo`・`-WatchCopy`・`-CopyWindowMinutes`・`-CopySince`: 整理の代わりに、新しいスクリーンショットを別のフォルダへ写します。「[Windows の新着コピー（任意）](#windows-の新着コピー任意)」を参照してください。
- `-Help`: ヘルプを表示します。

### macOS / Linux

```bash
./scripts/unix/shotttl.sh \
  --target "$HOME/Pictures/Screenshots" \
  --keep 24h \
  --trash
```

- `--target PATH`: 整理対象のスクリーンショットフォルダ。省略時はスクショ専用フォルダを次の順で自動検出します: `~/Pictures/Screenshots` → `~/.claude/screenshots` → `~/Desktop/Screenshots`。macOS では `defaults read com.apple.screencapture location` で設定済みのフォルダがスクショ専用なら、それを最優先で試します。空の値（`--target ""`）を渡すとエラーになり、何も消さずに終了コード 1 で終わります。
- `--keep N(m|h|d)`: 指定期間内に更新されたファイルを残します。分なら `1m`～`525600m`、時間なら `1h`～`8760h`、日なら `1d`～`365d` の範囲で整数を指定します。`30m`、`24h`、`7d` のように書きます。単位は大文字でも小文字でも使えます。
- `--retention-minutes MIN`: 1～525600 分の整数で保持期間を指定します。既定値は `1440` 分です。
- `--trash`: 古い画像をゴミ箱へ移動します。デフォルト。
- `--delete`: 古い画像を完全削除します。
- `--dry-run`: ファイルを消さず、対象候補だけを表示・ログ出力します。
- `--include-subfolders`: サブフォルダも対象にします。デフォルトは無効。
- `--quiet`: 標準出力を減らします。ログは残ります。
- `--create-target-if-missing`: 対象フォルダが存在しない場合に作成します。
- `--help`: ヘルプを表示します。

### Windows の新着コピー（任意）

受け側に専用フォルダを作り、まず `shotttl.ps1 -TargetDir C:\Captures -CopyTo W:\Incoming -DryRun` で対象を確認します。
`-DryRun` を `-WatchCopy` に替えると2秒ごとに新着を確認します。どちらも付けないと1回で終了します。
コピー時に元画像の削除は実行しません。既存の削除タスクとは別に起動してください。
対象は直下の画像で、最終更新から `-CopyWindowMinutes`（既定30分）以内のものです。
開始前の画像を除く場合は `-CopySince` に ISO 形式の日時を指定します。切断中は再試行し、復帰時点で期限内のものだけを送ります。
コピー完了後に UTC の元更新時刻を含むファイル名で公開します。

- コピー元のフォルダは、整理するフォルダと同じ確認を通します。ドキュメントなど「[安全設計](#安全設計)」に挙げたフォルダは拒否します。
- `-CopyTo` には、すでにあるフォルダのパスを指定します。ドライブや共有の一番上（ルート）は拒否します。ネットワーク上の共有フォルダには、先に Windows でサインインしておいてください。ShotTTL はパスワードを聞かず、保存もしません。
- 更新日時が先の日時になっている画像（PC の時計が狂っていた場合など）は、その日時になるまで写しません。その画像の名前はログに残ります。
- ほかのアプリが開いているなどで写せない画像があっても、残りの画像は写します。1 回だけの実行では、その画像の名前を表示して終了コード 1 で終わります。`-WatchCopy` では再試行し、ログには画像ごとに 1 行だけ残します。
- `-WatchCopy` は同じ画像を 1 回だけ写します。1 回だけの実行を繰り返す場合は、写したファイルを別の場所へ移すと、元の画像が期限内の間はもう一度写します。

送信元の電源が切れていても期限を守るには、受け側で
`python3 scripts/unix/expire-copies.py /absolute/receiver/directory --minutes 30 --apply` を毎分起動します（Python 3.8以上）。
`--apply` を外すと削除予定の表示のみです。専用フォルダ内の生成名に一致する期限切れのファイルだけを処理します。
長く保管したい画像は別フォルダへ移してください。

- 実行するユーザーのホームフォルダと、デスクトップ・ドキュメント・ダウンロード・ピクチャ（その中のフォルダと、`~/.config/user-dirs.dirs` で決めた場所も含む）は、`--target` と同じく拒否します。デスクトップとピクチャの直下の `Screenshots` フォルダは使えます。
- 消せないファイルがあっても、残りの期限切れは消します。消せなかったファイルの名前を表示し、終了コード 1 で終わります。
- 送信元の時計が進んでいて先の日時が付いたファイルは、受け側に届いた時刻から期限を数えます。
- `--minutes` は `-CopyWindowMinutes` より短くしないでください。1 回だけの実行を繰り返す場合に、消したファイルがもう一度送られます。

## ログ

Windows:

```text
%APPDATA%\ShotTTL\logs\shotttl_yyyyMMdd.log
```

macOS / Linux:

```text
~/.shotttl/logs/shotttl_yyyyMMdd.log
```

ログには、実行日時、対象フォルダ、保持時間、削除方式、dry-run 状態、対象ファイル、失敗理由、件数、合計サイズが残ります。

## 自動実行

手動でも使えますし、定期実行もできます。

- [Windows Task Scheduler](docs/task-scheduler-windows.md)
- [Linux cron](docs/cron-linux.md)
- [macOS launchd](docs/launchd-macos.md)

## 公開情報

GitHub Description:

```text
Give your screenshots a TTL. A tiny cross-platform screenshot folder cleaner that keeps only recent screenshots and safely sweeps the rest.
```

推奨 GitHub Topics:

```text
screenshot screenshots cleanup cleaner ttl powershell bash windows macos linux oss developer-tools ai-tools claude-code codex
```

## ライセンス

MIT License. See [LICENSE](LICENSE).
