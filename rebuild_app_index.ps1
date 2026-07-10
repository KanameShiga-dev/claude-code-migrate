# ============================================================
#  Claude Code デスクトップアプリの「最近の項目」を再構築する
#
#  CLI と デスクトップアプリは履歴の持ち方が別。
#    - CLI          : ~/.claude/projects/<slug>/<id>.jsonl（会話の実体）
#    - デスクトップ : %APPDATA%\Claude\claude-code-sessions\
#                        <accountUuid>\<organizationUuid>\local_<uuid>.json（索引）
#  migrate_import.ps1 で jsonl を運んでも、この索引が無いとアプリの一覧に出ない。
#  このスクリプトは、jsonl を手がかりに欠けている索引 local_*.json を合成する。
#
#    powershell -NoProfile -ExecutionPolicy Bypass -File rebuild_app_index.ps1 `
#        -ProjectRoot C:\path\to\project -DryRun
#
#  ★★ 強い注意 ★★
#  local_*.json はアプリの内部形式で、公式に文書化されていない。
#  アプリのバージョンが変わればスキーマも変わり、この索引は無効化され得る。
#  完全にサポート対象外・自己責任。README を必ず読むこと。
#  前提: このPCで一度でもデスクトップアプリからセッションを作っていること
#        （accountUuid / organizationUuid を既存の local_*.json から読むため）。
# ============================================================
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

    # cliSessionId(=jsonl のファイル名) → 表示タイトル の対応（任意）。
    # 省略したものは最初のユーザー発言からタイトルを作る。
    [hashtable]$Titles = @{},

    # 内容の薄いセッションを索引に載せない閾値（ユーザー発言ターン数）。
    [int]$MinTurns = 1,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path $ProjectRoot).Path
$slug     = $ProjectRoot -replace '[^A-Za-z0-9]', '-'
$projDir  = Join-Path $env:USERPROFILE ".claude\projects\$slug"
$sessRoot = Join-Path $env:APPDATA 'Claude\claude-code-sessions'
$epoch    = [datetime]'1970-01-01'

if (-not (Test-Path $projDir))  { throw "履歴フォルダがありません: $projDir" }
if (-not (Test-Path $sessRoot)) { throw "デスクトップアプリのセッション保存先がありません: $sessRoot`n（このPCで一度アプリからセッションを作ってください）" }

# --- accountUuid / organizationUuid を既存の local_*.json から読む ---
$sample = Get-ChildItem $sessRoot -Recurse -Filter 'local_*.json' -File | Select-Object -First 1
if (-not $sample) { throw "既存の local_*.json がありません。先にアプリで新規セッションを1つ作ってください。" }
$indexDir = $sample.Directory.FullName
Write-Host "`n=== デスクトップ索引の再構築 ===" -ForegroundColor Cyan
Write-Host "  履歴  : $projDir"
Write-Host "  索引先: $indexDir"
if ($DryRun) { Write-Host "  ※ DryRun: 実際には書き込みません" -ForegroundColor Yellow }

# --- 既存索引が指す cliSessionId を集める（重複作成を防ぐ）---
$existing = @{}
Get-ChildItem $indexDir -Filter 'local_*.json' -File | ForEach-Object {
    $j = ConvertFrom-Json ([System.IO.File]::ReadAllText($_.FullName))
    if ($j.cliSessionId) { $existing[$j.cliSessionId] = $true }
}

# --- 索引先をバックアップ ---
if (-not $DryRun) {
    $bk = Join-Path $env:USERPROFILE ".claude\_backup_appindex_$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item $indexDir $bk -Recurse -Force
    Write-Host "  バックアップ: $bk" -ForegroundColor DarkGray
}

function Read-SessionMeta($path) {
    $first=$null;$last=$null;$model=$null;$turns=0;$firstUser=$null
    $sr = New-Object System.IO.StreamReader($path, [System.Text.Encoding]::UTF8)
    try {
        while (($l = $sr.ReadLine()) -ne $null) {
            if ([string]::IsNullOrWhiteSpace($l)) { continue }
            try { $o = ConvertFrom-Json $l -ErrorAction Stop } catch { continue }
            if ($o.timestamp) { if (-not $first) { $first = $o.timestamp }; $last = $o.timestamp }
            if ($o.message.model -and -not $model) { $model = $o.message.model }
            if ($o.type -eq 'user' -and -not $o.isSidechain -and $o.message.role -eq 'user') {
                $turns++
                if (-not $firstUser) {
                    $c = $o.message.content
                    $t = if ($c -is [string]) { $c } elseif ($c -and $c[0].type -eq 'text') { $c[0].text } else { $null }
                    if ($t) { $firstUser = ($t -replace '\s+', ' ').Trim() }
                }
            }
        }
    } finally { $sr.Close() }
    [pscustomobject]@{ First=$first; Last=$last; Model=$model; Turns=$turns; FirstUser=$firstUser }
}

# --- 実セッション（agent-*.jsonl はサブエージェントなので除外）を走査 ---
$created = 0; $skipped = 0
foreach ($f in Get-ChildItem $projDir -Filter '*.jsonl' -File | Where-Object { $_.Name -notlike 'agent-*' }) {
    $id = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($existing.ContainsKey($id)) { $skipped++; continue }

    $m = Read-SessionMeta $f.FullName
    if (-not $m.First) { $skipped++; continue }
    if ($m.Turns -lt $MinTurns) {
        Write-Host "  スキップ（$($m.Turns)ターン < $MinTurns）: $($id.Substring(0,8))" -ForegroundColor DarkGray
        $skipped++; continue
    }

    $title = if ($Titles.ContainsKey($id)) { $Titles[$id] }
             elseif ($m.FirstUser) { $m.FirstUser.Substring(0, [Math]::Min(60, $m.FirstUser.Length)) }
             else { "session $($id.Substring(0,8))" }

    $createdMs = [long]([datetime]::Parse($m.First).ToUniversalTime() - $epoch).TotalMilliseconds
    $lastMs    = [long]([datetime]::Parse($m.Last ).ToUniversalTime() - $epoch).TotalMilliseconds
    $guid = [guid]::NewGuid().ToString()

    $rec = [ordered]@{
        sessionId='local_'+$guid; cliSessionId=$id; cwd=$ProjectRoot; originCwd=$ProjectRoot
        lastFocusedAt=$lastMs; createdAt=$createdMs; lastActivityAt=$lastMs
        model=$m.Model; effort='high'; isArchived=$false
        title=$title; titleSource=(if ($Titles.ContainsKey($id)) {'manual'} else {'auto'})
        permissionMode='default'; remoteMcpServersConfig=@(); writtenBranches=@()
        completedTurns=$m.Turns; sessionPermissionUpdates=@()
        classifierSummaryEnabled=$true; spawnSeed=@{}
    }

    Write-Host ("  {0}  {1,-40} turns={2} model={3}" -f $id.Substring(0,8), $title, $m.Turns, $m.Model) -ForegroundColor $(if ($DryRun) {'DarkGray'} else {'White'})
    if (-not $DryRun) {
        $json = $rec | ConvertTo-Json -Depth 5 -Compress
        [System.IO.File]::WriteAllText((Join-Path $indexDir "local_$guid.json"), $json, (New-Object System.Text.UTF8Encoding $false))
    }
    $created++
}

Write-Host "`n=== 完了 ===" -ForegroundColor Green
Write-Host "  作成 $created 件 / スキップ $skipped 件"
if ($DryRun) {
    Write-Host "  DryRun でした。問題なければ -DryRun を外して再実行してください。" -ForegroundColor Yellow
} else {
    Write-Host "  デスクトップアプリを完全に終了し、起動し直すと反映されます。" -ForegroundColor Yellow
    Write-Host "  うまくいかなければ、作成した local_*.json を消せば元に戻ります。" -ForegroundColor Yellow
}
Write-Host ""
