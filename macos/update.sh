#!/usr/bin/env bash
set -euo pipefail

# ────────────────────────────────────────────────────────────
# homelab-agent-setup — macOS auto-update
# Runs via launchd every 6h.
# ────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
VERSION_FILE="$REPO_DIR/VERSION"
STATE_FILE="$HOME/.homelab/last-version"
ENV_FILE="$REPO_DIR/shared/influx.env"
BREW="$(command -v brew)"

log() { echo "[homelab-update] $(date '+%Y-%m-%d %H:%M:%S') $*"; }

# ── Load config ──────────────────────────────────────────
if [[ -f "$ENV_FILE" ]]; then
  set -a; source "$ENV_FILE"; set +a
fi
HOST_TAG="${HOST_TAG:-$(scutil --get ComputerName 2>/dev/null || hostname)}"

# ── Pull latest ──────────────────────────────────────────
log "Pulling latest..."
cd "$REPO_DIR"
if ! git pull --ff-only origin main 2>&1; then
  log "ERROR: git pull failed"
  exit 1
fi

# ── Version check ────────────────────────────────────────
NEW_VERSION="$(cat "$VERSION_FILE")"
OLD_VERSION="unknown"
[[ -f "$STATE_FILE" ]] && OLD_VERSION="$(cat "$STATE_FILE")"

if [[ "$NEW_VERSION" == "$OLD_VERSION" ]]; then
  log "Version unchanged (${OLD_VERSION}) — nothing to do"
  exit 0
fi

log "Version changed: ${OLD_VERSION} → ${NEW_VERSION}"

# ── Regenerate telegraf config ───────────────────────────
TELEGRAF_CONF="$($BREW --prefix)/etc/telegraf.conf"
log "Regenerating $TELEGRAF_CONF..."
sed \
  -e "s|\${INFLUX_URL}|${INFLUX_URL:-CHANGEME}|g" \
  -e "s|\${INFLUX_TOKEN}|${INFLUX_TOKEN:-CHANGEME}|g" \
  -e "s|\${INFLUX_ORG}|${INFLUX_ORG:-homelab}|g" \
  -e "s|\${INFLUX_BUCKET}|${INFLUX_BUCKET:-telegraf}|g" \
  -e "s|\${HOST_TAG}|${HOST_TAG}|g" \
  "$REPO_DIR/shared/telegraf.conf.template" > "$TELEGRAF_CONF"

# ── Restart Telegraf ─────────────────────────────────────
log "Restarting Telegraf..."
$BREW services restart telegraf 2>/dev/null || true

# ── Tailscale check ──────────────────────────────────────
if command -v tailscale &>/dev/null && ! tailscale status &>/dev/null 2>&1; then
  if [[ -n "${TAILSCALE_AUTH_KEY:-}" ]]; then
    log "Tailscale re-auth..."
    tailscale up --authkey "$TAILSCALE_AUTH_KEY" --hostname "$HOST_TAG" 2>/dev/null || true
  fi
fi

# ── Track version ────────────────────────────────────────
mkdir -p "$(dirname "$STATE_FILE")"
echo "$NEW_VERSION" > "$STATE_FILE"

log "✓ Update complete — running ${NEW_VERSION}"
