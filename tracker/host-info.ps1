# Media Tracker - saves this computer's home-network details in .env so the
# app can wake it up (Wake-on-LAN) when it's asleep. Run by setup.bat and by
# the automatic updater; safe to run any time.

param([switch]$Quiet)
$ErrorActionPreference = "Stop"
$envPath = Join-Path $PSScriptRoot ".env"

function Set-EnvLine($text, $name, $value) {
    if ($text -match "(?m)^$name=.*$") { return [regex]::Replace($text, "(?m)^$name=.*$", "$name=$value") }
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`n" }
    return $text + "$name=$value`n"
}

try {
    $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -match '^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))' -and
            $_.PrefixOrigin -ne "WellKnown" -and
            $_.InterfaceAlias -notmatch 'vEthernet|WSL|Docker|Tailscale|Loopback'
        } | Sort-Object InterfaceMetric | Select-Object -First 1
    if (-not $ip) { if (-not $Quiet) { Write-Host "[!] No home-network address found for Wake-on-LAN" -ForegroundColor Yellow }; exit 0 }
    $nic = Get-NetAdapter -InterfaceIndex $ip.InterfaceIndex
    $mac = $nic.MacAddress

    # Broadcast address of the home network (e.g. 192.168.8.255).
    $bytes = [System.Net.IPAddress]::Parse($ip.IPAddress).GetAddressBytes()
    $maskBits = [uint32]0
    if ($ip.PrefixLength -gt 0) { $maskBits = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $ip.PrefixLength)) }
    $mask = [BitConverter]::GetBytes($maskBits); [Array]::Reverse($mask)
    $bcast = for ($i = 0; $i -lt 4; $i++) { $bytes[$i] -bor (255 -bxor $mask[$i]) }
    $broadcast = ($bcast -join ".")

    $text = if (Test-Path $envPath) { [IO.File]::ReadAllText($envPath) } else { "" }
    $new = Set-EnvLine $text "SERVER_MAC" $mac
    $new = Set-EnvLine $new "SERVER_LAN_IP" $ip.IPAddress
    $new = Set-EnvLine $new "SERVER_BROADCAST" $broadcast
    if ($new -ne $text) { [IO.File]::WriteAllText($envPath, $new, (New-Object Text.UTF8Encoding($false))) }

    # Let the network card wake the computer (needs admin; setup.bat has it).
    try { Set-NetAdapterPowerManagement -Name $nic.Name -WakeOnMagicPacket Enabled -ErrorAction Stop } catch {}
    try { & powercfg.exe /deviceenablewake "$($nic.InterfaceDescription)" 2>$null | Out-Null } catch {}

    if (-not $Quiet) { Write-Host "[ok] Wake-on-LAN: $($nic.Name) $mac ($($ip.IPAddress))" -ForegroundColor Green }
} catch {
    if (-not $Quiet) { Write-Host "[!] Couldn't save Wake-on-LAN details: $($_.Exception.Message)" -ForegroundColor Yellow }
}
