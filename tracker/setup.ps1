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

# --- 3b. Pick the port (kept in .env so updates never change it) ---------
$port = $null
$line = Select-String -Path $envPath -Pattern '^TRACKER_PORT=(\d+)' | Select-Object -First 1
if ($line) { $port = [int]$line.Matches[0].Groups[1].Value }
if (-not $port) {
    # Keep whatever port the tracker already runs on...
    $ErrorActionPreference = "Continue"
    $current = (docker port media-tracker 8080 2>$null | Select-Object -First 1)
    $ErrorActionPreference = "Stop"
    if ($current -match ':(\d+)\s*$') { $port = [int]$Matches[1] }
}
if (-not $port) {
    # ...otherwise 8080, or 8090 if something else (like AMP) already uses 8080.
    $port = 8080
    foreach ($try in 8080, 8090, 8091, 8092) {
        if (-not (Get-NetTCPConnection -LocalPort $try -State Listen -ErrorAction SilentlyContinue)) { $port = $try; break }
    }
}
if (-not $line) {
    $text = [IO.File]::ReadAllText($envPath)
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`n" }
    $text += "TRACKER_PORT=$port`n"
    [IO.File]::WriteAllText($envPath, $text, (New-Object Text.UTF8Encoding($false)))
}
Say "[ok] Using port $port (change TRACKER_PORT in .env if you need another)" "Green"

# --- 3c. Wake-on-LAN details (so the app can wake this computer) --------
& (Join-Path $PSScriptRoot "host-info.ps1")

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
        $r = Invoke-WebRequest -Uri "http://localhost:$port/health" -UseBasicParsing -TimeoutSec 3
        if ($r.StatusCode -eq 200) { $up = $true }
    } catch { Start-Sleep 2 }
}
if (-not $up) { Fail "The tracker didn't respond. Take a screenshot of this window and send it to Claude." }
Say "[ok] Tracker is running" "Green"

# --- 5. Let other devices reach it ---------------------------------------
if (Get-NetFirewallRule -DisplayName "Media Tracker" -ErrorAction SilentlyContinue) {
    Set-NetFirewallRule -DisplayName "Media Tracker" -LocalPort $port
} else {
    New-NetFirewallRule -DisplayName "Media Tracker" -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow | Out-Null
}
Say "[ok] Firewall allows port $port" "Green"
Say "[ok] Backups: every 24 hours in $PSScriptRoot\backups (restore-backup.bat to restore)" "Green"

# --- 5b. Automatic updates ----------------------------------------------
# Every 6 hours (while you're signed in, like Docker Desktop) Windows runs
# update-server.ps1, which installs a new tracker package if there is one.
try {
    $taskName = "Media Tracker updates"
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument (
        "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSScriptRoot\update-server.ps1`"")
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(10) `
        -RepetitionInterval (New-TimeSpan -Hours 6)
    $logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($trigger, $logon) `
        -Principal $principal -Settings $settings -Force | Out-Null
    Say "[ok] Automatic updates on (checks every 6 hours, log in update.log)" "Green"
} catch {
    Say "[!] Couldn't turn on automatic updates: $($_.Exception.Message)" "Yellow"
}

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
        if ($tsIp) { $addresses += "http://$($tsIp.Trim()):$port   (Tailscale - works anywhere)" }
    } catch {}
}
$lan = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -match '^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))' -and
        $_.PrefixOrigin -ne "WellKnown" -and
        $_.InterfaceAlias -notmatch 'vEthernet|WSL|Docker|Tailscale'
    } |
    Select-Object -ExpandProperty IPAddress
foreach ($ip in $lan) { $addresses += "http://$($ip):$port   (home network only)" }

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
if ($lan) {
    Say ""
    Say "Install the app on a phone or Fire TV (type this in the browser / Downloader):"
    Say "  http://$($lan | Select-Object -First 1):$port/app.apk" "Green"
}
Say "Test page: http://localhost:$port/docs"
Say ""
Say "Tip: in Docker Desktop > Settings > General, turn on"
Say "'Start Docker Desktop when you sign in' so it survives reboots."
Say ""
Read-Host "Press Enter to close"
