# ────────────────────────────────────────────────────────────
# homelab-agent-setup — Windows auto-update
# Runs via Scheduled Task every 6h.
# ────────────────────────────────────────────────────────────

$ErrorActionPreference = "Stop"
$RepoDir = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $RepoDir) { $RepoDir = Split-Path $PSScriptRoot -Parent }
$VersionFile = Join-Path $RepoDir "VERSION"
$StateFile = "$env:ProgramData\homelab\last-version"
$EnvFile = Join-Path $RepoDir "shared\influx.env"

function log($msg) { Write-Host "[homelab-update] $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg" }

# ── Load env ────────────────────────────────────────────────
if (Test-Path $EnvFile) {
    Get-Content $EnvFile | ForEach-Object {
        if ($_ -match '^\s*([^#=]+)=(.*)') {
            [Environment]::SetEnvironmentVariable($Matches[1].Trim(), $Matches[2].Trim(), "Process")
        }
    }
}
$HostTag = if ($env:HOST_TAG) { $env:HOST_TAG } else { $env:COMPUTERNAME }

# ── Pull latest ─────────────────────────────────────────────
log "Pulling latest from origin..."
Set-Location $RepoDir
try {
    $result = & git pull --ff-only origin main 2>&1
    log "git pull: $result"
} catch {
    log "ERROR: git pull failed — $_"
    exit 1
}

# ── Version check ───────────────────────────────────────────
$NewVersion = Get-Content $VersionFile -Raw | ForEach-Object { $_.Trim() }
$OldVersion = "unknown"
if (Test-Path $StateFile) {
    $OldVersion = Get-Content $StateFile -Raw | ForEach-Object { $_.Trim() }
}

if ($NewVersion -eq $OldVersion) {
    log "Version unchanged ($OldVersion) — nothing to do"
    exit 0
}
log "Version changed: $OldVersion → $NewVersion"

# ── Regenerate telegraf config ──────────────────────────────
$TelegrafConf = "C:\Program Files\Telegraf\telegraf.conf"
$TemplateFile = Join-Path $RepoDir "shared\telegraf.conf.template"

log "Regenerating $TelegrafConf..."
$Template = Get-Content $TemplateFile -Raw
$Config = $Template `
    -replace '\$\{INFLUX_URL\}', $env:INFLUX_URL `
    -replace '\$\{INFLUX_TOKEN\}', $env:INFLUX_TOKEN `
    -replace '\$\{INFLUX_ORG\}', $env:INFLUX_ORG `
    -replace '\$\{INFLUX_BUCKET\}', $env:INFLUX_BUCKET `
    -replace '\$\{HOST_TAG\}', $HostTag

$Config | Out-File -FilePath $TelegrafConf -Encoding ascii -Force

# ── Restart Telegraf ────────────────────────────────────────
log "Restarting Telegraf..."
Restart-Service Telegraf 2>$null
log "✓ Telegraf restarted"

# ── Tailscale check ─────────────────────────────────────────
try {
    $null = & tailscale status 2>$null
} catch {
    if ($env:TAILSCALE_AUTH_KEY) {
        log "Tailscale re-auth..."
        & tailscale up --authkey $env:TAILSCALE_AUTH_KEY --hostname $HostTag 2>$null
    }
}

# ── Track version ───────────────────────────────────────────
New-Item -ItemType Directory -Path (Split-Path $StateFile -Parent) -Force | Out-Null
$NewVersion | Out-File -FilePath $StateFile -Encoding ascii

log "✓ Update complete — running $NewVersion"
