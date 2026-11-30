#!/bin/bash
# Move a MegaMek dedicated server from the systemd service to the official Docker image.
# Run with:   sudo bash docker-switch.sh ghcr.io/megamek/megamek:<version tag>
#   for example ghcr.io/megamek/megamek:v0.51.01.15. The image is required, and it must be a pinned
#   version tag: latest/core is the newest Core release and experimental can be OLDER than that.
#   Memory: MEMORY=1536m sudo -E bash docker-switch.sh ...   (default 768m)
# Needs save-backup.sh, saves-page.sh and daily-upkeep.sh to have run first.
#
# Undo (back to the systemd service):
#   sudo docker rm -f megamek
#   sudo chown -R megamek:megamek /srv/megamek/savegames
#   sudo rm /etc/cron.d/megamek-saves    (and put the two save lines back in the megamek crontab)
#   sudo systemctl enable --now megamek.service
set -e

IMAGE=${1:-}
MEMORY=${MEMORY:-768m}
if [ -z "$IMAGE" ]; then
    echo "STOPPED: give the image, for example:  sudo bash docker-switch.sh ghcr.io/megamek/megamek:v0.51.01.15. Nothing was changed."
    exit 1
fi
if ! [[ "$MEMORY" =~ ^[0-9]+[mMgG]$ ]]; then
    echo "STOPPED: MEMORY must look like 768m or 2g. Nothing was changed."
    exit 1
fi
CONTAINER=megamek
CONTAINER_UID=999          # the megamek user inside the image
SITE_FILE=/etc/nginx/sites-available/megamek-backup   # made by save-backup.sh

IMAGE_TAG=${IMAGE##*:}
if [ "$IMAGE_TAG" = "$IMAGE" ] || [[ "$IMAGE_TAG" == */* ]] || [[ "$IMAGE_TAG" =~ ^(latest|core|experimental)$ ]]; then
    echo "STOPPED: pin a version tag, for example ghcr.io/megamek/megamek:v0.51.01.15. Nothing was changed."
    exit 1
fi
for needed in "$SITE_FILE" /usr/local/bin/megamek-quiet-restart /srv/megamek/savegames; do
    if [ ! -e "$needed" ]; then
        echo "STOPPED: $needed is missing. Run the earlier droplet scripts first. Nothing was changed."
        exit 1
    fi
done
# Count players wherever MegaMek runs now: in the container (its own network namespace) or the old service.
if command -v docker >/dev/null && docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true; then
    PLAYERS=$(nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$CONTAINER")" -n ss -Htn state established '( sport = :2346 )' | wc -l)
    RUNNING_IMAGE=$(docker inspect -f '{{.Config.Image}}' "$CONTAINER")
else
    PLAYERS=$(ss -Htn state established '( sport = :2346 )' | wc -l)
    RUNNING_IMAGE=""
fi
if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ] && [ "$RUNNING_IMAGE" != "$IMAGE" ]; then
    echo "STOPPED: $PLAYERS connection(s) on port 2346. Nothing was changed."
    exit 1
fi

echo "== 1. Install Docker (Ubuntu's own package)"
export DEBIAN_FRONTEND=noninteractive
if ! command -v docker >/dev/null; then
    apt-get update -q >/dev/null
    apt-get install -y -q docker.io >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker --version

echo "== 2. Download $IMAGE (MegaMek keeps running meanwhile)"
docker pull -q "$IMAGE"

echo "== 3. Folders the container writes to belong to its user ($CONTAINER_UID)"
mkdir -p /srv/megamek/userdata /srv/megamek/logs
chown -R "$CONTAINER_UID:$CONTAINER_UID" /srv/megamek/savegames /srv/megamek/userdata /srv/megamek/logs
chmod 755 /srv/megamek/savegames /srv/megamek/userdata /srv/megamek/logs

echo "== 4. Nightly save jobs run as root now (the megamek user can no longer move those files)"
cat > /etc/cron.d/megamek-saves <<'CRON'
# MegaMek saves: move to archive/ at 30 days, delete from archive/ at 90 days.
20 4 * * * root find /srv/megamek/savegames -maxdepth 1 -type f -name '*.sav.gz' -mtime +30 -exec mv -t /srv/megamek/savegames/archive/ {} +
30 4 * * * root find /srv/megamek/savegames/archive -type f -name '*.sav.gz' -mtime +90 -delete; find /srv/megamek/savegames/archive -mindepth 1 -type d -empty -delete
CRON
chmod 644 /etc/cron.d/megamek-saves
if crontab -u megamek -l >/dev/null 2>&1; then
    crontab -u megamek -l | grep -v -F '/srv/megamek/savegames' | crontab -u megamek - || true
fi

echo "== 5. Stop the old service (kept installed, but off, so it can be turned back on)"
systemctl disable --now megamek.service >/dev/null 2>&1 || true

echo "== 6. Start MegaMek in Docker"
if [ "$RUNNING_IMAGE" = "$IMAGE" ]; then
    echo "   already running $IMAGE; left alone so no game is cut off"
else
docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
docker run -d --name "$CONTAINER" --restart unless-stopped \
    -p 2346:2346 \
    -e JAVA_TOOL_OPTIONS="-Xms$MEMORY -Xmx$MEMORY" \
    -v /srv/megamek/savegames:/app/savegames \
    -v /srv/megamek/userdata:/app/userdata \
    -v /srv/megamek/logs:/app/logs \
    "$IMAGE" >/dev/null
for second in $(seq 1 120); do
    # Docker opens 2346 on the host at once; only inside the container does it show MegaMek itself listening.
    container_pid=$(docker inspect -f '{{.State.Pid}}' "$CONTAINER" 2>/dev/null || echo 0)
    if [ "$container_pid" != "0" ] && nsenter -t "$container_pid" -n ss -Htln '( sport = :2346 )' | grep -q .; then
        echo "   MegaMek is listening ($second s)"
        break
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]; then
        echo "MegaMek stopped while starting. Last log lines:"
        docker logs --tail 20 "$CONTAINER"
        echo "Turning the old service back on."
        docker rm -f "$CONTAINER" >/dev/null
        chown -R megamek:megamek /srv/megamek/savegames
        systemctl enable --now megamek.service
        exit 1
    fi
    sleep 1
done
fi

echo "== 7. Daily restart: check for players inside the container, restart the container"
cat > /usr/local/bin/megamek-quiet-restart <<'SCRIPT'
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
chmod 755 /usr/local/bin/megamek-quiet-restart
echo "   players connected right now (inside the container): $(nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$CONTAINER")" -n ss -Htn state established '( sport = :2346 )' | wc -l)"

echo "== Done."
docker ps --filter "name=$CONTAINER" --format '   {{.Names}}  {{.Image}}  {{.Status}}  {{.Ports}}'
