#!/bin/bash
# Daily upkeep for a MegaMek dedicated server:
#  - restart MegaMek once a day, but never while someone is connected
#  - delete saves in archive/ once they are older than DELETE_AFTER_DAYS
# Run it as the megamek user:   bash daily-upkeep.sh
# Safe to run again. To change the time or the days, edit the two settings below and run it again.
#
# Every day at RESTART_TIME (UTC) it checks the game port. Nobody connected: restart MegaMek.
# Someone connected: check again every 15 minutes, for up to 3 hours, then skip that day.
# Each result is logged:   journalctl -t megamek-restart

RESTART_TIME="09:00"   # UTC. 09:00 UTC = 4 AM Eastern, 1 AM Pacific, 10 AM Central Europe.
DELETE_AFTER_DAYS=90   # Saves move to archive/ at 30 days (set by save-backup.sh) and are deleted at this age.
SAVES=/srv/megamek/savegames
SERVICE=megamek.service

if ! systemctl cat "$SERVICE" >/dev/null 2>&1; then
    echo "STOPPED: there is no $SERVICE on this droplet. Nothing was changed."
    exit 1
fi

echo "== 1. Install the restart check"
sudo tee /usr/local/bin/megamek-quiet-restart >/dev/null <<'SCRIPT'
#!/bin/bash
# Restart MegaMek when nobody is connected. Checks every CHECK_SECONDS until WAIT_SECONDS have passed.
SERVICE=megamek.service
CHECK_SECONDS=${CHECK_SECONDS:-900}
WAIT_SECONDS=${WAIT_SECONDS:-10800}
PORT=$(systemctl show -p ExecStart "$SERVICE" | grep -o -- '-port [0-9]*' | awk '{print $2}' | head -1)
PORT=${PORT:-2346}
deadline=$(( $(date +%s) + WAIT_SECONDS ))
while true; do
    players=$(ss -Htn state established "( sport = :$PORT )" | wc -l)
    if [ "$players" -eq 0 ]; then
        systemctl restart "$SERVICE"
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
CLEAN_LINE="30 4 * * * find $SAVES/archive -type f -name '*.sav.gz' -mtime +$DELETE_AFTER_DAYS -delete; find $SAVES/archive -mindepth 1 -type d -empty -delete"
( crontab -l 2>/dev/null | grep -v -F "$SAVES/archive -type f" ; echo "$CLEAN_LINE" ) | crontab -
crontab -l | grep -F "$SAVES/archive -type f"

echo "== Done. Next restart:"
systemctl list-timers megamek-restart.timer --no-pager | head -2
