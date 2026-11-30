#!/bin/bash
# Daily upkeep for a MegaMek dedicated server:
#  - restart MegaMek once a day, but never while someone is connected
#  - delete saves in archive/ once they are older than DELETE_AFTER_DAYS
# Run it as the megamek user:   bash daily-upkeep.sh
# Safe to run again, before or after docker-switch.sh. To change the time or the days, edit the two
# settings below and run it again. It never restarts MegaMek itself.
#
# Every day at RESTART_TIME (UTC) it checks the game port. Nobody connected: restart MegaMek.
# Someone connected: check again every 15 minutes, for up to 3 hours, then skip that day.
# Each result is logged:   journalctl -t megamek-restart

RESTART_TIME="09:00"   # UTC. 09:00 UTC = 4 AM Eastern, 1 AM Pacific, 10 AM Central Europe.
DELETE_AFTER_DAYS=90   # Saves move to archive/ at 30 days (set by save-backup.sh) and are deleted at this age.
SAVES=/srv/megamek/savegames
SERVICE=megamek.service

if ! systemctl cat "$SERVICE" >/dev/null 2>&1 && ! sudo docker inspect megamek >/dev/null 2>&1; then
    echo "STOPPED: there is no $SERVICE and no megamek container on this droplet. Nothing was changed."
    exit 1
fi

echo "== 1. Install the restart check (works for the Docker container or the systemd service)"
sudo tee /usr/local/bin/megamek-quiet-restart >/dev/null <<'SCRIPT'
#!/bin/bash
# Restart MegaMek when nobody is connected. Checks every CHECK_SECONDS until WAIT_SECONDS have passed.
# Works for the Docker container "megamek" or, if there is none, the systemd megamek.service.
CONTAINER=megamek
SERVICE=megamek.service
PORT=${PORT:-2346}
CHECK_SECONDS=${CHECK_SECONDS:-900}
WAIT_SECONDS=${WAIT_SECONDS:-10800}
in_docker() { docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true; }
count_players() {
    if in_docker; then
        # Game connections live in the container's network namespace; the host's ss cannot see them.
        nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$CONTAINER")" -n \
            ss -Htn state established "( sport = :$PORT )" | wc -l
    else
        ss -Htn state established "( sport = :$PORT )" | wc -l
    fi
}
restart_megamek() { if in_docker; then docker restart "$CONTAINER" >/dev/null; else systemctl restart "$SERVICE"; fi; }
deadline=$(( $(date +%s) + WAIT_SECONDS ))
while true; do
    players=$(count_players)
    if [ "$players" -eq 0 ]; then
        restart_megamek
        logger -t megamek-restart "Restarted MegaMek: nobody was connected on port $PORT"
        exit 0
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        logger -t megamek-restart "Skipped today's restart: $players connection(s) still open on port $PORT"
        exit 0
    fi
    logger -t megamek-restart "Waiting: $players connection(s) open on port $PORT, checking again later"
    sleep "$CHECK_SECONDS"
done
SCRIPT
sudo chmod 755 /usr/local/bin/megamek-quiet-restart

echo "== 2. Schedule it every day at $RESTART_TIME UTC"
sudo tee /etc/systemd/system/megamek-restart.service >/dev/null <<'UNIT'
[Unit]
Description=Restart MegaMek when nobody is connected

[Service]
Type=oneshot
ExecStart=/usr/local/bin/megamek-quiet-restart
UNIT
sudo tee /etc/systemd/system/megamek-restart.timer >/dev/null <<UNIT
[Unit]
Description=Daily MegaMek restart at $RESTART_TIME UTC

[Timer]
OnCalendar=*-*-* $RESTART_TIME:00 UTC
Persistent=false

[Install]
WantedBy=timers.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable --now megamek-restart.timer

echo "== 3. Each night at 04:30 UTC, delete saves in archive/ older than $DELETE_AFTER_DAYS days"
CLEAN_COMMAND="find $SAVES/archive -type f -name '*.sav.gz' -mtime +$DELETE_AFTER_DAYS -delete; find $SAVES/archive -mindepth 1 -type d -empty -delete"
if [ -e /etc/cron.d/megamek-saves ]; then
    # After docker-switch.sh the save jobs run as root from /etc/cron.d; update the delete line there.
    sudo sed -i "\#$SAVES/archive -type f#c\\30 4 * * * root $CLEAN_COMMAND" /etc/cron.d/megamek-saves
    grep -F "$SAVES/archive -type f" /etc/cron.d/megamek-saves
else
    ( crontab -l 2>/dev/null | grep -v -F "$SAVES/archive -type f" ; echo "30 4 * * * $CLEAN_COMMAND" ) | crontab -
    crontab -l | grep -F "$SAVES/archive -type f"
fi

echo "== Done. Next restart:"
systemctl list-timers megamek-restart.timer --no-pager | head -2
