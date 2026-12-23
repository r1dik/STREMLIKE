# AIOStreams - one-click setup and update for Windows + Docker Desktop.
# Safe to run again any time: it keeps your settings and pulls the newest version.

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
Say "=== AIOStreams setup ===" "Cyan"
Say ""

# --- 2. Make sure Docker is running --------------------------------------
function DockerReady {
    # Docker prints warnings on stderr even when it's fine; only the exit code counts.
    $ErrorActionPreference = "Continue"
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

# --- 3. Work out this server's address -----------------------------------
$tsIp = $null
$ts = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $ts) {
    $tsPath = Join-Path $env:ProgramFiles "Tailscale\tailscale.exe"
    if (Test-Path $tsPath) { $ts = $tsPath }
}
if ($ts) {
    try { $tsIp = (& $ts ip -4 2>$null | Select-Object -First 1) } catch {}
    if ($tsIp) { $tsIp = $tsIp.Trim() }
}
$lanIp = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -match '^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))' -and
        $_.PrefixOrigin -ne "WellKnown" -and
        $_.InterfaceAlias -notmatch 'vEthernet|WSL|Docker|Tailscale'
    } | Select-Object -ExpandProperty IPAddress -First 1

# --- 4. Create .env the first time ---------------------------------------
function NewHex($bytes) {
    $b = New-Object byte[] $bytes
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    return -join ($b | ForEach-Object { $_.ToString("x2") })
}
function ReadEnv($name) {
    if (-not (Test-Path ".env")) { return $null }
    $line = Select-String -Path ".env" -Pattern "^$name=(.*)$" | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
    return $null
}

if (Test-Path ".env") {
    Say "[ok] Using your existing settings (.env)" "Green"
} else {
    $host_ = if ($tsIp) { $tsIp } elseif ($lanIp) { $lanIp } else { "localhost" }
    $baseUrl = "http://$($host_):3000"
    $password = (NewHex 9)
    $content = @(
        "# AIOStreams settings (made by setup.bat). See .env.example for notes.",
        "BASE_URL=$baseUrl",
        "# NEVER change SECRET_KEY after the first start.",
        "SECRET_KEY=$(NewHex 32)",
        "DATABASE_URI=sqlite://./data/db.sqlite",
        "AIOSTREAMS_AUTH=admin:$password"
    ) -join "`n"
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot ".env"), $content + "`n", (New-Object Text.UTF8Encoding($false)))
    Say "[ok] Created settings (address: $baseUrl)" "Green"
}
New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot "data") | Out-Null

# --- 5. Download the newest version and start ----------------------------
$ErrorActionPreference = "Continue"   # docker prints progress on stderr
Say "Downloading the newest AIOStreams (first time takes a few minutes)..." "Yellow"
docker compose pull
docker compose up -d
$code = $LASTEXITCODE
$ErrorActionPreference = "Stop"
if ($code -ne 0) { Fail "Docker couldn't start AIOStreams. Take a screenshot of this window and send it to Claude." }

Say "Waiting for it to come online..." "Yellow"
$up = $false
for ($i = 0; $i -lt 60 -and -not $up; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:3000/stremio/configure" -UseBasicParsing -TimeoutSec 3
        if ($r.StatusCode -eq 200) { $up = $true }
    } catch { Start-Sleep 2 }
}
if (-not $up) { Fail "AIOStreams didn't respond. Run 'docker logs aiostreams' or send a screenshot to Claude." }
Say "[ok] AIOStreams is running" "Green"

# --- 6. Let other devices reach it ---------------------------------------
if (-not (Get-NetFirewallRule -DisplayName "AIOStreams" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName "AIOStreams" -Direction Inbound -Protocol TCP -LocalPort 3000 -Action Allow | Out-Null
}
Say "[ok] Firewall allows port 3000" "Green"

# --- 7. What to do next --------------------------------------------------
$base = ReadEnv "BASE_URL"
$auth = ReadEnv "AIOSTREAMS_AUTH"
Say ""
Say "==============================================" "Cyan"
Say "  ALL DONE - AIOStreams is running" "Cyan"
Say "==============================================" "Cyan"
Say ""
Say "1. Open this page and set up your debrid services and scrapers:"
Say "     $base/stremio/configure" "Green"
Say "2. Click Install / Copy link at the end, and paste that manifest link into"
Say "   Stream Player (Settings > Addons). Remove the old AIOStreams link."
Say ""
if ($auth) {
    Say "Dashboard login (also saved in the .env file):"
    Say "     $($auth.Replace(':', '  /  '))" "Green"
    Say ""
}
Say "Other addresses for this server:"
if ($tsIp) { Say "     http://$($tsIp):3000   (Tailscale - works anywhere)" }
if ($lanIp) { Say "     http://$($lanIp):3000   (home network only)" }
Say ""
Say "To update later, just run setup.bat again."
Say ""
Try { Start-Process "$base/stremio/configure" } Catch {}
Read-Host "Press Enter to close"
