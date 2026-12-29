#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"

$NonInteractive = if ($env:NON_INTERACTIVE) { $env:NON_INTERACTIVE } else { "0" }
$ZbxServerIP    = if ($env:ZBX_SERVER_IP)   { $env:ZBX_SERVER_IP }   else { "10.10.10.178" }
$AgentHostname  = if ($env:AGENT_HOSTNAME)  { $env:AGENT_HOSTNAME }  else { $env:COMPUTERNAME }
$ListenPort     = if ($env:LISTEN_PORT)     { $env:LISTEN_PORT }     else { "10050" }

if ($NonInteractive -ne "1") {
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  Zabbix 7.0 LTS Agent 2 Auto-Installer (Windows)" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan

    $inputSrv = Read-Host "1. Zabbix Server IP [$ZbxServerIP]"
    if (-not [string]::IsNullOrWhiteSpace($inputSrv)) { $ZbxServerIP = $inputSrv }

    $inputHost = Read-Host "2. Windows Agent Host name [$AgentHostname]"
    if (-not [string]::IsNullOrWhiteSpace($inputHost)) { $AgentHostname = $inputHost }
}

Write-Host "[STEP 1/4] Downloading Zabbix 7.0 LTS Agent 2 MSI..." -ForegroundColor Yellow
$MsiPath = $null
$CleanupMsi = $false

$LocalMsi = Get-ChildItem -Path "$env:USERPROFILE\Downloads", "$env:TEMP" -Filter "zabbix_agent2-7.0*-windows-amd64-openssl.msi" -ErrorAction SilentlyContinue |
    Where-Object { $_.Length -gt 5MB } |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1

if ($LocalMsi) {
    $MsiPath = $LocalMsi.FullName
} else {
    $FoundUrl  = $null
    $FoundFile = $null
    for ($patch = 40; $patch -ge 30; $patch--) {
        $ver  = "7.0.$patch"
        $file = "zabbix_agent2-$ver-windows-amd64-openssl.msi"
        $url  = "https://cdn.zabbix.com/zabbix/binaries/stable/7.0/$ver/$file"
        $status = & curl.exe -s -L --ssl-no-revoke -I -o NUL -w "%{http_code}" -A "Mozilla/5.0" "$url"
        if ($status -eq "200") {
            $FoundUrl  = $url
            $FoundFile = $file
            break
        }
    }
    if ($FoundUrl) {
        $MsiPath = "$env:TEMP\$FoundFile"
        $TempPart = "$MsiPath.part"
        $CleanupMsi = $true
        & curl.exe -fsS -L --ssl-no-revoke -A "Mozilla/5.0" "$FoundUrl" -o "$TempPart"
        if ((Test-Path $TempPart) -and ((Get-Item $TempPart).Length -gt 5MB)) {
            Move-Item -Path $TempPart -Destination $MsiPath -Force
        } else {
            Remove-Item -Path $TempPart -Force -ErrorAction SilentlyContinue
        }
    }
}

if (-not $MsiPath -or -not (Test-Path $MsiPath)) {
    throw "Failed to download Zabbix Agent 2 MSI installer."
}

Write-Host "[STEP 2/4] Installing Zabbix Agent 2..." -ForegroundColor Yellow
$MsiArgs = @(
    "/i", "`"$MsiPath`"", "/qn", "/norestart",
    "LOGTYPE=file", "LOGFILE=`"C:\Program Files\Zabbix Agent 2\zabbix_agent2.log`"",
    "SERVER=$ZbxServerIP", "SERVERACTIVE=$ZbxServerIP",
    "HOSTNAME=`"$AgentHostname`"", "LISTENPORT=$ListenPort", "ENABLEPATH=1"
)
$Process = Start-Process -FilePath "msiexec.exe" -ArgumentList $MsiArgs -Wait -PassThru
if ($Process.ExitCode -ne 0 -and $Process.ExitCode -ne 3010) {
    throw "MSI installation failed (Exit Code: $($Process.ExitCode))"
}

Write-Host "[STEP 3/4] Opening Firewall Port $ListenPort/TCP..." -ForegroundColor Yellow
if (-not (Get-NetFirewallRule -DisplayName "Zabbix Agent" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName "Zabbix Agent" -Direction Inbound -Protocol TCP -LocalPort $ListenPort -Action Allow | Out-Null
}

Write-Host "[STEP 4/4] Starting Zabbix Agent 2 Service..." -ForegroundColor Yellow
Start-Service -Name "Zabbix Agent 2" -ErrorAction SilentlyContinue
if ($CleanupMsi -and (Test-Path $MsiPath)) { Remove-Item -Path $MsiPath -Force -ErrorAction SilentlyContinue }

Write-Host "[DONE] Windows Agent 2 ($AgentHostname) Installed & Running!" -ForegroundColor Green
