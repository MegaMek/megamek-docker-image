#!/bin/bash
# OS upgrade, stage 1: get the droplet ready for a release upgrade.
# Run with:   sudo bash os-upgrade-1-prepare.sh
# Adds a 2 GB swap file (1 GB droplets can run out of memory mid-upgrade), stops MegaMek,
# installs every pending update for the current release (keeping existing settings), then reboots.
set -e

PLAYERS=$(ss -Htn state established '( sport = :2346 )' | wc -l)
# SKIP_PLAYER_CHECK=1 only when the open connections are known to be your own.
if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ]; then
    echo "STOPPED: $PLAYERS connection(s) on port 2346. Nothing was changed."
    exit 1
fi
echo "== Ubuntu now: $(lsb_release -ds)"

echo "== 1. Swap file"
if swapon --show | grep -q '^/swapfile'; then
    echo "   already on"
else
    fallocate -l 2G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo "   2 GB swap on"
fi

echo "== 2. Stop MegaMek for the upgrade"
systemctl stop megamek.service

echo "== 3. Install all updates for this release (keeps existing settings)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get -y -q -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef full-upgrade
apt-get -y -q autoremove

echo "== 4. Rebooting now. The connection will close; that is expected."
systemctl reboot
