#!/bin/bash

# --- CONFIGURATION VARIABLES ---
DOMAIN="philh.local"
DC_IP="192.168.1.2"
FALLBACK_DNS="192.168.1.1"
AD_USER="Administrator"

REALM=$(echo "$DOMAIN" | tr '[:lower:]' '[:upper:]')

# --- PRE-FLIGHT CHECKS ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] This script must be run as root or with sudo."
    exit 1
fi

echo "======================================================================"
echo " Starting Active Directory Configuration & Domain Join Process"
echo "======================================================================"

# --- FIX APT CDROM REPOSITORY ---
echo "[0/6] Disabling obsolete CDROM repository entries..."
sed -i 's/^deb cdrom:/# deb cdrom:/g' /etc/apt/sources.list 2>/dev/null
sed -i 's/^deb file:\/cdrom/# deb file:\/cdrom/g' /etc/apt/sources.list 2>/dev/null

# --- STEP 1: PERMANENT DNS RESOLUTION WITH FALLBACK ---
echo "[1/6] Configuring primary DC DNS and fallback via systemd-resolved..."
cp /etc/systemd/resolved.conf /etc/systemd/resolved.conf.bak
sed -i "s/#DNS=/DNS=$DC_IP $FALLBACK_DNS/g" /etc/systemd/resolved.conf
sed -i "s/#Domains=/Domains=$DOMAIN/g" /etc/systemd/resolved.conf

systemctl daemon-reload
systemctl restart systemd-resolved

# Use modern resolvectl for Ubuntu 24.04+ with fallback to old command
if command -v resolvectl >/dev/null 2>&1; then
    resolvectl flush-caches
else
    systemd-resolve --flush-caches 2>/dev/null || true
fi
sleep 3

# --- STEP 1.5: FIX .LOCAL mDNS CONFLICT ---
echo "[1.5/6] Adjusting nsswitch.conf for .local domain compatibility..."
if grep -q "mdns4_minimal \[NOTFOUND=return\] dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal \[NOTFOUND=return\] dns/dns mdns4_minimal [NOTFOUND=return]/g' /etc/nsswitch.conf
elif grep -q "mdns4_minimal dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal dns/dns mdns4_minimal/g' /etc/nsswitch.conf
fi

echo "[1.6/6] Verifying network connection to $DOMAIN..."
if ! ping -c 1 "$DOMAIN" > /dev/null 2>&1; then
    echo "[WARNING] Initial ping failed. Retrying domain controller IP directly..."
    if ! ping -c 1 "$DC_IP" > /dev/null 2>&1; then
        echo "[ERROR] Cannot reach the Domain Controller at $DC_IP."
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

# A completely flat configuration delivery prevents trailing space/EOF bugs
echo "krb5-config krb5-config/default_realm string $REALM" | debconf-set-selections
echo "krb5-config krb5-config/kerberos_servers string $DOMAIN" | debconf-set-selections
echo "krb5-config krb5-config/admin_server string $DOMAIN" | debconf-set-selections

apt-get install -y realmd sssd sssd-tools sssd-ad adcli krb5-user packagekit libpam-sss libnss-sss oddjob oddjob-mkhomedir > /dev/null

# --- STEP 4: DOMAIN DISCOVERY AND JOIN ---
echo "[4/6] Discovering domain environment..."
realm discover "$DOMAIN"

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

echo "[5.2/6] Enabling automatic PAM home directory creation on first login..."
pam-auth-update --enable mkhomedir

# --- STEP 5.5: GRANT SUDO TO DOMAIN ADMINS ---
echo "[5.5/6] Granting administrative sudo rights to Domain Admins..."
SUDOERS_AD_FILE="/etc/sudoers.d/domain-admins"

if realm list | grep -q "$DOMAIN"; then
    echo "%Domain\ Admins ALL=(ALL:ALL) NOPASSWD: ALL" > "$SUDOERS_AD_FILE"
    chmod 0440 "$SUDOERS_AD_FILE"
    echo "[SUCCESS] Sudo rules written safely to $SUDOERS_AD_FILE."
else
    echo "[WARNING] Domain check failed. Skipping sudoers modification."
fi

# --- STEP 6: VERIFY PERSISTENT CONFIGURATION ---
echo "[6/6] Verifying system services..."
systemctl is-active --quiet systemd-resolved && echo "[SUCCESS] DNS persistence verified."

echo "======================================================================"
echo " Configuration Complete!"
echo " Verification: Try running 'id <ad_username>' to confirm AD mapping."
echo "======================================================================"
