# PowerShell 5.1+, Windows: launch the local Minecraft server manager.
$ErrorActionPreference = 'Stop'
$Python = (Get-Command python -ErrorAction Stop).Source
$Url = 'http://127.0.0.1:8765'
$Ready = $false
try {
    $Response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 2
    $Ready = $Response.Content -match 'Binbeo'
} catch {}
if (-not $Ready) {
    $Script = Join-Path $PSScriptRoot 'scripts\server_manager.py'
    Start-Process -FilePath $Python -ArgumentList @('"' + $Script + '"') -WorkingDirectory $PSScriptRoot -WindowStyle Hidden
    for ($Attempt = 0; $Attempt -lt 20; $Attempt++) {
        Start-Sleep -Milliseconds 500
        try {
            $Response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 2
            if ($Response.Content -match 'Binbeo') { $Ready = $true; break }
        } catch {}
    }
}
if (-not $Ready) { throw 'Khong mo duoc bang quan ly. Chay python scripts/server_manager.py de xem loi.' }
Start-Process $Url
