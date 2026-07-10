# ============================================================
#  Claude Code / プロジェクト移行 ― インポート（新PCで実行）
#
#  migrate_export.ps1 が作った zip を展開したフォルダを渡す。
#  まず必ず -DryRun で何が起きるか確認してから、本実行すること。
#
#    powershell -NoProfile -ExecutionPolicy Bypass -File migrate_import.ps1 `
#        -MigrationDir D:\claude-migration -ProjectRoot C:\path\to\project -DryRun
#    powershell -NoProfile -ExecutionPolicy Bypass -File migrate_import.ps1 `
#        -MigrationDir D:\claude-migration -ProjectRoot C:\path\to\project
#
#  ★ このスクリプトはサポート対象外・自己責任。README を必ず読むこと。
#  ★ ~/.claude/projects/*.jsonl の形式は Claude Code の内部仕様であり、
#     バージョンで変わり得る。ここでの書き換えは公式にサポートされていない。
# ============================================================
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$MigrationDir,

    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

    # jsonl の "cwd" に残る旧パスを新パスへ書き換える。
    # Claude Code はセッションを cwd で絞り込むため、ここが一致しないと履歴が
    # 一覧に出ない。旧PCの cwd はプロジェクト直下とは限らない（親フォルダで
    # 起動していることがある）。省略時は検出結果を表示して停止する。
    [string[]]$OldPath = @(),

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$MigrationDir = (Resolve-Path $MigrationDir).Path
$ProjectRoot  = (Resolve-Path $ProjectRoot).Path

$slug       = $ProjectRoot -replace '[^A-Za-z0-9]', '-'
$claudeHome = Join-Path $env:USERPROFILE '.claude'
$destProj   = Join-Path $claudeHome "projects\$slug"

function Act($msg) {
    if ($DryRun) { Write-Host "  [DRY] $msg" -ForegroundColor DarkGray }
    else         { Write-Host "  $msg" }
}

Write-Host "`n=== Claude Code 移行インポート ===" -ForegroundColor Cyan
Write-Host "  移行元: $MigrationDir"
Write-Host "  対象  : $ProjectRoot"
Write-Host "  履歴先: $destProj"
if ($DryRun) { Write-Host "  ※ DryRun: 実際には書き込みません" -ForegroundColor Yellow }
Write-Host ""

$srcProjects = Join-Path $MigrationDir 'claude\projects'

# ---- 旧パス未指定なら、jsonl の cwd を集計して提示し停止 -------------
if ($OldPath.Count -eq 0 -and (Test-Path $srcProjects)) {
    Write-Host "[cwd 検出] -OldPath 未指定のため、履歴に含まれる作業パスを集計します" -ForegroundColor Yellow
    $counts = @{}
    Get-ChildItem $srcProjects -Filter *.jsonl -Recurse | ForEach-Object {
        foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($_.FullName), '"cwd":"((?:[^"\\]|\\.)*)"')) {
            $cwd = $m.Groups[1].Value -replace '\\\\', '\'
            if ($counts.ContainsKey($cwd)) { $counts[$cwd]++ } else { $counts[$cwd] = 1 }
        }
    }
    $counts.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
        "  {0,7}  {1}" -f $_.Value, $_.Key
    }
    Write-Host "`n  この中から旧プロジェクトの作業パスを選び、-OldPath に渡して再実行してください。" -ForegroundColor Cyan
    Write-Host "  例: -OldPath 'C:\old\proj','C:\old'   （親フォルダも起動場所なら両方）" -ForegroundColor Cyan
    return
}


# ---- 1. インベントリ照合（先にやる。壊れたコピーに上書きしない）-------
Write-Host "[1/4] コピー漏れの照合" -ForegroundColor Yellow

$inv = Join-Path $MigrationDir 'INVENTORY.txt'
if (-not (Test-Path $inv)) {
    Write-Host "  [WARN] INVENTORY.txt がありません。照合をスキップします" -ForegroundColor Yellow
} else {
    $missing = 0; $differ = 0; $checked = 0

    foreach ($line in Get-Content $inv | Where-Object { $_ -match '^FILE\t' }) {
        $parts = $line -split "`t"
        if ($parts.Count -lt 3) { continue }
        $rel = $parts[1]; $expect = $parts[2]
        $p = Join-Path $ProjectRoot $rel
        $checked++
        if (-not (Test-Path $p)) { Write-Host "  [欠落] $rel" -ForegroundColor Red; $missing++; continue }
        if ((Get-FileHash $p -Algorithm SHA256).Hash -ne $expect) {
            Write-Host "  [相違] $rel" -ForegroundColor Yellow; $differ++
        }
    }

    foreach ($line in Get-Content $inv | Where-Object { $_ -match '^SUMMARY\t' }) {
        $parts = $line -split "`t"
        $name = $parts[1]; $expectCount = [int]$parts[2]; $expectBytes = [long]$parts[3]
        $p = Join-Path $ProjectRoot ($name -replace '/', '\')
        if (-not (Test-Path $p)) { Write-Host "  [欠落] $name" -ForegroundColor Red; $missing++; continue }
        $files = Get-ChildItem $p -Recurse -File
        $sum = ($files | Measure-Object Length -Sum).Sum
        if ($files.Count -ne $expectCount -or $sum -ne $expectBytes) {
            Write-Host "  [相違] $name  期待 $expectCount 件/$expectBytes B → 実際 $($files.Count) 件/$sum B" -ForegroundColor Yellow
            $differ++
        } else {
            Write-Host "  [OK]   $name  $($files.Count) 件（中身は開いていません）"
        }
    }

    Write-Host "  照合 $checked 件 / 欠落 $missing / 相違 $differ"
    if ($missing -gt 0) {
        Write-Host "  欠落があります。フォルダのコピーをやり直してください。" -ForegroundColor Red
        if (-not $DryRun) { throw "インベントリ照合に失敗" }
    }
}


# ---- 2. git bundle -------------------------------------------------
Write-Host "[2/4] git の取りこぼし確認" -ForegroundColor Yellow

$bundle = Join-Path $MigrationDir 'repo.bundle'
if ((Test-Path $bundle) -and (Test-Path (Join-Path $ProjectRoot '.git'))) {
    Push-Location $ProjectRoot
    # git は成功時も stderr に書く（bundle verify の "is okay" など）。
    # Windows PowerShell 5.1 で 2>&1 すると各行が ErrorRecord に化け、
    # $ErrorActionPreference='Stop' のもとでは成功したのに例外になる。
    $savedEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        git bundle verify $bundle | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  [WARN] bundle を検証できません" -ForegroundColor Yellow
        } else {
            Write-Host "  bundle は正常です"
            $heads = @(
                git bundle list-heads $bundle | ForEach-Object {
                    $sha, $ref = $_ -split '\s+', 2
                    if ($ref -like 'refs/heads/*') {
                        [pscustomobject]@{ Sha = $sha; Name = $ref -replace '^refs/heads/', '' }
                    }
                }
            )
            if ($DryRun) {
                Write-Host "  [DRY] bundle 内のブランチ: $($heads.Count) 件"
                foreach ($h in $heads) {
                    git cat-file -e "$($h.Sha)^{commit}" 2>$null
                    if ($LASTEXITCODE -ne 0) {
                        Write-Host "  [DRY] $($h.Name) : このPCが持たない commit あり（本実行で取り込み）" -ForegroundColor Yellow
                        continue
                    }
                    $behind = @(git log --oneline "HEAD..$($h.Sha)")
                    if ($behind.Count -gt 0) {
                        Write-Host "  [DRY] $($h.Name) : このPCにない commit が $($behind.Count) 件" -ForegroundColor Yellow
                    } else {
                        Write-Host "  [DRY] $($h.Name) : 取りこぼしなし"
                    }
                }
            } else {
                git fetch $bundle 'refs/heads/*:refs/remotes/oldpc/*' | Out-Null
                $found = $false
                foreach ($h in $heads) {
                    $ref  = "refs/remotes/oldpc/$($h.Name)"
                    $only = @(git log --oneline "HEAD..$ref")
                    if ($only.Count -gt 0) {
                        $found = $true
                        Write-Host "  旧PCの $($h.Name) にしかないコミット:" -ForegroundColor Yellow
                        $only | ForEach-Object { Write-Host "    $_" }
                        Write-Host "  取り込むには: git merge $ref" -ForegroundColor Cyan
                    }
                }
                if (-not $found) { Write-Host "  取りこぼしなし（このPCが最新）" }
            }
        }
    }
    finally { $ErrorActionPreference = $savedEAP; Pop-Location }
} else {
    Write-Host "  repo.bundle なし、または .git なし（スキップ）"
}

$uncommitted = Join-Path $MigrationDir 'UNCOMMITTED.txt'
if (Test-Path $uncommitted) {
    Write-Host "  [注意] 旧PCに未コミットの変更が残っていました:" -ForegroundColor Yellow
    Get-Content $uncommitted | Select-Object -First 10 | ForEach-Object { Write-Host "    $_" }
}


# ---- 3. Claude Code の会話履歴を移す --------------------------------
Write-Host "[3/4] Claude Code の履歴" -ForegroundColor Yellow

if (Test-Path $srcProjects) {
    if (-not $DryRun) { New-Item -ItemType Directory -Path $destProj -Force | Out-Null }

    $jsonl = Get-ChildItem $srcProjects -Filter *.jsonl -Recurse
    Act "$($jsonl.Count) 件の jsonl を $slug へ取り込みます"

    foreach ($f in $jsonl) {
        $target = Join-Path $destProj $f.Name
        if (Test-Path $target) { Act "既存のためスキップ: $($f.Name)"; continue }
        if ($DryRun) { Act "取込: $($f.Name)"; continue }

        # "cwd" フィールドだけを書き換える。会話本文に出てくる旧パスの文字列は
        # 記録として残すべきなので触らない。
        # jsonl は JSON なのでバックスラッシュはエスケープ済み（C:\\old）。
        # 長いパスから先に置換しないと、短いほうが前方一致で食ってしまう。
        $text = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
        $newEsc = $ProjectRoot.Replace('\', '\\')
        foreach ($old in ($OldPath | Sort-Object Length -Descending)) {
            $oldEsc = $old.Replace('\', '\\')
            # Replace は大文字小文字を区別する（C:\old と C:\Old は別物）。
            $text = $text.Replace('"cwd":"' + $oldEsc, '"cwd":"' + $newEsc)
        }
        [System.IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding $false))
        Act "取込: $($f.Name)"
    }

    # tool-results 等のサブフォルダ（大きなツール出力）も運ぶ。
    # jsonl だけコピーすると再生が壊れることがある。中身は書き換えない。
    Get-ChildItem $srcProjects -Directory -Recurse | ForEach-Object {
        $rel = $_.FullName.Substring((Get-Item $srcProjects).FullName.Length + 1)
        # 直下の <slug> フォルダぶんを剥がして、その中のサブフォルダを対象にする
        $sub = ($rel -split '[\\/]', 2)[1]
        if (-not $sub) { return }
        $t = Join-Path $destProj $sub
        if (Test-Path $t) { return }
        Act "サブフォルダ: $sub"
        if (-not $DryRun) { Copy-Item $_.FullName $t -Recurse -Force }
    }
} else {
    Write-Host "  claude\projects なし（スキップ）"
}


# ---- 4. ユーザー設定・メモリ（上書き前にバックアップ）---------------
Write-Host "[4/4] ユーザー設定とメモリ" -ForegroundColor Yellow

$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path $claudeHome "_backup_$stamp"

foreach ($f in @('CLAUDE.md', 'settings.json', 'keybindings.json')) {
    $src = Join-Path $MigrationDir "claude\$f"
    if (-not (Test-Path $src)) { continue }
    $dst = Join-Path $claudeHome $f
    if (Test-Path $dst) {
        Act "既存を退避: $f → _backup_$stamp\"
        if (-not $DryRun) {
            New-Item -ItemType Directory -Path $backup -Force | Out-Null
            Copy-Item $dst $backup -Force
        }
    }
    Act "配置: $f"
    if (-not $DryRun) { Copy-Item $src $dst -Force }
}

$srcMem = Join-Path $MigrationDir 'claude\memory'
if (Test-Path $srcMem) {
    Act "メモリを取り込みます（同名は上書きしません）"
    if (-not $DryRun) {
        $dstMem = Join-Path $claudeHome 'memory'
        New-Item -ItemType Directory -Path $dstMem -Force | Out-Null
        Get-ChildItem $srcMem -File | ForEach-Object {
            $t = Join-Path $dstMem $_.Name
            if (-not (Test-Path $t)) { Copy-Item $_.FullName $t }
        }
    }
}

Write-Host "`n=== 完了 ===" -ForegroundColor Green
if ($DryRun) {
    Write-Host "  DryRun でした。問題なければ -DryRun を外して再実行してください。" -ForegroundColor Yellow
} else {
    Write-Host "  CLI から使うには、プロジェクトフォルダで  claude --resume"
    Write-Host "  デスクトップアプリの一覧に出したいときは rebuild_app_index.ps1 を参照。" -ForegroundColor Yellow
    Write-Host "  MEMORY.md は自動でマージされません。必要なら手で統合してください。" -ForegroundColor Yellow
}
Write-Host ""
