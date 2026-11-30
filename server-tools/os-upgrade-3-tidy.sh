#!/bin/bash
# OS upgrade, stage 3: tidy up after the last release upgrade.
# Run with:   sudo bash os-upgrade-3-tidy.sh
# Turns the DigitalOcean agent sources back on (the upgrader switches off non-Ubuntu sources),
# installs any last updates, removes unused Java 11 and 17, and tests certificate renewal.
set -e
echo "== Ubuntu: $(lsb_release -ds)"

echo "== 1. DigitalOcean agent sources back on"
for list in /etc/apt/sources.list.d/*.list.distUpgrade; do
    [ -e "$list" ] || continue
    target=${list%.distUpgrade}
    if [ ! -e "$target" ]; then
        cp "$list" "$target"
        echo "   restored $(basename "$target")"
    fi
done

echo "== 2. Last updates, and remove Java 11 and 17 (MegaMek uses 21)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get -y -q -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef full-upgrade
apt-get -y -q purge 'openjdk-11-*' 'openjdk-17-*' 2>/dev/null || true
apt-get -y -q autoremove --purge
java -version 2>&1 | head -1

echo "== 3. Certificate renewal test (changes nothing)"
certbot renew --dry-run 2>&1 | grep -E "success|fail|Congratulations|simulated" || true

echo "== 4. Firewall"
ufw status

echo "== 5. Reboot needed? $( [ -f /var/run/reboot-required ] && echo yes || echo no )"
echo "== Done."
