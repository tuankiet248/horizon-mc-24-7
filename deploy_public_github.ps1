# One-command Public GitHub Repo deployer for Unlimited 24/7 GitHub Actions runtime (Windows PowerShell 5.1+)
param(
    [switch]$SyntaxCheckOnly
)
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ($SyntaxCheckOnly) {
    Write-Output "[syntax-ok] deploy_public_github.ps1 loaded cleanly by powershell.exe"
    exit 0
}

Set-Location $PSScriptRoot

Write-Host "=== HORIZON 26.3 MINECRAFT SERVER - PUBLIC GITHUB UNLIMITED 24/7 DEPLOYER ===" -ForegroundColor Cyan

# Load pre-saved local secrets if present (gitignored)
$SecretsFile = Join-Path $PSScriptRoot ".local-secrets.txt"
$Passphrase = $null
$SavedPlayit = $null
if (Test-Path $SecretsFile) {
    $m1 = Select-String -Path $SecretsFile -Pattern '^STATE_PASSPHRASE=(.+)$' | Select-Object -First 1
    if ($m1) { $Passphrase = $m1.Matches[0].Groups[1].Value.Trim() }
    $m2 = Select-String -Path $SecretsFile -Pattern '^PLAYIT_SECRET=(.+)$' | Select-Object -First 1
    if ($m2) { $SavedPlayit = $m2.Matches[0].Groups[1].Value.Trim() }
}

$DefaultOwner = (git config --global user.name 2>$null)
if ($DefaultOwner) { $DefaultOwner = $DefaultOwner.Trim() }

$OwnerPrompt = if ($DefaultOwner) { "1. Nhap GitHub Username (Enter = $DefaultOwner)" } else { "1. Nhap GitHub Username cua ban" }
$OwnerInput = (Read-Host $OwnerPrompt).Trim()
$Owner = if ($OwnerInput) { $OwnerInput } else { $DefaultOwner }
if (-not $Owner) { throw "GitHub Username khong duoc de trong." }

$RepoInput = (Read-Host "2. Nhap ten Public Repo (Enter = horizon-mc-24-7)").Trim()
$Repo = if ($RepoInput) { $RepoInput } else { "horizon-mc-24-7" }

Write-Host "   (Neu chua co GH_PAT, nhan Enter de mo trang tao nhanh tren GitHub voi quyen repo + workflow)" -ForegroundColor DarkGray
$Pat = (Read-Host "3. Dan ma GH_PAT (ghp_... hoac github_pat_...)").Trim()
if (-not $Pat) {
    Start-Process "https://github.com/settings/tokens/new?scopes=repo,workflow&description=horizon-mc-24-7"
    $Pat = (Read-Host "   Sau khi bam Generate token tren web, copy va dan ma GH_PAT vao day").Trim()
}
if (-not $Pat) { throw "GH_PAT khong duoc de trong." }

if ($SavedPlayit) {
    Write-Host "4. PLAYIT_SECRET: Da nap san ($($SavedPlayit.Substring(0,8))...)" -ForegroundColor Green
    $Playit = $SavedPlayit
} else {
    $Playit = (Read-Host "4. Dan ma PLAYIT_SECRET").Trim()
}
$Playit = ($Playit -replace '^SECRET_KEY=', '').Trim()
if (-not $Playit) { throw "PLAYIT_SECRET khong duoc de trong." }

$OpPlayers = (Read-Host "5. Nhap ten nhan vat Minecraft lam OP (vd: Steve - Enter bo qua)").Trim()

if (-not $Passphrase) {
    $bytes = New-Object byte[] 24
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $Passphrase = ([Convert]::ToBase64String($bytes) -replace '[+/=]', 'X') + "9aZ"
}

@(
    "REPO=https://github.com/$Owner/$Repo"
    "STATE_PASSPHRASE=$Passphrase"
    "PLAYIT_SECRET=$Playit"
) | Set-Content -Path $SecretsFile -Encoding UTF8
Write-Host "[OK] Da luu STATE_PASSPHRASE & PLAYIT_SECRET tai .local-secrets.txt (gitignored)." -ForegroundColor Green

$Headers = @{
    "Authorization"        = "Bearer $Pat"
    "Accept"               = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent"           = "horizon-mc-24-7-deployer"
}

# 1. Create or switch repository to PUBLIC (private = false -> Unlimited Actions minutes)
$RepoExists = $false
$RepoInfo = $null
try {
    $RepoInfo = Invoke-RestMethod -Method Get -Uri "https://api.github.com/repos/$Owner/$Repo" -Headers $Headers
    $RepoExists = $true
} catch {
    $RepoExists = $false
}

if (-not $RepoExists) {
    Write-Host "[GitHub] Dang tao PUBLIC repository '$Owner/$Repo' (Unlimited Actions minutes)..." -ForegroundColor Yellow
    $Body = @{
        name        = $Repo
        description = "Horizon 26.3 Native Rust Server Node"
        private     = $false
        auto_init   = $false
    } | ConvertTo-Json
    $RepoInfo = Invoke-RestMethod -Method Post -Uri "https://api.github.com/user/repos" -Headers $Headers -Body $Body -ContentType "application/json"
    Write-Host "[OK] Da tao Public Repo: $($RepoInfo.html_url)" -ForegroundColor Green
} elseif ($RepoInfo.private -eq $true) {
    Write-Host "[GitHub] Repo '$Owner/$Repo' dang la Private (gioi han 2000 phut/thang). Dang chuyen sang PUBLIC..." -ForegroundColor Yellow
    $Body = @{ private = $false } | ConvertTo-Json
    $RepoInfo = Invoke-RestMethod -Method Patch -Uri "https://api.github.com/repos/$Owner/$Repo" -Headers $Headers -Body $Body -ContentType "application/json"
    Write-Host "[OK] Da chuyen '$Owner/$Repo' sang PUBLIC -> Mo khoa VO HAN phut GitHub Actions!" -ForegroundColor Green
} else {
    Write-Host "[OK] Repo '$Owner/$Repo' da o che do PUBLIC (Unlimited phut/thang)." -ForegroundColor Green
}

# 2. Commit & push code cleanly without storing token in .git/config
git add -A
$status = git status --porcelain
if ($status) {
    git commit -m "Configure Public Repo Unlimited 24/7 Horizon 26.3 node"
}
git branch -M main

$RemoteUrl = "https://github.com/$Owner/$Repo.git"
$remotes = git remote
if ($remotes -contains "origin") {
    git remote set-url origin $RemoteUrl
} else {
    git remote add origin $RemoteUrl
}

$BasicAuth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("x-access-token:$Pat"))
Write-Host "[Git] Dang push code len $RemoteUrl ..." -ForegroundColor Yellow
git -c "http.extraheader=AUTHORIZATION: basic $BasicAuth" push -u origin main --force
if ($LASTEXITCODE -ne 0) { throw "Git push that bai. Kiem tra quyen Contents/repo cua GH_PAT." }
Write-Host "[OK] Push code thanh cong!" -ForegroundColor Green

# 3. Try setting optional Actions Variables automatically
function Set-GhVariable($Name, $Val) {
    if (-not $Val) { return }
    try {
        $b = @{ name = $Name; value = $Val } | ConvertTo-Json
        Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Owner/$Repo/actions/variables" -Headers $Headers -Body $b -ContentType "application/json" | Out-Null
    } catch {
        try {
            $b = @{ name = $Name; value = $Val } | ConvertTo-Json
            Invoke-RestMethod -Method Patch -Uri "https://api.github.com/repos/$Owner/$Repo/actions/variables/$Name" -Headers $Headers -Body $b -ContentType "application/json" | Out-Null
        } catch {}
    }
}
Set-GhVariable "SERVER_ENABLED" "true"
if ($OpPlayers) { Set-GhVariable "MC_OP_PLAYERS" $OpPlayers }

# 4. Check if the 3 Secrets are already configured; if so, skip browser prompt & auto-restart node!
$NeedSecretsPrompt = $true
try {
    $ExistingSecrets = Invoke-RestMethod -Method Get -Uri "https://api.github.com/repos/$Owner/$Repo/actions/secrets" -Headers $Headers
    $Names = @($ExistingSecrets.secrets | ForEach-Object { $_.name })
    if (($Names -contains "PLAYIT_SECRET") -and ($Names -contains "STATE_PASSPHRASE") -and ($Names -contains "GH_PAT")) {
        $NeedSecretsPrompt = $false
        Write-Host "[OK] Da phat hien du 3 Secrets (PLAYIT_SECRET, STATE_PASSPHRASE, GH_PAT) tren GitHub!" -ForegroundColor Green
    }
} catch {}

if ($NeedSecretsPrompt) {
    $SecretsUrl = "https://github.com/$Owner/$Repo/settings/secrets/actions"
    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Cyan
    Write-Host "BUOC CUOI: Bam 'New repository secret' them 3 bien tai trang sap mo:" -ForegroundColor Yellow
    Write-Host "  1. Name: PLAYIT_SECRET"
    Write-Host "     Secret: $Playit"
    Write-Host "  2. Name: STATE_PASSPHRASE"
    Write-Host "     Secret: $Passphrase"
    Write-Host "  3. Name: GH_PAT"
    Write-Host "     Secret: $Pat"
    Write-Host "==================================================================" -ForegroundColor Cyan
    Start-Process $SecretsUrl
    Read-Host "Sau khi luu xong 3 Secrets tren web, nhan ENTER de KHOI CHAY SERVER 24/7 NGAY"
}

# Cancel any previous in-progress runs before starting the updated runner
try {
    $ActiveRuns = Invoke-RestMethod -Method Get -Uri "https://api.github.com/repos/$Owner/$Repo/actions/runs?status=in_progress" -Headers $Headers
    foreach ($ar in $ActiveRuns.workflow_runs) {
        Write-Host "[GitHub] Dang dung Run cu #$($ar.run_number) de khoi dong ban cap nhat..." -ForegroundColor Yellow
        Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Owner/$Repo/actions/runs/$($ar.id)/cancel" -Headers $Headers | Out-Null
    }
    if ($ActiveRuns.workflow_runs.Count -gt 0) { Start-Sleep -Seconds 5 }
} catch {}

$DispatchBody = @{
    ref    = "main"
    inputs = @{
        action        = "start"
        cycle_minutes = "350"
    }
} | ConvertTo-Json

Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Owner/$Repo/actions/workflows/horizon-24-7.yml/dispatches" -Headers $Headers -Body $DispatchBody -ContentType "application/json"
Write-Host "[LIVE] Da kich hoat Horizon 24/7 Unlimited Node (350 phut moi chu ky - tu dong noi chuoi vo han)!" -ForegroundColor Green
Start-Process "https://github.com/$Owner/$Repo/actions"
