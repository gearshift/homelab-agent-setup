#!/usr/bin/env bash
set -euo pipefail

# ────────────────────────────────────────────────────────────
# homelab-agent-setup — macOS bootstrap
# Run as the admin user. AI-agent-friendly: single shot, idempotent.
#
# Usage:
#   1. cp shared/influx.env.example shared/influx.env   # fill in real values
#   2. export TAILSCALE_AUTH_KEY=tskey-auth-...          # optional
#   3. ./macos/setup.sh
# ────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
ENV_FILE="$REPO_DIR/shared/influx.env"
VERSION_FILE="$REPO_DIR/VERSION"

# ── Load config ──────────────────────────────────────────
if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: $ENV_FILE not found. Copy influx.env.example → influx.env and fill in your values."
  exit 1
fi
set -a; source "$ENV_FILE"; set +a

HOST_TAG="${HOST_TAG:-$(scutil --get ComputerName 2>/dev/null || hostname)}"
TELEGRAF_VERSION="1.34.2"
ARCH="$(uname -m)"

echo "→ Bootstrapping host: ${HOST_TAG}"
echo "  OS: $(sw_vers -productName 2>/dev/null || echo 'macOS') $(sw_vers -productVersion 2>/dev/null || echo 'unknown')"
echo "  Arch: $ARCH"

# ── Map arch for Telegraf ────────────────────────────────
case "$ARCH" in
  x86_64) TELEGRAF_ARCH="amd64" ;;
  arm64)  TELEGRAF_ARCH="arm64" ;;
  *)      echo "ERROR: Unsupported arch: $ARCH"; exit 1 ;;
esac

# ── Ensure Homebrew ──────────────────────────────────────
if ! command -v brew &>/dev/null; then
  echo "→ Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  # Add to PATH for this session
  eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv 2>/dev/null)" || true
  echo "✓ Homebrew installed"
fi

BREW="$(command -v brew)"

# ══════════════════════════════════════════════════════════
# 1. Telegraf
# ══════════════════════════════════════════════════════════
if $BREW list telegraf &>/dev/null; then
  INSTALLED="$($BREW list --versions telegraf | awk '{print $2}')"
  echo "✓ Telegraf $INSTALLED already installed via Homebrew"
else
  echo "→ Installing Telegraf via Homebrew..."
  $BREW install telegraf
  echo "✓ Telegraf installed"
fi

# ── Config ───────────────────────────────────────────────
TELEGRAF_CONF="$($BREW --prefix)/etc/telegraf.conf"
echo "→ Writing $TELEGRAF_CONF..."
sed \
  -e "s|\${INFLUX_URL}|${INFLUX_URL}|g" \
  -e "s|\${INFLUX_TOKEN}|${INFLUX_TOKEN}|g" \
  -e "s|\${INFLUX_ORG}|${INFLUX_ORG}|g" \
  -e "s|\${INFLUX_BUCKET}|${INFLUX_BUCKET}|g" \
  -e "s|\${HOST_TAG}|${HOST_TAG}|g" \
  "$REPO_DIR/shared/telegraf.conf.template" > "$TELEGRAF_CONF"

# ══════════════════════════════════════════════════════════
# 2. Tailscale
# ══════════════════════════════════════════════════════════
if command -v tailscale &>/dev/null; then
  echo "✓ Tailscale already installed"
else
  echo "→ Installing Tailscale..."
  # Tailscale macOS app download
  curl -fsSL "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg" -o /tmp/tailscale.pkg
  sudo installer -pkg /tmp/tailscale.pkg -target / 2>/dev/null || \
    installer -pkg /tmp/tailscale.pkg -target /
  rm -f /tmp/tailscale.pkg
  echo "✓ Tailscale installed — you may need to approve the network extension in System Settings"
fi

# Auth
if tailscale status &>/dev/null 2>&1; then
  echo "✓ Tailscale already authenticated"
else
  if [[ -n "${TAILSCALE_AUTH_KEY:-}" ]]; then
    echo "→ Authenticating Tailscale (headless)..."
    sudo tailscale up --authkey "$TAILSCALE_AUTH_KEY" --hostname "$HOST_TAG" 2>/dev/null || \
      tailscale up --authkey "$TAILSCALE_AUTH_KEY" --hostname "$HOST_TAG"
  else
    echo "→ Authenticating Tailscale (opens browser)..."
    sudo tailscale up --hostname "$HOST_TAG" 2>/dev/null || \
      tailscale up --hostname "$HOST_TAG"
  fi
  echo "✓ Tailscale authenticated"
fi

# ══════════════════════════════════════════════════════════
# 3. NTP / time sync
# ══════════════════════════════════════════════════════════
echo "→ Ensuring time sync is enabled..."
sudo systemsetup -setusingnetworktime on 2>/dev/null || true
sudo sntp -sS time.apple.com 2>/dev/null || true
echo "✓ NTP configured"

# ══════════════════════════════════════════════════════════
# 4. Automatic updates
# ══════════════════════════════════════════════════════════
echo "→ Enabling automatic macOS updates..."
sudo softwareupdate --schedule on 2>/dev/null || true
# Enable auto-install of security updates
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate \
  AutomaticCheckEnabled -bool true 2>/dev/null || true
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate \
  AutomaticDownload -bool true 2>/dev/null || true
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate \
  AutomaticallyInstallMacOSUpdates -bool true 2>/dev/null || true
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate \
  CriticalUpdateInstall -bool true 2>/dev/null || true
sudo defaults write /Library/Preferences/com.apple.commerce \
  AutoUpdate -bool true 2>/dev/null || true
echo "✓ Auto-updates enabled"

# ══════════════════════════════════════════════════════════
# 5. SSH hardening (if remote login enabled)
# ══════════════════════════════════════════════════════════
SSHD_CONFIG="/etc/ssh/sshd_config"
if [[ -f "$SSHD_CONFIG" ]]; then
  echo "→ Hardening SSH..."
  sudo cp "$SSHD_CONFIG" "${SSHD_CONFIG}.bak.$(date +%s)" 2>/dev/null || true
  for setting in \
    "PermitRootLogin no" \
    "PasswordAuthentication no" \
    "PubkeyAuthentication yes" \
    "ChallengeResponseAuthentication no" \
    "X11Forwarding no" \
    "MaxAuthTries 3"
  do
    key="${setting%% *}"
    if grep -q "^${key} " "$SSHD_CONFIG" 2>/dev/null; then
      sudo sed -i '' "s/^${key} .*/${setting}/" "$SSHD_CONFIG" 2>/dev/null || \
        sudo sed -i "s/^${key} .*/${setting}/" "$SSHD_CONFIG"
    else
      echo "$setting" | sudo tee -a "$SSHD_CONFIG" >/dev/null
    fi
  done
  sudo launchctl kickstart -k system/com.openssh.sshd 2>/dev/null || true
  echo "✓ SSH hardened"
else
  echo "⚠ SSH not enabled — skipping SSH hardening"
fi

# ══════════════════════════════════════════════════════════
# 6. Firewall
# ══════════════════════════════════════════════════════════
echo "→ Enabling firewall..."
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --setglobalstate on 2>/dev/null || true
echo "✓ Firewall enabled"

# ══════════════════════════════════════════════════════════
# 7. Deploy key
# ══════════════════════════════════════════════════════════
DEPLOY_KEY="$HOME/.ssh/homelab_deploy_key"
if [[ ! -f "$DEPLOY_KEY" ]]; then
  echo "→ Generating deploy key..."
  mkdir -p "$HOME/.ssh"
  ssh-keygen -t ed25519 -C "homelab-agent-${HOST_TAG}" -f "$DEPLOY_KEY" -N "" -q

  if ! grep -q "IdentityFile $DEPLOY_KEY" "$HOME/.ssh/config" 2>/dev/null; then
    cat >> "$HOME/.ssh/config" <<SSHEOF

# homelab-agent — deploy key for auto-update git pulls
Host github.com
  IdentityFile $DEPLOY_KEY
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
SSHEOF
    chmod 600 "$HOME/.ssh/config"
  fi

  echo ""
  echo "  ╔══════════════════════════════════════════════════════════╗"
  echo "  ║  DEPLOY KEY — add to GitHub repo deploy keys:            ║"
  echo "  ║  https://github.com/gearshift/homelab-agent-setup/settings/keys"
  echo "  ╠══════════════════════════════════════════════════════════╣"
  cat "${DEPLOY_KEY}.pub"
  echo "  ╚══════════════════════════════════════════════════════════╝"
  echo ""
else
  echo "✓ Deploy key already exists at $DEPLOY_KEY"
fi

# ══════════════════════════════════════════════════════════
# 8. Auto-update (launchd)
# ══════════════════════════════════════════════════════════
echo "→ Setting up auto-update (every 6 hours)..."
LAUNCHD_PLIST="$HOME/Library/LaunchAgents/com.homelab.update.plist"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$LAUNCHD_PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.homelab.update</string>
    <key>ProgramArguments</key>
    <array>
        <string>${REPO_DIR}/macos/update.sh</string>
    </array>
    <key>StartInterval</key>
    <integer>21600</integer>
    <key>RunAtLoad</key>
    <false/>
    <key>EnvironmentVariables</key>
    <dict>
        <key>GIT_SSH_COMMAND</key>
        <string>ssh -o StrictHostKeyChecking=accept-new -i ${DEPLOY_KEY}</string>
        <key>PATH</key>
        <string>/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin</string>
    </dict>
</dict>
</plist>
PLISTEOF

launchctl unload "$LAUNCHD_PLIST" 2>/dev/null || true
launchctl load "$LAUNCHD_PLIST"
echo "✓ Auto-update launchd job installed"

# ══════════════════════════════════════════════════════════
# 9. Start Telegraf
# ══════════════════════════════════════════════════════════
echo "→ Starting Telegraf..."
$BREW services start telegraf 2>/dev/null || true
echo "✓ Telegraf started"

# ── Done ─────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  Bootstrap complete — ${HOST_TAG}"
echo ""
echo "  Telegraf:  $($BREW services list | grep telegraf | awk '{print $2}' || echo 'check brew services list')"
echo "  Tailscale: $(tailscale status &>/dev/null 2>&1 && echo 'connected' || echo 'check status')"
echo "  Metrics →  ${INFLUX_URL}  (bucket: ${INFLUX_BUCKET})"
echo ""
echo "  ⚠  Don't forget: add the deploy key to GitHub (printed above)"
echo "  ⚠  You may need to approve Tailscale network extension in System Settings"
echo "═══════════════════════════════════════════════════════════"
