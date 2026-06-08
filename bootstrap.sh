#!/usr/bin/env bash
# ────────────────────────────────────────────────────────────
# homelab-agent-setup — one-liner bootstrap for AI agents
# Detects OS, clones/finds the repo, and runs the platform script.
#
# Usage (AI agent on a fresh host):
#   git clone https://github.com/gearshift/homelab-agent-setup.git /opt/homelab-agent-setup
#   cd /opt/homelab-agent-setup
#   bash bootstrap.sh
# ────────────────────────────────────────────────────────────
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "╔══════════════════════════════════════════════════════════╗"
echo "║  homelab-agent-setup                                   ║"
echo "║  version: $(cat VERSION)                                          ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""

# Ensure env file exists
if [[ ! -f shared/influx.env ]]; then
  echo "ERROR: shared/influx.env not found."
  echo "Copy shared/influx.env.example → shared/influx.env and fill in your InfluxDB + Tailscale values."
  exit 1
fi

# ── Detect OS ────────────────────────────────────────────
case "$(uname -s)" in
  Linux)
    echo "→ Detected Linux — running linux/setup.sh"
    echo ""
    bash linux/setup.sh
    ;;
  Darwin)
    echo "→ Detected macOS — running macOS/setup.sh"
    echo ""
    bash macos/setup.sh
    ;;
  CYGWIN*|MINGW*|MSYS*)
    echo "→ Detected Windows (Git Bash) — running windows/setup.ps1"
    echo "  Run this as Administrator in PowerShell:"
    echo "    .\\windows\\setup.ps1"
    ;;
  *)
    echo "ERROR: Unsupported OS: $(uname -s)"
    exit 1
    ;;
esac
