#!/bin/bash

# --- CONFIGURATION VARIABLES ---
DOMAIN="philh.local"
REALM="PHILH.LOCAL"
AD_USER="Administrator"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- PRE-FLIGHT CHECKS ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] This script must be run as root or with sudo."
    exit 1
fi

echo "======================================================================"
echo " Starting Active Directory Configuration & Domain Join Process"
echo "======================================================================"

# --- PERMANENT DNS RESOLUTION ---
echo "[1/5] Configuring DNS and .local resolution..."
bash "$SCRIPT_DIR/set-dns.sh"

# --- PRE-SEEDING KERBEROS & INSTALLING PACKAGES ---
echo "[2/5] Pre-seeding Kerberos configuration..."
export DEBIAN_FRONTEND=noninteractive

# A completely flat configuration delivery prevents trailing space/EOF bugs
echo "krb5-config krb5-config/default_realm string $REALM" | debconf-set-selections
echo "krb5-config krb5-config/kerberos_servers string $DOMAIN" | debconf-set-selections
echo "krb5-config krb5-config/admin_server string $DOMAIN" | debconf-set-selections

apt-get install -y realmd sssd sssd-tools sssd-ad adcli krb5-user packagekit libpam-sss libnss-sss oddjob oddjob-mkhomedir > /dev/null

# --- DOMAIN DISCOVERY AND JOIN ---
echo "[3/5] Discovering domain environment..."
realm discover "$DOMAIN"

echo "[3.2/5] Clearing potential stale domain attachments..."
realm leave "$DOMAIN" > /dev/null 2>&1

echo "[3.5/5] Attempting to join the domain as $AD_USER..."
echo "Please enter the password for $AD_USER@$DOMAIN when prompted below:"
realm join --user="$AD_USER" "$DOMAIN"

# --- POST-JOIN POSTURE CONFIGURATION ---
echo "[4/5] Customizing SSSD configuration for shortened login names..."
sed -i 's/use_fully_qualified_names = True/use_fully_qualified_names = False/g' /etc/sssd/sssd.conf
sed -i 's/fallback_homedir = \/home\/%u@%d/fallback_homedir = \/home\/%u/g' /etc/sssd/sssd.conf

systemctl restart sssd

echo "[4.2/5] Enabling automatic PAM home directory creation on first login..."
pam-auth-update --enable mkhomedir

# --- GRANT SUDO TO DOMAIN ADMINS ---
echo "[5/5] Granting administrative sudo rights to Domain Admins..."
SUDOERS_AD_FILE="/etc/sudoers.d/domain-admins"

echo "%Domain\ Admins ALL=(ALL:ALL) NOPASSWD: ALL" > "$SUDOERS_AD_FILE"
chmod 0440 "$SUDOERS_AD_FILE"
echo "[SUCCESS] Sudo rules written safely to $SUDOERS_AD_FILE."

echo "======================================================================"
echo " Configuration Complete!"
echo " Verification: Try running 'id <ad_username>' to confirm AD mapping."
echo "======================================================================"

