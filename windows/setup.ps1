# ────────────────────────────────────────────────────────────
# homelab-agent-setup — Windows bootstrap
# Run as Administrator. AI-agent-friendly: single shot, idempotent.
#
# Usage:
#   1. Copy shared/influx.env.example → shared/influx.env, fill in values
#   2. $env:TAILSCALE_AUTH_KEY = "tskey-auth-..."  (optional)
#   3. .\windows\setup.ps1
# ────────────────────────────────────────────────────────────

param(
    [string]$InfluxEnvFile = "$PSScriptRoot\..\shared\influx.env",
    [string]$HostTag = $env:HOST_TAG
)

$ErrorActionPreference = "Stop"
$ScriptDir = $PSScriptRoot
$RepoDir = Split-Path $ScriptDir -Parent
$VersionFile = Join-Path $RepoDir "VERSION"

# ── Load env file ──────────────────────────────────────────
if (-not (Test-Path $InfluxEnvFile)) {
    Write-Error "ERROR: $InfluxEnvFile not found. Copy influx.env.example -> influx.env and fill in values."
    exit 1
}
Get-Content $InfluxEnvFile | ForEach-Object {
    if ($_ -match '^\s*([^#=]+)=(.*)') {
        $key = $Matches[1].Trim()
        $val = $Matches[2].Trim()
        [Environment]::SetEnvironmentVariable($key, $val, "Process")
    }
}

if (-not $HostTag) { $HostTag = $env:COMPUTERNAME }
$InfluxUrl = $env:INFLUX_URL
$InfluxToken = $env:INFLUX_TOKEN
$InfluxOrg = $env:INFLUX_ORG
$InfluxBucket = $env:INFLUX_BUCKET
$TailscaleAuthKey = $env:TAILSCALE_AUTH_KEY

Write-Host "→ Bootstrapping host: $HostTag" -ForegroundColor Cyan
Write-Host "  OS: Windows $(Get-CimInstance Win32_OperatingSystem | Select-Object -ExpandProperty Caption)"

# ── Ensure running as Admin ────────────────────────────────
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")
if (-not $isAdmin) {
    Write-Error "Must run as Administrator. Right-click PowerShell → Run as Administrator."
    exit 1
}

# ══════════════════════════════════════════════════════════
# 1. Telegraf
# ══════════════════════════════════════════════════════════
$TelegrafVersion = "1.34.2"
$TelegrafExe = "C:\Program Files\Telegraf\telegraf.exe"
$TelegrafConf = "C:\Program Files\Telegraf\telegraf.conf"

if (Test-Path $TelegrafExe) {
    Write-Host "✓ Telegraf already installed" -ForegroundColor Green
} else {
    Write-Host "→ Installing Telegraf $TelegrafVersion..." -ForegroundColor Yellow
    $url = "https://dl.influxdata.com/telegraf/releases/telegraf-${TelegrafVersion}_windows_amd64.zip"
    $zip = "$env:TEMP\telegraf.zip"
    $extract = "$env:TEMP\telegraf_install"

    Invoke-WebRequest -Uri $url -OutFile $zip
    Expand-Archive -Path $zip -DestinationPath $extract -Force

    # Move to Program Files
    New-Item -ItemType Directory -Path "C:\Program Files\Telegraf" -Force | Out-Null
    Copy-Item -Path "$extract\telegraf-${TelegrafVersion}\*" -Destination "C:\Program Files\Telegraf" -Recurse -Force

    # Install as Windows service
    & "C:\Program Files\Telegraf\telegraf.exe" --service install 2>$null
    Remove-Item $zip, $extract -Recurse -Force
    Write-Host "✓ Telegraf installed" -ForegroundColor Green
}

# ── Write config from template ─────────────────────────────
Write-Host "→ Writing telegraf configuration..." -ForegroundColor Yellow
$TemplateFile = Join-Path $RepoDir "shared\telegraf.conf.template"
$Template = Get-Content $TemplateFile -Raw

$Config = $Template
    -replace '\$\{INFLUX_URL\}', $InfluxUrl
$Config = $Config `
    -replace '\$\{INFLUX_TOKEN\}', $InfluxToken `
    -replace '\$\{INFLUX_ORG\}', $InfluxOrg `
    -replace '\$\{INFLUX_BUCKET\}', $InfluxBucket `
    -replace '\$\{HOST_TAG\}', $HostTag

$Config | Out-File -FilePath $TelegrafConf -Encoding ascii -Force
Write-Host "✓ Config written" -ForegroundColor Green

# ══════════════════════════════════════════════════════════
# 2. Tailscale
# ══════════════════════════════════════════════════════════
if (Get-Command tailscale -ErrorAction SilentlyContinue) {
    Write-Host "✓ Tailscale already installed" -ForegroundColor Green
} else {
    Write-Host "→ Installing Tailscale via winget..." -ForegroundColor Yellow
    winget install --id Tailscale.Tailscale --accept-source-agreements --accept-package-agreements 2>$null

    # If winget not available, fall back to direct download
    if (-not (Get-Command tailscale -ErrorAction SilentlyContinue)) {
        Write-Host "→ winget not available — downloading Tailscale MSI..." -ForegroundColor Yellow
        $msi = "$env:TEMP\tailscale.msi"
        Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest.msi" -OutFile $msi
        Start-Process msiexec.exe -Wait -ArgumentList "/i `"$msi`" /quiet /norestart"
        Remove-Item $msi
    }
    Write-Host "✓ Tailscale installed" -ForegroundColor Green
}

# Auth
try {
    $null = & tailscale status 2>$null
    Write-Host "✓ Tailscale already authenticated" -ForegroundColor Green
} catch {
    if ($TailscaleAuthKey) {
        Write-Host "→ Authenticating Tailscale (headless)..." -ForegroundColor Yellow
        & tailscale up --authkey $TailscaleAuthKey --hostname $HostTag
    } else {
        Write-Host "→ Authenticating Tailscale (opens browser)..." -ForegroundColor Yellow
        & tailscale up --hostname $HostTag
    }
    Write-Host "✓ Tailscale authenticated" -ForegroundColor Green
}

# ══════════════════════════════════════════════════════════
# 3. NTP / Windows Time
# ══════════════════════════════════════════════════════════
Write-Host "→ Configuring Windows Time service..." -ForegroundColor Yellow
w32tm /config /manualpeerlist:"time.windows.com" /syncfromflags:manual /reliable:yes /update 2>$null
Restart-Service w32time 2>$null
w32tm /resync 2>$null
Write-Host "✓ Windows Time configured" -ForegroundColor Green

# ══════════════════════════════════════════════════════════
# 4. Windows Update (auto-install)
# ══════════════════════════════════════════════════════════
Write-Host "→ Enabling automatic Windows updates..." -ForegroundColor Yellow
# Set Windows Update to auto-download and install
$UpdateSvc = New-Object -ComObject "Microsoft.Update.AutoUpdate"
$Settings = $UpdateSvc.Settings
$Settings.NotificationLevel = 4  # Auto download and schedule install
$Settings.ScheduledInstallDay = 0  # Every day
$Settings.ScheduledInstallTime = 3  # 3:00 AM
$Settings.Save() 2>$null
Write-Host "✓ Windows Update set to auto-install" -ForegroundColor Green

# ══════════════════════════════════════════════════════════
# 5. Windows Firewall — allow remote management
# ══════════════════════════════════════════════════════════
Write-Host "→ Ensuring firewall is enabled..." -ForegroundColor Yellow
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled True 2>$null
Write-Host "✓ Firewall enabled" -ForegroundColor Green

# ══════════════════════════════════════════════════════════
# 6. Deploy key
# ══════════════════════════════════════════════════════════
$SshDir = "$env:USERPROFILE\.ssh"
$DeployKey = "$SshDir\homelab_deploy_key"

if (-not (Test-Path $DeployKey)) {
    Write-Host "→ Generating deploy key..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $SshDir -Force | Out-Null

    # Use ssh-keygen (available in Windows 10 1809+)
    & ssh-keygen -t ed25519 -C "homelab-agent-$HostTag" -f $DeployKey -N '""' 2>$null

    # Add to SSH config
    $SshConfig = "$SshDir\config"
    if (-not (Select-String -Path $SshConfig -Pattern "IdentityFile $DeployKey" -ErrorAction SilentlyContinue)) {
        Add-Content $SshConfig "`n# homelab-agent — deploy key for auto-update git pulls"
        Add-Content $SshConfig "Host github.com"
        Add-Content $SshConfig "  IdentityFile $DeployKey"
        Add-Content $SshConfig "  IdentitiesOnly yes"
        Add-Content $SshConfig "  StrictHostKeyChecking accept-new`n"
    }

    Write-Host "" -ForegroundColor Yellow
    Write-Host "  ╔══════════════════════════════════════════════════════════╗" -ForegroundColor Yellow
    Write-Host "  ║  DEPLOY KEY — add to GitHub repo deploy keys:            ║" -ForegroundColor Yellow
    Write-Host "  ║  https://github.com/gearshift/homelab-agent-setup/settings/keys" -ForegroundColor Yellow
    Write-Host "  ╠══════════════════════════════════════════════════════════╣" -ForegroundColor Yellow
    Write-Host ""
    Get-Content "${DeployKey}.pub"
    Write-Host ""
    Write-Host "  ╚══════════════════════════════════════════════════════════╝" -ForegroundColor Yellow
    Write-Host ""
} else {
    Write-Host "✓ Deploy key already exists" -ForegroundColor Green
}

# ══════════════════════════════════════════════════════════
# 7. Auto-update — Scheduled Task (every 6h)
# ══════════════════════════════════════════════════════════
Write-Host "→ Creating Scheduled Task for auto-update (every 6h)..." -ForegroundColor Yellow

$UpdateScript = Join-Path $RepoDir "windows\update.ps1"

$Action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$UpdateScript`""
$Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration ([TimeSpan]::MaxValue)
$Principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

# Remove existing task if present
Unregister-ScheduledTask -TaskName "homelab-agent-update" -Confirm:$false -ErrorAction SilentlyContinue

Register-ScheduledTask -TaskName "homelab-agent-update" `
    -Action $Action -Trigger $Trigger -Principal $Principal -Settings $Settings `
    -Description "Updates homelab-agent-setup from GitHub and restarts services"

Write-Host "✓ Scheduled Task created (runs every 6h)" -ForegroundColor Green

# ══════════════════════════════════════════════════════════
# 8. Start Telegraf service
# ══════════════════════════════════════════════════════════
Write-Host "→ Starting Telegraf service..." -ForegroundColor Yellow
Start-Service Telegraf 2>$null
Set-Service Telegraf -StartupType Automatic

$svc = Get-Service Telegraf -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
    Write-Host "✓ Telegraf running" -ForegroundColor Green
} else {
    Write-Host "⚠ Telegraf may not have started. Check: Get-Service Telegraf" -ForegroundColor Yellow
}

# ── Done ─────────────────────────────────────────────────
Write-Host ""
Write-Host "═══════════════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  Bootstrap complete — $HostTag"
Write-Host ""
Write-Host "  Telegraf:  $(Get-Service Telegraf -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Status)"
try { & tailscale status | Select-Object -First 1 } catch { Write-Host "  Tailscale: check manually" }
Write-Host "  Metrics →  $InfluxUrl  (bucket: $InfluxBucket)"
Write-Host ""
Write-Host "  ⚠  Don't forget: add the deploy key to GitHub (printed above)" -ForegroundColor Yellow
Write-Host "═══════════════════════════════════════════════════════════" -ForegroundColor Cyan
