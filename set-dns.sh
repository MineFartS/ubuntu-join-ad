#!/bin/bash
set -euo pipefail

# --- CONFIGURATION VARIABLES ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/config.sh"

# --- PRE-FLIGHT CHECKS ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] This script must be run as root or with sudo."
    exit 1
fi

echo "======================================================================"
echo " Starting Active Directory DNS Configuration"
echo "======================================================================"

# --- 1. PERMANENT DNS RESOLUTION (DC ONLY) ---
echo "[1/3] Configuring primary DC DNS ..."

mkdir -p /etc/systemd/resolved.conf.d
cat <<EOF > /etc/systemd/resolved.conf.d/ad-dns.conf
[Resolve]
DNS=$DC_IP
Domains=~$DOMAIN
MulticastDNS=no
EOF

# --- 2. DISABLE AVAHI (.LOCAL INTERCEPTION) ---
echo "[2/3] Disabling avahi-daemon ..."

systemctl disable --now avahi-daemon 2>/dev/null || true
systemctl mask avahi-daemon 2>/dev/null || true

# --- 3. RESTART SERVICES ---
echo "[3/3] Restarting systemd-resolved ..."

systemctl restart systemd-resolved
resolvectl flush-caches
sleep 2

echo "======================================================================"
echo " DNS Setup Complete"
echo "======================================================================"
