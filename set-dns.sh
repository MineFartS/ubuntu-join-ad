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

# --- PERMANENT DNS RESOLUTION (DC ONLY) ---
echo "[1/4] Configuring global DNS ..."

mkdir -p /etc/systemd/resolved.conf.d
cat <<EOF > /etc/systemd/resolved.conf.d/ad-dns.conf
[Resolve]
DNS=$DC_IP
Domains=~$DOMAIN
MulticastDNS=no
EOF

# --- CONNECTION DNS RESOLUTION (DC ONLY) ---
echo "[2/4] Configuring connection DNS ..."

ACTIVE_CON=$(nmcli -t -f NAME connection show --active | head -n1)

nmcli connection modify "$ACTIVE_CON" \
    ipv4.ignore-auto-dns yes \
    ipv4.dns "$DC_IP" \
    ipv4.dns-search "$DOMAIN"

nmcli connection up "$ACTIVE_CON" > /dev/null

# --- DISABLE AVAHI (.LOCAL INTERCEPTION) ---
echo "[3/4] Disabling avahi-daemon ..."

systemctl disable --now avahi-daemon 2>/dev/null || true
systemctl mask avahi-daemon 2>/dev/null || true

# --- RESTART SERVICES ---
echo "[4/4] Restarting systemd-resolved ..."

systemctl restart systemd-resolved
resolvectl flush-caches
sleep 2

echo "======================================================================"
echo " DNS Setup Complete"
echo "======================================================================"
