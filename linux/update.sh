#!/usr/bin/env bash
set -euo pipefail

# ────────────────────────────────────────────────────────────
# homelab-agent-setup — Linux auto-update
# Runs via systemd timer every 6h. Pulls latest repo,
# regenerates config from templates, restarts services if needed.
# ────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
VERSION_FILE="$REPO_DIR/VERSION"
STATE_FILE="/var/lib/homelab-setup/last-version"
ENV_FILE="$REPO_DIR/shared/influx.env"

log() { echo "[homelab-update] $(date '+%Y-%m-%d %H:%M:%S') $*"; }

# ── Load config ──────────────────────────────────────────
if [[ -f "$ENV_FILE" ]]; then
  set -a; source "$ENV_FILE"; set +a
fi
HOST_TAG="${HOST_TAG:-$(hostname)}"

# ── Pull latest ──────────────────────────────────────────
log "Pulling latest from origin..."
cd "$REPO_DIR"
if ! git pull --ff-only origin main 2>&1; then
  log "ERROR: git pull failed — check deploy key and network"
  exit 1
fi

# ── Check if version changed ─────────────────────────────
NEW_VERSION="$(cat "$VERSION_FILE")"
OLD_VERSION="unknown"
[[ -f "$STATE_FILE" ]] && OLD_VERSION="$(cat "$STATE_FILE")"

if [[ "$NEW_VERSION" == "$OLD_VERSION" ]]; then
  log "Version unchanged (${OLD_VERSION}) — nothing to do"
  exit 0
fi

log "Version changed: ${OLD_VERSION} → ${NEW_VERSION}"

# ── Regenerate telegraf config ───────────────────────────
TELEGRAF_CONF="/etc/telegraf/telegraf.conf"
log "Regenerating $TELEGRAF_CONF..."
sed \
  -e "s|\${INFLUX_URL}|${INFLUX_URL:-CHANGEME}|g" \
  -e "s|\${INFLUX_TOKEN}|${INFLUX_TOKEN:-CHANGEME}|g" \
  -e "s|\${INFLUX_ORG}|${INFLUX_ORG:-homelab}|g" \
  -e "s|\${INFLUX_BUCKET}|${INFLUX_BUCKET:-telegraf}|g" \
  -e "s|\${HOST_TAG}|${HOST_TAG}|g" \
  "$REPO_DIR/shared/telegraf.conf.template" > "$TELEGRAF_CONF"

# ── Restart Telegraf ─────────────────────────────────────
if systemctl is-active --quiet telegraf; then
  log "Restarting Telegraf..."
  systemctl restart telegraf
  log "✓ Telegraf restarted"
else
  log "⚠ Telegraf not running — starting..."
  systemctl start telegraf 2>/dev/null || true
fi

# ── Restart Tailscale if it was updated ──────────────────
if systemctl is-active --quiet tailscaled; then
  if [[ -n "${TAILSCALE_AUTH_KEY:-}" ]] && ! tailscale status &>/dev/null; then
    log "Tailscale not authenticated — authenticating..."
    tailscale up --authkey "$TAILSCALE_AUTH_KEY" --hostname "$HOST_TAG"
  fi
fi

# ── Update version tracker ───────────────────────────────
mkdir -p "$(dirname "$STATE_FILE")"
echo "$NEW_VERSION" > "$STATE_FILE"

log "✓ Update complete — running ${NEW_VERSION}"
