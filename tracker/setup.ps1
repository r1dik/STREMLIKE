# Media Tracker - one-click setup for Windows + Docker Desktop
# Started by setup.bat. Safe to run again: it keeps your existing passwords.

$ErrorActionPreference = "Stop"
Set-Location -LiteralPath $PSScriptRoot

function Say($msg, $color = "White") { Write-Host $msg -ForegroundColor $color }
function Fail($msg) {
    Write-Host ""
    Say "PROBLEM: $msg" "Red"
    Write-Host ""
    Read-Host "Press Enter to close"
    exit 1
}

# --- 1. Run as administrator (needed for the firewall rule) ---------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`""
    )
    exit
}

Say ""
Say "=== Media Tracker setup ===" "Cyan"
Say ""

# --- 2. Make sure Docker is running --------------------------------------
function DockerReady {
    try { docker info *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail "Docker isn't installed. Install Docker Desktop from docker.com, restart, then run setup again."
}

if (-not (DockerReady)) {
    Say "Starting Docker Desktop (this can take a minute)..." "Yellow"
    $dd = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
    if (Test-Path $dd) { Start-Process $dd }
    $waited = 0
    while (-not (DockerReady) -and $waited -lt 180) { Start-Sleep 5; $waited += 5 }
    if (-not (DockerReady)) {
        Fail "Docker Desktop didn't start. Open it yourself, wait until it says 'Engine running', then run setup again."
    }
}
Say "[ok] Docker is running" "Green"

# --- 3. Create .env with random secrets (only the first time) ------------
function NewSecret {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return -join ($bytes | ForEach-Object { $_.ToString("x2") })
}

$envPath = Join-Path $PSScriptRoot ".env"
$token = $null
if (Test-Path $envPath) {
    $line = Select-String -Path $envPath -Pattern '^API_TOKEN=(.+)$' | Select-Object -First 1
    if ($line) { $token = $line.Matches[0].Groups[1].Value.Trim() }
}

if ($token -and $token.Length -ge 16) {
    Say "[ok] Using your existing settings" "Green"
} else {
    $token = NewSecret
    $dbPass = NewSecret
    $content = "API_TOKEN=$token`nPOSTGRES_PASSWORD=$dbPass`n"
    # UTF-8 without BOM so Docker reads it correctly
    [IO.File]::WriteAllText($envPath, $content, (New-Object Text.UTF8Encoding($false)))
    Say "[ok] Created passwords" "Green"
}

# --- 4. Build and start --------------------------------------------------
Say "Building and starting the tracker (first time takes a few minutes)..." "Yellow"
$ErrorActionPreference = "Continue"   # docker prints progress on stderr; don't treat it as failure
docker compose up -d --build
$code = $LASTEXITCODE
$ErrorActionPreference = "Stop"
if ($code -ne 0) { Fail "Docker couldn't start the tracker. Take a screenshot of this window and send it to Claude." }

Say "Waiting for it to come online..." "Yellow"
$up = $false
for ($i = 0; $i -lt 30 -and -not $up; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:8090/health" -UseBasicParsing -TimeoutSec 3
        if ($r.StatusCode -eq 200) { $up = $true }
    } catch { Start-Sleep 2 }
}
if (-not $up) { Fail "The tracker didn't respond. Take a screenshot of this window and send it to Claude." }
Say "[ok] Tracker is running" "Green"

# --- 5. Let other devices reach it ---------------------------------------
if (-not (Get-NetFirewallRule -DisplayName "Media Tracker" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName "Media Tracker" -Direction Inbound -Protocol TCP -LocalPort 8090 -Action Allow | Out-Null
} else {
    Get-NetFirewallRule -DisplayName "Media Tracker" | Get-NetFirewallPortFilter | Set-NetFirewallPortFilter -LocalPort 8090
}
Say "[ok] Firewall allows port 8090" "Green"

# --- 6. Show what the app needs ------------------------------------------
$addresses = @()
$ts = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $ts) {
    $tsPath = Join-Path $env:ProgramFiles "Tailscale\tailscale.exe"
    if (Test-Path $tsPath) { $ts = $tsPath }
}
if ($ts) {
    try {
        $tsIp = (& $ts ip -4 2>$null | Select-Object -First 1)
        if ($tsIp) { $addresses += "http://$($tsIp.Trim()):8090   (Tailscale - works anywhere)" }
    } catch {}
}
$lan = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -match '^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))' -and
        $_.PrefixOrigin -ne "WellKnown" -and
        $_.InterfaceAlias -notmatch 'vEthernet|WSL|Docker|Tailscale'
    } |
    Select-Object -ExpandProperty IPAddress
foreach ($ip in $lan) { $addresses += "http://$($ip):8090   (home network only)" }

try { Set-Clipboard -Value $token } catch {}

Say ""
Say "==============================================" "Cyan"
Say "  ALL DONE - your tracker is running" "Cyan"
Say "==============================================" "Cyan"
Say ""
Say "Server address for your app:"
foreach ($a in $addresses) { Say "  $a" "Green" }
Say ""
Say "API token (already copied to your clipboard):"
Say "  $token" "Green"
Say ""
Say "It's also saved in the .env file in this folder."
Say "Test page: http://localhost:8090/docs"
Say ""
Say "Tip: in Docker Desktop > Settings > General, turn on"
Say "'Start Docker Desktop when you sign in' so it survives reboots."
Say ""
Read-Host "Press Enter to close"
