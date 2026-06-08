#!/usr/bin/env bash
set -euo pipefail

# ────────────────────────────────────────────────────────────
# homelab-agent-setup — Linux bootstrap
# Run as root (or with sudo). AI-agent-friendly: single shot, idempotent where possible.
#
# Usage:
#   1. cp shared/influx.env.example shared/influx.env   # fill in real values
#   2. export TAILSCALE_AUTH_KEY=tskey-auth-...          # optional: headless auth
#   3. sudo ./linux/setup.sh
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

# Defaults
HOST_TAG="${HOST_TAG:-$(hostname)}"
TELEGRAF_VERSION="1.34.2"
ARCH="$(uname -m)"

echo "→ Bootstrapping host: ${HOST_TAG}"
echo "  OS: $(. /etc/os-release && echo "$PRETTY_NAME")"
echo "  Arch: $ARCH"

# ── Detect distro ────────────────────────────────────────
if command -v apt-get &>/dev/null; then
  PKG_MGR="apt"
elif command -v dnf &>/dev/null; then
  PKG_MGR="dnf"
elif command -v yum &>/dev/null; then
  PKG_MGR="yum"
elif command -v zypper &>/dev/null; then
  PKG_MGR="zypper"
else
  echo "ERROR: Unsupported package manager. Supported: apt, dnf, yum, zypper"
  exit 1
fi

# ── Ensure curl ──────────────────────────────────────────
if ! command -v curl &>/dev/null; then
  echo "→ Installing curl..."
  case $PKG_MGR in
    apt) apt-get update -qq && apt-get install -y -qq curl ;;
    dnf) dnf install -y curl ;;
    yum) yum install -y curl ;;
    zypper) zypper install -y curl ;;
  esac
fi

# ── Map arch for Telegraf packages ───────────────────────
case "$ARCH" in
  x86_64)  TELEGRAF_ARCH="amd64" ;;
  aarch64) TELEGRAF_ARCH="arm64" ;;
  armv7l)  TELEGRAF_ARCH="armhf" ;;
  *)       echo "ERROR: Unsupported arch: $ARCH"; exit 1 ;;
esac

# ══════════════════════════════════════════════════════════
# 1. Telegraf
# ══════════════════════════════════════════════════════════
if command -v telegraf &>/dev/null && telegraf --version 2>/dev/null | grep -q "$TELEGRAF_VERSION"; then
  echo "✓ Telegraf $TELEGRAF_VERSION already installed"
else
  echo "→ Installing Telegraf $TELEGRAF_VERSION..."
  case $PKG_MGR in
    apt|dnf|yum|zypper)
      curl -sL "https://dl.influxdata.com/telegraf/releases/telegraf_${TELEGRAF_VERSION}-1_${TELEGRAF_ARCH}.deb" \
        -o /tmp/telegraf.deb
      dpkg -i /tmp/telegraf.deb 2>/dev/null || apt-get install -y -f 2>/dev/null || true
      rm -f /tmp/telegraf.deb
      ;;
  esac
  echo "✓ Telegraf installed"
fi

# ── Generate telegraf config ─────────────────────────────
TELEGRAF_CONF="/etc/telegraf/telegraf.conf"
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
  curl -fsSL https://tailscale.com/install.sh | sh
  echo "✓ Tailscale installed"
fi

# Auth
if tailscale status &>/dev/null; then
  echo "✓ Tailscale already authenticated as $(tailscale whois "$(hostname)" 2>/dev/null | head -1 || echo 'this node')"
else
  if [[ -n "${TAILSCALE_AUTH_KEY:-}" ]]; then
    echo "→ Authenticating Tailscale (headless, pre-auth key)..."
    tailscale up --authkey "$TAILSCALE_AUTH_KEY" --hostname "$HOST_TAG"
    echo "✓ Tailscale authenticated"
  else
    echo "→ Authenticating Tailscale (interactive — opening browser)..."
    tailscale up --hostname "$HOST_TAG"
    echo "✓ Tailscale authenticated"
  fi
fi

# ══════════════════════════════════════════════════════════
# 3. NTP / time sync
# ══════════════════════════════════════════════════════════
if command -v chronyd &>/dev/null; then
  echo "✓ chrony already installed"
elif command -v ntpd &>/dev/null; then
  echo "✓ ntpd already installed"
else
  echo "→ Installing chrony..."
  case $PKG_MGR in
    apt) apt-get install -y -qq chrony ;;
    dnf|yum) $PKG_MGR install -y chrony ;;
    zypper) zypper install -y chrony ;;
  esac
  systemctl enable --now chronyd 2>/dev/null || systemctl enable --now chrony 2>/dev/null || true
  echo "✓ chrony installed and running"
fi

# ══════════════════════════════════════════════════════════
# 4. Automatic security updates
# ══════════════════════════════════════════════════════════
if dpkg -l unattended-upgrades &>/dev/null 2>&1; then
  echo "✓ unattended-upgrades already installed"
else
  case $PKG_MGR in
    apt)
      echo "→ Enabling unattended-upgrades..."
      apt-get install -y -qq unattended-upgrades
      cat > /etc/apt/apt.conf.d/20auto-upgrades <<'APTEOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::AutocleanInterval "7";
APT::Periodic::Unattended-Upgrade "1";
APTEOF
      echo "✓ unattended-upgrades enabled"
      ;;
    dnf|yum)
      echo "→ Enabling dnf-automatic..."
      $PKG_MGR install -y dnf-automatic
      sed -i 's/apply_updates = no/apply_updates = yes/' /etc/dnf/automatic.conf 2>/dev/null || true
      systemctl enable --now dnf-automatic.timer 2>/dev/null || true
      echo "✓ dnf-automatic enabled"
      ;;
    zypper)
      echo "→ Enabling zypper auto-updates..."
      zypper install -y yast2-online-update-configuration
      echo "✓ zypper auto-updates: configure via yast2"
      ;;
  esac
fi

# ══════════════════════════════════════════════════════════
# 5. SSH hardening
# ══════════════════════════════════════════════════════════
SSHD_CONFIG="/etc/ssh/sshd_config"
if [[ -f "$SSHD_CONFIG" ]]; then
  echo "→ Hardening SSH..."

  # Backup original
  cp "$SSHD_CONFIG" "${SSHD_CONFIG}.bak.$(date +%s)"

  # Apply changes if not already set
  for setting in \
    "PermitRootLogin no" \
    "PasswordAuthentication no" \
    "PubkeyAuthentication yes" \
    "ChallengeResponseAuthentication no" \
    "UsePAM yes" \
    "X11Forwarding no" \
    "MaxAuthTries 3"
  do
    key="${setting%% *}"
    if grep -q "^${key} " "$SSHD_CONFIG"; then
      sed -i "s/^${key} .*/${setting}/" "$SSHD_CONFIG"
    elif grep -q "^#${key} " "$SSHD_CONFIG"; then
      sed -i "s/^#${key} .*/${setting}/" "$SSHD_CONFIG"
    else
      echo "$setting" >> "$SSHD_CONFIG"
    fi
  done

  # Restart SSH if config changed
  if systemctl is-active --quiet sshd 2>/dev/null; then
    systemctl restart sshd
  elif systemctl is-active --quiet ssh 2>/dev/null; then
    systemctl restart ssh
  fi
  echo "✓ SSH hardened"
else
  echo "⚠ sshd_config not found — skipping SSH hardening"
fi

# ══════════════════════════════════════════════════════════
# 6. UFW (firewall) — basic defaults
# ══════════════════════════════════════════════════════════
if command -v ufw &>/dev/null; then
  echo "→ Configuring UFW..."
  ufw --force reset >/dev/null 2>&1
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw allow ssh >/dev/null
  ufw --force enable >/dev/null
  echo "✓ UFW: deny inbound, allow SSH only"
else
  echo "⚠ ufw not found — skipping firewall"
fi

# ══════════════════════════════════════════════════════════
# 7. Deploy key for git pulls (auto-update)
# ══════════════════════════════════════════════════════════
DEPLOY_KEY="$HOME/.ssh/homelab_deploy_key"
if [[ ! -f "$DEPLOY_KEY" ]]; then
  echo "→ Generating deploy key for git pulls..."
  mkdir -p "$HOME/.ssh"
  ssh-keygen -t ed25519 -C "homelab-agent-${HOST_TAG}" -f "$DEPLOY_KEY" -N "" -q

  # Configure SSH to use this key for GitHub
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
  echo "  ║  DEPLOY KEY — add this to GitHub repo deploy keys:       ║"
  echo "  ║  https://github.com/gearshift/homelab-agent-setup/settings/keys"
  echo "  ╠══════════════════════════════════════════════════════════╣"
  echo ""
  cat "${DEPLOY_KEY}.pub"
  echo ""
  echo "  ╚══════════════════════════════════════════════════════════╝"
  echo ""
else
  echo "✓ Deploy key already exists at $DEPLOY_KEY"
fi

# ══════════════════════════════════════════════════════════
# 8. Auto-update timer (systemd)
# ══════════════════════════════════════════════════════════
echo "→ Setting up auto-update timer (every 6 hours)..."

cat > /etc/systemd/system/homelab-update.service <<SYSDEOF
[Unit]
Description=homelab-agent-setup auto-update
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${REPO_DIR}/linux/update.sh
WorkingDirectory=${REPO_DIR}
Environment="PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
Environment="GIT_SSH_COMMAND=ssh -o StrictHostKeyChecking=accept-new -i ${DEPLOY_KEY}"

[Install]
WantedBy=multi-user.target
SYSDEOF

cat > /etc/systemd/system/homelab-update.timer <<TIMEREOF
[Unit]
Description=homelab-agent-setup update check (every 6h)
Requires=homelab-update.service

[Timer]
OnCalendar=*-*-* 00/6:00:00
RandomizedDelaySec=600
Persistent=true

[Install]
WantedBy=timers.target
TIMEREOF

systemctl daemon-reload
systemctl enable --now homelab-update.timer
echo "✓ Auto-update timer enabled (runs every 6h)"

# ══════════════════════════════════════════════════════════
# 9. Start Telegraf
# ══════════════════════════════════════════════════════════
echo "→ Starting Telegraf..."
systemctl enable --now telegraf 2>/dev/null || true
if systemctl is-active --quiet telegraf; then
  echo "✓ Telegraf running"
else
  echo "⚠ Telegraf failed to start — check: journalctl -u telegraf --no-pager -n 30"
fi

# ── Done ─────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  Bootstrap complete — ${HOST_TAG}"
echo ""
echo "  Telegraf:  $(systemctl is-active telegraf 2>/dev/null || echo 'not running')"
echo "  Tailscale: $(tailscale status &>/dev/null && echo 'connected' || echo 'not connected')"
echo "  Metrics →  ${INFLUX_URL}  (bucket: ${INFLUX_BUCKET})"
echo ""
echo "  ⚠  Don't forget: add the deploy key to GitHub (printed above)"
echo "═══════════════════════════════════════════════════════════"
