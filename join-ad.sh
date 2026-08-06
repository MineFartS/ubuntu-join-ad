#!/bin/bash

# --- CONFIGURATION VARIABLES ---
DOMAIN="philh.local"
DC_IP="192.168.1.2"
AD_USER="Administrator"

REALM=$(echo "$DOMAIN" | tr '[:lower:]' '[:upper:]')

echo "======================================================================"
echo " Starting Active Directory Configuration & Domain Join Process"
echo "======================================================================"

# --- STEP 1: TEMPORARY DNS RESOLUTION ---
echo "[1/6] Pointing temporary DNS resolution to Domain Controller..."
mv /etc/resolv.conf /etc/resolv.conf.bak
echo "nameserver $DC_IP" > /etc/resolv.conf
echo "search $DOMAIN" >> /etc/resolv.conf

# --- STEP 2: TIME SYNCHRONIZATION ---
echo "[2/6] Installing and configuring Chrony for NTP sync..."
apt-get update -qq
apt-get install -y chrony > /dev/null

# Configure Chrony to use Domain Controller as preferred NTP source
sed -i 's/^pool /# pool /g' /etc/chrony/chrony.conf
echo "server $DOMAIN iburst prefer" >> /etc/chrony/chrony.conf

# Restart Chrony and force an immediate time sync
systemctl restart chrony
chronyc makestep
echo "[SUCCESS] Time synchronization complete."

# --- STEP 3: PRE-SEEDING KERBEROS & INSTALLING PACKAGES ---
echo "[3/6] Pre-seeding Kerberos configuration to prevent interactive prompts..."
export DEBIAN_FRONTEND=noninteractive
debconf-set-selections <<EOF
krb5-config krb5-config/default_realm string $REALM
krb5-config krb5-config/kerberos_servers string $DOMAIN
krb5-config krb5-config/admin_server string $DOMAIN
EOF

echo "[3/6] Installing required AD integration packages..."
apt-get install -y realmd sssd sssd-tools sssd-ad adcli krb5-user packagekit libpam-sss libnss-sss oddjob oddjob-mkhomedir > /dev/null

# --- STEP 4: DOMAIN DISCOVERY AND JOIN ---
echo "[4/6] Discovering domain environment..."
realm discover "$DOMAIN"

echo "[4/6] Attempting to join the domain as $AD_USER..."
echo "Please enter the password for $AD_USER@$DOMAIN when prompted below:"
realm join --user="$AD_USER" "$DOMAIN"

if [ $? -ne 0 ]; then
    echo "[ERROR] Failed to join the Active Directory domain."
    # Restore DNS before exiting
    mv /etc/resolv.conf.bak /etc/resolv.conf
    exit 1
fi
echo "[SUCCESS] Successfully joined the $DOMAIN domain."

# --- STEP 5: POST-JOIN POSTURE CONFIGURATION ---
echo "[5/6] Customizing SSSD configuration for shortened login names..."
# Modify sssd.conf to allow login with short usernames instead of user@domain.com
sed -i 's/use_fully_qualified_names = True/use_fully_qualified_names = False/g' /etc/sssd/sssd.conf
sed -i 's/fallback_homedir = \/home\/%u@%d/fallback_homedir = \/home\/%u/g' /etc/sssd/sssd.conf

# Restart SSSD to apply changes
systemctl restart sssd

echo "[5/6] Enabling automatic PAM home directory creation on first login..."
pam-auth-update --enable mkhomedir

# --- STEP 6: RESTORE NETWORK CONFIGURATION ---
echo "[6/6] Restoring original DNS and applying persistence recommendations..."
# Remove temporary file and restore original or depend on netplan for persistent DNS
rm -f /etc/resolv.conf
mv /etc/resolv.conf.bak /etc/resolv.conf

echo "======================================================================"
echo " Configuration Complete!"
echo " Verification: Try running 'id <ad_username>' to confirm AD mapping."
echo "======================================================================"
