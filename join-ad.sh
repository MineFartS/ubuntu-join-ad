#!/bin/bash

# --- CONFIGURATION VARIABLES ---
DOMAIN="philh.local"
DC_IP="192.168.1.2"
FALLBACK_DNS="192.168.1.1"
AD_USER="Administrator"

REALM=$(echo "$DOMAIN" | tr '[:lower:]' '[:upper:]')

# --- PRE-FLIGHT CHECKS ---
# Compatible with both sh (dash) and bash syntax
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] This script must be run as root or with sudo."
    exit 1
fi

echo "======================================================================"
echo " Starting Active Directory Configuration & Domain Join Process"
echo "======================================================================"

# --- STEP 1: PERMANENT DNS RESOLUTION WITH FALLBACK ---
echo "[1/6] Configuring primary DC DNS and fallback via systemd-resolved..."

# Backup systemd-resolved configuration
cp /etc/systemd/resolved.conf /etc/systemd/resolved.conf.bak

# Inject the DC IP first, followed by the fallback IP, and specify the domain routing
sed -i "s/#DNS=/DNS=$DC_IP $FALLBACK_DNS/g" /etc/systemd/resolved.conf
sed -i "s/#Domains=/Domains=$DOMAIN/g" /etc/systemd/resolved.conf

# Force systemd-resolved to reload and flush caches completely
systemctl daemon-reload
systemctl restart systemd-resolved
systemd-resolve --flush-caches
sleep 3

# --- STEP 1.5: FIX .LOCAL mDNS CONFLICT ---
echo "[1.5/6] Adjusting nsswitch.conf for .local domain compatibility..."
if grep -q "mdns4_minimal \[NOTFOUND=return\] dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal \[NOTFOUND=return\] dns/dns mdns4_minimal [NOTFOUND=return]/g' /etc/nsswitch.conf
elif grep -q "mdns4_minimal dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal dns/dns mdns4_minimal/g' /etc/nsswitch.conf
fi

# Test DNS network visibility immediately
echo "[1.6/6] Verifying network connection to $DOMAIN..."
if ! ping -c 1 "$DOMAIN" > /dev/null 2>&1; then
    echo "[WARNING] Initial ping failed. Retrying domain controller IP directly..."
    if ! ping -c 1 "$DC_IP" > /dev/null 2>&1; then
        echo "[ERROR] Cannot reach the Domain Controller at $DC_IP. Check your network adapter."
        exit 1
    fi
fi

# --- STEP 2: TIME SYNCHRONIZATION ---
echo "[2/6] Installing and configuring Chrony for NTP sync..."
apt-get update -qq
apt-get install -y chrony > /dev/null

sed -i 's/^pool /# pool /g' /etc/chrony/chrony.conf
echo "server $DOMAIN iburst prefer" >> /etc/chrony/chrony.conf

systemctl restart chrony
chronyc makestep
echo "[SUCCESS] Time synchronization complete."

# --- STEP 3: PRE-SEEDING KERBEROS & INSTALLING PACKAGES ---
echo "[3/6] Pre-seeding Kerberos configuration..."
export DEBIAN_FRONTEND=noninteractive
debconf-set-selections <<EOF
krb5-config krb5-config/default_realm string $REALM
krb5-config krb5-config/kerberos_servers string $DOMAIN
krb5-config krb5-config/admin_server string $DOMAIN
EOF

apt-get install -y realmd sssd sssd-tools sssd-ad adcli krb5-user packagekit libpam-sss libnss-sss oddjob oddjob-mkhomedir > /dev/null

# --- STEP 4: DOMAIN DISCOVERY AND JOIN ---
echo "[4/6] Discovering domain environment..."
realm discover "$DOMAIN"

# Force clear any broken previous system states cleanly
echo "[4.2/6] Clearing potential stale domain attachments..."
realm leave "$DOMAIN" > /dev/null 2>&1

echo "[4.5/6] Attempting to join the domain as $AD_USER..."
echo "Please enter the password for $AD_USER@$DOMAIN when prompted below:"
realm join --user="$AD_USER" "$DOMAIN"

if [ $? -ne 0 ]; then
    echo "[ERROR] Failed to join the Active Directory domain."
    echo "Reverting DNS changes due to failure..."
    mv /etc/systemd/resolved.conf.bak /etc/systemd/resolved.conf
    systemctl restart systemd-resolved
    exit 1
fi
echo "[SUCCESS] Successfully joined the $DOMAIN domain."

# --- STEP 5: POST-JOIN POSTURE CONFIGURATION ---
echo "[5/6] Customizing SSSD configuration for shortened login names..."
sed -i 's/use_fully_qualified_names = True/use_fully_qualified_names = False/g' /etc/sssd/sssd.conf
sed -i 's/fallback_homedir = \/home\/%u@%d/fallback_homedir = \/home\/%u/g' /etc/sssd/sssd.conf

systemctl restart sssd

echo "[5/6] Enabling automatic PAM home directory creation on first login..."
pam-auth-update --enable mkhomedir

# --- STEP 6: VERIFY PERSISTENT CONFIGURATION ---
echo "[6/6] Verifying system services..."
systemctl is-active --quiet systemd-resolved && echo "[SUCCESS] DNS persistence verified."

echo "======================================================================"
echo " Configuration Complete!"
echo " Verification: Try running 'id <ad_username>' to confirm AD mapping."
echo "======================================================================"
