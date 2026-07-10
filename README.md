# claude-code-migrate

**Claude Code の Windows デスクトップアプリ版**の会話履歴を、旧PCから新PCへ運ぶための
PowerShell スクリプト集です。

> [!IMPORTANT]
> これは **Windows デスクトップアプリ版**（`Claude` アプリ）を主対象にしています。
> ターミナルの CLI 版ではありません。アプリ版は履歴を CLI とは別の索引で管理しており、
> **CLI 用のファイルを運ぶだけではアプリの「最近の項目」に一切出てきません**。
> このリポジトリの `rebuild_app_index.ps1` が、その索引を作り直す中心的な役割を担います。

プロジェクトのフォルダをコピーしただけでは、**会話履歴は引き継がれません**。
履歴は作業フォルダの絶対パスに紐づいて保存されるため、パスが変わると切り離されるからです。
さらにアプリ版は独自の索引（`local_*.json`）を見ているため、CLI 用の履歴を運ぶだけでは
アプリの一覧に反映されません。このリポジトリは、その履歴（と未pushのコミット）を運び、
**アプリの「最近の項目」まで復元する**ための、手作りの回避策です。

---

## ⚠️ 最初に読む — これはサポート対象外・自己責任です

- **公式の移行手順ではありません。** Claude Code に会話履歴を別マシンへ移す公式手順は
  存在しません。これはリバースエンジニアリングした回避策です。
- **内部フォルダを直接書き換えます。** `~/.claude/projects/*.jsonl` の形式は Claude Code の
  内部仕様で、[公式ドキュメントにも「バージョンごとに変わり、直接パースするスクリプトは
  どのリリースでも壊れ得る」と明記されています](https://code.claude.com/docs/en/sessions)。
  デスクトップアプリの索引ファイル（`local_*.json`）はさらに非公開です。
- **アプリ更新で無効化され得ます。** 今日動いても、明日のアップデートで一覧から消える、
  あるいは書き換えたファイルが読めなくなる可能性があります。
- **使うなら自己責任で。** 壊れても自分で直す前提で使ってください。作者・Anthropic は
  一切の責任を負いません。

会話の**中身**そのものは `.jsonl`（ただのテキスト）に残るので、最悪アプリが読めなくなっても
データが消えるわけではありません。壊れるのは「一覧に出るか」「再開できるか」の部分だけです。

**まず必ず `-DryRun` を付けて実行し、何が起きるか確認してから本実行してください。**

---

## 収録スクリプト

| スクリプト | 実行する場所 | 役割 |
|---|---|---|
| `migrate_export.ps1` | 旧PC | 履歴・設定・git bundle・照合用インベントリを1つの zip に集める |
| `migrate_import.ps1` | 新PC | zip を検証しつつ取り込み、`cwd` を新パスへ書き換える |
| `rebuild_app_index.ps1` | 新PC | デスクトップアプリの「最近の項目」に出すための索引を再合成する |

### 設計方針

- **個人情報は運ばない。** 個人情報を含むフォルダ・ファイルは `-PrivateDir` / `-PrivateFile`
  で指定でき、ハッシュも中身も取らず「件数と合計バイト数」だけを記録して照合します。
- **プロジェクト本体はコピー済みが前提。** 本体はエクスプローラー等でコピーしてある想定で、
  スクリプトが運ぶのは「フォルダの外にあって手作業では拾いにくいもの」だけです。
- **壊れたコピーに上書きしない。** インポートは SHA256 照合を先に行い、欠落があれば中断します。
- **上書き前にバックアップ。** ユーザー設定や索引は上書き前に `~/.claude/_backup_*` へ退避します。

---

## 使い方

### 1. 旧PCで export

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File migrate_export.ps1 `
    -ProjectRoot C:\path\to\your\project `
    -PrivateDir records,secrets `
    -PrivateFile config\local.yaml
```

デスクトップに `claude-migration.zip` ができます。

### 2. zip を新PCへ運ぶ

USBメモリやLAN内の共有フォルダで**直接**運んでください。会話履歴には作業中の内容が
含まれ得るため、クラウドストレージ経由は避けます。

### 3. 新PCで、まず cwd を確認（DryRunを兼ねる）

`-OldPath` を付けずに実行すると、履歴に含まれる旧作業パスの一覧が表示されます。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File migrate_import.ps1 `
    -MigrationDir D:\claude-migration -ProjectRoot C:\new\path\to\project
```

### 4. 新PCで DryRun → 本実行

表示された旧パスを `-OldPath` に渡します（親フォルダで起動していた履歴があるなら、
親パスも一緒に渡す）。

```powershell
# DryRun（書き込みなし）
... migrate_import.ps1 -MigrationDir D:\claude-migration `
    -ProjectRoot C:\new\path\to\project -OldPath 'C:\old\project','C:\old' -DryRun

# 問題なければ本実行
... migrate_import.ps1 -MigrationDir D:\claude-migration `
    -ProjectRoot C:\new\path\to\project -OldPath 'C:\old\project','C:\old'
```

CLI からは、プロジェクトフォルダで `claude --resume` を実行すれば移行した会話を開けます。

### 5. デスクトップアプリの「最近の項目」に出す（アプリ版利用者はここが本番）

**Windows デスクトップアプリ版を使っているなら、ここまでやって初めて履歴が一覧に戻ります。**
（ターミナルの CLI だけで使う人は、前ステップの `claude --resume` で十分なので省略可）:

```powershell
# DryRun で何件作られるか確認
powershell -NoProfile -ExecutionPolicy Bypass -File rebuild_app_index.ps1 `
    -ProjectRoot C:\new\path\to\project -DryRun

# 本実行後、デスクトップアプリを完全終了して起動し直す
... rebuild_app_index.ps1 -ProjectRoot C:\new\path\to\project
```

タイトルを指定したい場合は `-Titles @{ '<sessionId>' = '好きな名前' }` を渡します。
前提として、このPCで一度でもデスクトップアプリからセッションを作っている必要があります
（アカウント/組織のIDを既存の `local_*.json` から読むため）。

---

## 顛末 — なぜこんなに手がかかったのか

このスクリプトは、あるプロジェクトを新PCへ移したときの記録から生まれました。
「フォルダをコピーすれば終わり」のはずが、会話履歴を引き継ごうとした途端に迷宮入りしました。
以下は、実際に踏んだ落とし穴です。**同じ轍を踏まないための地図**として残します。

### 落とし穴1: 履歴は作業パスに紐づく

Claude Code は履歴を `~/.claude/projects/<作業パスの非英数字をハイフンにした名前>/` に
保存します。新PCでプロジェクトの置き場所を変えると、この名前が変わり、履歴は「別プロジェクト」
として切り離されて一覧から消えます。移行の本質はここです。

### 落とし穴2: `cwd` が一致しないと一覧に出ない

各セッションは開始時の作業ディレクトリ（`cwd`）で絞り込まれます。履歴ファイルを運んでも、
中の `cwd` が新パスと一致しなければ表示されません。しかも**旧PCの `cwd` はプロジェクト直下とは
限りません**。親フォルダで Claude Code を起動していると、`cwd` は親パスになります。
履歴フォルダ名を見れば、どこで起動していたかが分かります。`import` はこの `cwd` だけを
書き換えます（会話本文中に出てくるパス文字列は記録として残します）。

### 落とし穴3: CLI とデスクトップアプリは履歴が別

これが一番はまりました。[公式ドキュメントの冒頭にも書いてあります](https://code.claude.com/docs/en/sessions) —
デスクトップアプリ、Web版、VS Code拡張は**それぞれ独自のセッション履歴を持ちます**。
CLI 用の `.jsonl` を運んでも、デスクトップアプリの「最近の項目」には出ません。アプリは
別の索引（`%APPDATA%\Claude\claude-code-sessions\<account>\<org>\local_*.json`）を見ていて、
これは CLI の履歴を指すポインタです。`rebuild_app_index.ps1` はこのポインタを合成します。
なお旧アプリと新アプリでこの保存方式自体が変わっていることもあり、旧PCの索引をそのまま
運んでも新アプリは読みません。だから「運ぶ」のではなく「作り直す」必要があります。

### 落とし穴4: PowerShell 5.1 の罠が2つ

- **BOMなしUTF-8を ANSI として読む。** 日本語コメント入りの `.ps1` が構文エラーで起動しない。
  このリポジトリの `.ps1` はすべて **UTF-8 BOM付き**で保存しています。
- **ネイティブコマンドの stderr を `2>&1` するとエラー化ける。** `git bundle verify` は成功時も
  `is okay` を stderr に書くため、`$ErrorActionPreference='Stop'` のもとで成功したのに例外で
  止まる。スクリプトは git 呼び出しの間だけ `Continue` に落とし、`$LASTEXITCODE` で判定します。

### よくある誤解: `CLAUDE_CONFIG_DIR` は根本策ではない

`CLAUDE_CONFIG_DIR` は保存先の**ルート**（`~/.claude` の位置）を変えるだけです。その下は
`projects/<作業パス由来の名前>/` のままなので、**パス依存は解消されません**。効くのは
「履歴を同期フォルダ等に置きたい」ケースであって、「別パスへ移す」問題は防げません。

再発を本当に避けたいなら、**新PCでもプロジェクトを同じ絶対パスに置く**のが最も確実です。
そうすれば履歴フォルダ名が一致し、そのまま認識されます。

---

## 覚えておくと良いこと

- **履歴は既定30日で自動削除されます**（`settings.json` の `cleanupPeriodDays`）。長期保存したい
  会話は `/export`（公式サポートあり・形式が変わっても読める読み物出力）で書き出しておくのが本筋です。
- **`tool-results/` サブフォルダ**にツールの大きな出力が入ります。`.jsonl` だけ運ぶと再生が
  壊れることがあるため、`import` はこのサブフォルダも一緒に運びます。
- スクリプトは Windows / Windows PowerShell 5.1 想定です。

## ライセンス

MIT License. 無保証。使用は自己責任で。
