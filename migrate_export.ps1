# ============================================================
#  Claude Code / プロジェクト移行 ― エクスポート（旧PCで実行）
#
#  プロジェクトフォルダ本体はコピー済みという前提で、
#  「フォルダの外にあって手作業では拾えないもの」だけを集める。
#
#    - Claude Code の会話履歴（~/.claude/projects 配下）
#    - ~/.claude のユーザー設定・メモリ
#    - git bundle（未push のコミット・ブランチを丸ごと保全）
#    - コピー漏れ照合用のインベントリ（SHA256）
#
#  使い方:
#    powershell -NoProfile -ExecutionPolicy Bypass -File migrate_export.ps1 `
#        -ProjectRoot C:\path\to\your\project
#
#  ★ このスクリプトはサポート対象外・自己責任。README を必ず読むこと。
#  ★ 個人情報を含み得るフォルダは -PrivateDir で指定すると、ファイル名も
#     中身も出さず「件数と合計バイト数」だけを記録する。
# ============================================================
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

    [string]$OutDir = "$env:USERPROFILE\Desktop\claude-migration",

    # 履歴フォルダ名を明示したいとき（例 C--Users-me-proj）。
    # 省略時は ProjectRoot から推測し、親フォルダ由来のものも拾う。
    [string[]]$HistorySlug = @(),

    # 個人情報を含むフォルダ・ファイル（プロジェクトからの相対パス）。
    # ハッシュを取らず、件数と合計バイト数だけを記録する。
    [string[]]$PrivateDir  = @(),
    [string[]]$PrivateFile = @(),

    # 照合対象から外す（再生成できる大容量フォルダなど）。
    [string[]]$SkipDir = @('.git', '.venv', 'venv', 'dist', 'build',
                           'engines', 'node_modules', '__pycache__', '.offline_stage')
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $ProjectRoot)) { throw "ProjectRoot が見つかりません: $ProjectRoot" }
$ProjectRoot = (Resolve-Path $ProjectRoot).Path

if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

function Note($msg) { Write-Host "  $msg" }

# Claude Code は英数字以外をすべてハイフンに置き換えてフォルダ名を作る。
$projSlug = $ProjectRoot -replace '[^A-Za-z0-9]', '-'

Write-Host "`n=== Claude Code 移行エクスポート ===" -ForegroundColor Cyan
Write-Host "  対象: $ProjectRoot"
Write-Host "  出力: $OutDir`n"


# ---- 1. Claude Code の会話履歴・メモリ ------------------------------
Write-Host "[1/4] Claude Code の履歴とメモリ" -ForegroundColor Yellow

$claudeHome  = Join-Path $env:USERPROFILE '.claude'
$projectsSrc = Join-Path $claudeHome 'projects'

if (Test-Path $projectsSrc) {
    if ($HistorySlug.Count -gt 0) {
        $candidates = Get-ChildItem $projectsSrc -Directory |
            Where-Object { $HistorySlug -contains $_.Name }
    } else {
        # 履歴フォルダ名はプロジェクト直下とは限らない。親フォルダで Claude Code を
        # 起動していると、フォルダ名は親パス由来になる（今回の教訓）。
        # projSlug との前方一致を双方向で見て、親由来のものも子由来のものも拾う。
        $candidates = Get-ChildItem $projectsSrc -Directory | Where-Object {
            $projSlug.StartsWith($_.Name) -or $_.Name.StartsWith($projSlug)
        }
    }

    if ($candidates) {
        $dest = Join-Path $OutDir 'claude\projects'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        foreach ($c in $candidates) {
            Copy-Item $c.FullName -Destination $dest -Recurse -Force
            $n = (Get-ChildItem $c.FullName -Filter *.jsonl -Recurse -ErrorAction SilentlyContinue).Count
            Note "履歴: $($c.Name)  (jsonl $n 件)"
        }
    } else {
        Note "[WARN] 一致する履歴フォルダがありません。-HistorySlug で明示してください。候補:"
        Get-ChildItem $projectsSrc -Directory | ForEach-Object { Note "         $($_.Name)" }
    }
} else {
    Note "[WARN] $projectsSrc がありません"
}

foreach ($f in @('CLAUDE.md', 'settings.json', 'keybindings.json')) {
    $src = Join-Path $claudeHome $f
    if (Test-Path $src) {
        New-Item -ItemType Directory -Path (Join-Path $OutDir 'claude') -Force | Out-Null
        Copy-Item $src (Join-Path $OutDir 'claude\') -Force
        Note "設定: $f"
    }
}
$memSrc = Join-Path $claudeHome 'memory'
if (Test-Path $memSrc) {
    Copy-Item $memSrc (Join-Path $OutDir 'claude\') -Recurse -Force
    Note "メモリ: memory\"
}


# ---- 2. git bundle -------------------------------------------------
Write-Host "[2/4] git リポジトリのバンドル" -ForegroundColor Yellow

if (Test-Path (Join-Path $ProjectRoot '.git')) {
    Push-Location $ProjectRoot
    $savedEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # git は成功時も stderr に書く
    try {
        $bundle = Join-Path $OutDir 'repo.bundle'
        git bundle create $bundle --all | Out-Null
        if ($LASTEXITCODE -eq 0) { Note "repo.bundle を作成（全ブランチ・全タグ）" }
        else { Note "[WARN] git bundle に失敗しました" }

        $dirty = git status --porcelain
        if ($dirty) {
            $dirty | Out-File (Join-Path $OutDir 'UNCOMMITTED.txt') -Encoding utf8
            Note "[注意] 未コミットの変更が $(($dirty | Measure-Object).Count) 件あります → UNCOMMITTED.txt"
        } else {
            Note "作業ツリーはクリーン"
        }
        git log --oneline -5 | Out-File (Join-Path $OutDir 'git_head.txt') -Encoding utf8
    }
    finally { $ErrorActionPreference = $savedEAP; Pop-Location }
} else {
    Note "git リポジトリではありません（スキップ）"
}


# ---- 3. 環境の記録 -------------------------------------------------
Write-Host "[3/4] 環境情報の記録" -ForegroundColor Yellow

$envLog = Join-Path $OutDir 'ENVIRONMENT.txt'
"# 旧環境の記録  $(Get-Date -Format 'yyyy-MM-dd HH:mm')" | Out-File $envLog -Encoding utf8
"ProjectRoot: $ProjectRoot"                              | Out-File $envLog -Append -Encoding utf8
"HistorySlug: $projSlug"                                 | Out-File $envLog -Append -Encoding utf8
Note "ENVIRONMENT.txt"


# ---- 4. コピー漏れ照合用インベントリ -------------------------------
Write-Host "[4/4] コピー漏れ照合用インベントリ" -ForegroundColor Yellow

$inv = Join-Path $OutDir 'INVENTORY.txt'
"# 新PC側で migrate_import.ps1 が、この内容と一致するか照合する" | Out-File $inv -Encoding utf8

# 個人データ: 件数と合計バイト数のみ（ファイル名も中身も出さない）
foreach ($d in $PrivateDir) {
    $p = Join-Path $ProjectRoot $d
    if (Test-Path $p) {
        $files = Get-ChildItem $p -Recurse -File
        $sum = ($files | Measure-Object Length -Sum).Sum
        "SUMMARY`t$d`t$($files.Count)`t$sum" | Out-File $inv -Append -Encoding utf8
    }
}
foreach ($f in $PrivateFile) {
    $p = Join-Path $ProjectRoot $f
    if (Test-Path $p) {
        "SUMMARY`t$f`t1`t$((Get-Item $p).Length)" | Out-File $inv -Append -Encoding utf8
    }
}

# それ以外: 相対パスと SHA256
$privDirNorm  = $PrivateDir  | ForEach-Object { $_ -replace '/', '\' }
$privFileNorm = $PrivateFile | ForEach-Object { $_ -replace '/', '\' }
Get-ChildItem $ProjectRoot -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($ProjectRoot.Length + 1)
    $top = ($rel -split '[\\/]')[0]
    if ($SkipDir -contains $top) { return }
    if ($privDirNorm  | Where-Object { $rel -eq $_ -or $rel.StartsWith("$_\") }) { return }
    if ($privFileNorm -contains $rel) { return }
    $h = (Get-FileHash $_.FullName -Algorithm SHA256).Hash
    "FILE`t$rel`t$h" | Out-File $inv -Append -Encoding utf8
}
Note "INVENTORY.txt"


# ---- 仕上げ --------------------------------------------------------
$zip = "$OutDir.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path "$OutDir\*" -DestinationPath $zip

Write-Host "`n=== 完了 ===" -ForegroundColor Green
Write-Host "  $zip"
Write-Host ""
Write-Host "  会話履歴には作業中の内容が含まれ得ます。" -ForegroundColor Yellow
Write-Host "  USBメモリ等で直接運び、クラウドにアップロードしないでください。" -ForegroundColor Yellow
Write-Host ""
