#!/bin/bash
# OS upgrade, stage 2: move up one Ubuntu LTS release (20.04 -> 22.04, or 22.04 -> 24.04).
# Run with:   sudo bash os-upgrade-2-release.sh
# Uses the upgrader's automatic mode, which keeps existing settings files. Reboots when done.
# Run it once per hop, after the droplet is back up from the previous reboot.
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
if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ]; then
    echo "STOPPED: $PLAYERS connection(s) on port 2346. Nothing was changed."
    exit 1
fi
if [ -f /var/run/reboot-required ]; then
    echo "STOPPED: a reboot is pending. Reboot first, then run this again. Nothing was changed."
    exit 1
fi
if ! swapon --show | grep -q '^/swapfile'; then
    echo "STOPPED: no swap file. Run os-upgrade-1-prepare.sh first. Nothing was changed."
    exit 1
fi

BEFORE=$(lsb_release -ds)
echo "== Ubuntu now: $BEFORE"

# DigitalOcean's package mirror is not on the upgrader's list of official mirrors, so it stops with
# "ubuntu-minimal could not be located". Point at Ubuntu's own server for the upgrade; keep the original.
if grep -q 'mirrors.digitalocean.com' /etc/apt/sources.list; then
    cp -n /etc/apt/sources.list /etc/apt/sources.list.before-os-upgrade
    sed -i 's#http://mirrors.digitalocean.com/ubuntu/\?#http://archive.ubuntu.com/ubuntu/#' /etc/apt/sources.list
    echo "   package sources now point at archive.ubuntu.com (original kept as sources.list.before-os-upgrade)"
    apt-get update -q >/dev/null
fi

stop_megamek

echo "== Upgrading to the next LTS release. This takes 20 to 40 minutes."
# The upgrader opens a spare SSH port (1022) in case the main one fails mid-upgrade.
if ! do-release-upgrade -f DistUpgradeViewNonInteractive; then
    echo "The upgrade did not finish. Starting MegaMek again on $(lsb_release -ds)."
    start_megamek
    exit 1
fi
if [ "$(lsb_release -ds)" = "$BEFORE" ]; then
    echo "The upgrader ended without changing release. Starting MegaMek again; check /var/log/dist-upgrade/main.log."
    start_megamek
    exit 1
fi

echo "== Ubuntu after the upgrade: $(lsb_release -ds)"
# A stopped container stays stopped after a reboot; start it so its restart policy brings it back.
if has_container; then docker start "$CONTAINER" >/dev/null || true; fi
echo "== Rebooting now. The connection will close; that is expected."
systemctl reboot
