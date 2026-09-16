#!/bin/bash

# --- CONFIGURATION VARIABLES ---
DOMAIN="philh.local"
REALM="PHILH.LOCAL"
DC_IP="192.168.1.2"
FALLBACK_DNS="192.168.1.1"
AD_USER="Administrator"

# --- PRE-FLIGHT CHECKS ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] This script must be run as root or with sudo."
    exit 1
fi

echo "======================================================================"
echo " Starting Active Directory Configuration & Domain Join Process"
echo "======================================================================"

# --- PERMANENT DNS RESOLUTION WITH FALLBACK ---
echo "[1/7] Configuring primary DC DNS and fallback via systemd-resolved..."
sed -i "s/#DNS=/DNS=$DC_IP $FALLBACK_DNS/g" /etc/systemd/resolved.conf
sed -i "s/#Domains=/Domains=$DOMAIN/g" /etc/systemd/resolved.conf

systemctl daemon-reload
systemctl restart systemd-resolved

resolvectl flush-caches
sleep 3

# --- FIX .LOCAL mDNS CONFLICT ---
echo "[2/7] Adjusting nsswitch.conf for .local domain compatibility..."
if grep -q "mdns4_minimal \[NOTFOUND=return\] dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal \[NOTFOUND=return\] dns/dns mdns4_minimal [NOTFOUND=return]/g' /etc/nsswitch.conf
elif grep -q "mdns4_minimal dns" /etc/nsswitch.conf; then
    sed -i 's/mdns4_minimal dns/dns mdns4_minimal/g' /etc/nsswitch.conf
fi

# --- PRE-SEEDING KERBEROS & INSTALLING PACKAGES ---
echo "[3/7] Pre-seeding Kerberos configuration..."
export DEBIAN_FRONTEND=noninteractive

# A completely flat configuration delivery prevents trailing space/EOF bugs
echo "krb5-config krb5-config/default_realm string $REALM" | debconf-set-selections
echo "krb5-config krb5-config/kerberos_servers string $DOMAIN" | debconf-set-selections
echo "krb5-config krb5-config/admin_server string $DOMAIN" | debconf-set-selections

apt-get install -y realmd sssd sssd-tools sssd-ad adcli krb5-user packagekit libpam-sss libnss-sss oddjob oddjob-mkhomedir > /dev/null

# --- DOMAIN DISCOVERY AND JOIN ---
echo "[4/7] Discovering domain environment..."
realm discover "$DOMAIN"

echo "[4.2/7] Clearing potential stale domain attachments..."
realm leave "$DOMAIN" > /dev/null 2>&1

echo "[4.5/7] Attempting to join the domain as $AD_USER..."
echo "Please enter the password for $AD_USER@$DOMAIN when prompted below:"
realm join --user="$AD_USER" "$DOMAIN"

# --- POST-JOIN POSTURE CONFIGURATION ---
echo "[5/7] Customizing SSSD configuration for shortened login names..."
sed -i 's/use_fully_qualified_names = True/use_fully_qualified_names = False/g' /etc/sssd/sssd.conf
sed -i 's/fallback_homedir = \/home\/%u@%d/fallback_homedir = \/home\/%u/g' /etc/sssd/sssd.conf

systemctl restart sssd

echo "[5.2/7] Enabling automatic PAM home directory creation on first login..."
pam-auth-update --enable mkhomedir

# --- GRANT SUDO TO DOMAIN ADMINS ---
echo "[6/7] Granting administrative sudo rights to Domain Admins..."
SUDOERS_AD_FILE="/etc/sudoers.d/domain-admins"

echo "%Domain\ Admins ALL=(ALL:ALL) NOPASSWD: ALL" > "$SUDOERS_AD_FILE"
chmod 0440 "$SUDOERS_AD_FILE"
echo "[SUCCESS] Sudo rules written safely to $SUDOERS_AD_FILE."

echo "======================================================================"
echo " Configuration Complete!"
echo " Verification: Try running 'id <ad_username>' to confirm AD mapping."
echo "======================================================================"

