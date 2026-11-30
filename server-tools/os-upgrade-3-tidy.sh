#!/bin/bash
# OS upgrade, stage 3: tidy up after the last release upgrade.
# Run with:   sudo bash os-upgrade-3-tidy.sh
# Turns the DigitalOcean agent sources back on (the upgrader switches off non-Ubuntu sources),
# installs any last updates, removes unused Java 11 and 17 (only when Java 21 or the Docker container
# runs MegaMek), and tests certificate renewal. Safe to run again.
set -e
echo "== Ubuntu: $(lsb_release -ds)"

echo "== 1. DigitalOcean agent sources back on"
# The upgrader either comments the lines out in place ("# deb ... # disabled on upgrade to noble")
# or leaves the file only as *.list.distUpgrade. Undo both, for DigitalOcean sources only.
for list in /etc/apt/sources.list.d/*.list; do
    [ -e "$list" ] || continue
    if grep -q '^# *deb .*digitalocean.* # disabled on upgrade to' "$list"; then
        sed -i 's/^# *\(deb .*digitalocean.*\) # disabled on upgrade to.*$/\1/' "$list"
        echo "   turned back on: $(basename "$list")"
    fi
done
for list in /etc/apt/sources.list.d/*.list.distUpgrade; do
    [ -e "$list" ] || continue
    target=${list%.distUpgrade}
    if [ ! -e "$target" ]; then
        cp "$list" "$target"
        echo "   restored $(basename "$target")"
    fi
done

echo "== 2. Last updates, and remove Java 11 and 17 if MegaMek does not need them"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get -y -q -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef full-upgrade
if dpkg -s openjdk-21-jre-headless >/dev/null 2>&1 || { command -v docker >/dev/null && docker inspect megamek >/dev/null 2>&1; }; then
    apt-get -y -q purge 'openjdk-11-*' 'openjdk-17-*' 2>/dev/null || true
else
    echo "   Java 21 is not installed and MegaMek is not in Docker: Java 11 and 17 left alone"
fi
apt-get -y -q autoremove --purge
java -version 2>&1 | head -1

echo "== 3. Certificate renewal test (changes nothing)"
certbot renew --dry-run 2>&1 | grep -E "success|fail|Congratulations|simulated" || true

echo "== 4. Firewall"
ufw status

echo "== 5. Reboot needed? $( [ -f /var/run/reboot-required ] && echo yes || echo no )"
echo "== Done."
