# homelab-agent-setup

> Cross-platform host provisioning for AI agent bootstrap — Telegraf metrics, Tailscale mesh, security hardening.

Designed so that **an AI agent can clone this repo on a fresh host, run one command, and have a fully instrumented and hardened machine**. Humans can use it too.

## What it sets up

| Component | Linux | macOS | Windows |
|-----------|:-----:|:-----:|:-------:|
| **Telegraf** (system metrics → InfluxDB v2) | ✅ | ✅ | ✅ |
| **Tailscale** (mesh VPN + service discovery) | ✅ | ✅ | ✅ |
| **SSH hardening** (key-only, no root) | ✅ | ✅ | — |
| **Automatic security updates** | ✅ | ✅ | ✅ |
| **NTP time sync** | ✅ | ✅ | ✅ |
| **Firewall** (UFW / macOS firewall / Windows Defender Firewall) | ✅ | ✅ | ✅ |
| **Disk SMART monitoring** (telegraf input) | ✅ | ✅ | ✅ |
| **Deploy key** (for git pull auto-updates) | ✅ | ✅ | ✅ |
| **Auto-update timer** (pulls repo, regenerates config, restarts) | systemd timer | launchd | Scheduled Task |

## AI agent usage

```
# One-shot bootstrap — works on Linux and macOS
git clone git@github.com:gearshift/homelab-agent-setup.git /opt/homelab-agent-setup
cd /opt/homelab-agent-setup
cp shared/influx.env.example shared/influx.env   # edit with real values
export TAILSCALE_AUTH_KEY=tskey-auth-...         # from Tailscale admin
export HOST_TAG=my-host-name                     # optional, defaults to hostname
bash bootstrap.sh                                # detects OS, runs platform script
```

On **Windows** (PowerShell as Administrator):
```powershell
git clone https://github.com/gearshift/homelab-agent-setup.git C:\opt\homelab-agent-setup
cd C:\opt\homelab-agent-setup
Copy-Item shared\influx.env.example shared\influx.env
# Edit influx.env with real values
$env:TAILSCALE_AUTH_KEY = "tskey-auth-..."
$env:HOST_TAG = "my-host-name"
.\windows\setup.ps1
```

## Prerequisites

- **git** installed on the host
- **InfluxDB v2** running on your network (Unraid, etc.) — reachable from the host
- **Tailscale** account with a [pre-auth key](https://login.tailscale.com/admin/settings/keys) (for headless auth; optional — can auth interactively)
- **sudo / Administrator** access on the target host

## Configuration

Edit `shared/influx.env` before running:

```bash
INFLUX_URL=https://your-unraid-tailscale-ip:8086
INFLUX_TOKEN=your-influxdb-write-token
INFLUX_ORG=homelab
INFLUX_BUCKET=telegraf
TAILSCALE_AUTH_KEY=tskey-auth-...        # optional, for headless auth
HOST_TAG=                                # optional, defaults to hostname
```

If your InfluxDB is on Tailscale and using a self-signed cert, `insecure_skip_verify = true` is set in the telegraf config.

## Auto-update

Once bootstrapped, each host checks for updates every 6 hours:

1. `git pull` from this repo (using the deploy key)
2. Checks `VERSION` file
3. If changed: regenerates telegraf config from templates, restarts service

To push an update to all hosts:
```bash
# Add a new telegraf input, bump the version
echo "1.0.1" > VERSION
git add shared/telegraf.conf.template VERSION
git commit -m "add disk temperature monitoring"
git push
```

Within 6 hours, every host picks it up. No SSH, no orchestration required.

## Adding a new collector

1. Add the input plugin to `shared/telegraf.conf.template`
2. Bump `VERSION`
3. Push

All hosts will get it on their next auto-update cycle.

Example — add disk temp monitoring:
```toml
# shared/telegraf.conf.template
[[inputs.sensors]]     # Linux — CPU/disk temps
[[inputs.temp]]        # macOS/Win — system temps
```

## Repo structure

```
homelab-agent-setup/
├── README.md
├── VERSION                        # bump to trigger host updates
├── bootstrap.sh                   # OS-detecting entry point
├── shared/
│   ├── influx.env.example         # config template — copy to influx.env
│   └── telegraf.conf.template     # telegraf config with ${PLACEHOLDERS}
├── linux/
│   ├── setup.sh                   # full bootstrap
│   └── update.sh                  # auto-update: git pull → regenerate → restart
├── macos/
│   ├── setup.sh
│   └── update.sh
└── windows/
    ├── setup.ps1
    └── update.ps1
```

## Adding Tailscale auth key to GitHub Secrets (for AI agents)

If you want an AI agent to be able to bootstrap without you pasting the key:

```bash
gh secret set TAILSCALE_AUTH_KEY --body "tskey-auth-..." -R gearshift/homelab-agent-setup
```

The agent can then read it from the repo (if it has access) or you can set it as an env var before running.
