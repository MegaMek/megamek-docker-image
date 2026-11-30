#!/bin/bash
# OS upgrade, stage 1: get the droplet ready for a release upgrade.
# Run with:   sudo bash os-upgrade-1-prepare.sh
# Adds a 2 GB swap file (1 GB droplets can run out of memory mid-upgrade), stops MegaMek,
# installs every pending update for the current release (keeping existing settings), then reboots.
set -e

CONTAINER=megamek
has_container() { command -v docker >/dev/null && docker inspect "$CONTAINER" >/dev/null 2>&1; }
container_running() { has_container && [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" = "true" ]; }
# Players in the container are only visible inside its own network namespace, not to the host's ss.
count_players() {
    if container_running; then
        nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$CONTAINER")" -n ss -Htn state established '( sport = :2346 )' | wc -l
    else
        ss -Htn state established '( sport = :2346 )' | wc -l
    fi
}
# MegaMek runs either in the "megamek" container or as the systemd service, never both.
stop_megamek() { if has_container; then docker stop "$CONTAINER" >/dev/null || true; else systemctl stop megamek.service || true; fi; }
start_megamek() { if has_container; then docker start "$CONTAINER" >/dev/null; else systemctl start megamek.service; fi; }

PLAYERS=$(count_players)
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
stop_megamek
trap 'echo "Something failed. Starting MegaMek again."; start_megamek' ERR

echo "== 3. Install all updates for this release (keeps existing settings)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get -y -q -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef full-upgrade
apt-get -y -q autoremove

trap - ERR
# A stopped container stays stopped after a reboot; start it so its restart policy brings it back.
if has_container; then docker start "$CONTAINER" >/dev/null; fi

echo "== 4. Rebooting now. The connection will close; that is expected."
systemctl reboot
