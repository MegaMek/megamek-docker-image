#!/bin/bash
# Move a MegaMek dedicated server from the systemd service to the official Docker image.
# Run with:   sudo bash docker-switch.sh ghcr.io/megamek/megamek:<version tag>
#   for example ghcr.io/megamek/megamek:v0.51.01.15. The image is required, and it must be a pinned
#   version tag: latest/core is the newest Core release and experimental can be OLDER than that.
#   Memory: MEMORY=1536m sudo -E bash docker-switch.sh ...   (default 768m)
#   If the old service starts MegaMek with more than "-dedicated -port 2346" (a -password, say), it stops
#   and lists them; PASS_OPTIONS=1 sudo -E bash docker-switch.sh ... passes them to the container.
#   Safe to run again: with the same image already running it leaves MegaMek alone.
# Needs save-backup.sh, saves-page.sh and daily-upkeep.sh to have run first.
#
# Undo (back to the systemd service):
#   sudo docker rm -f megamek
#   sudo chown -R megamek:megamek /srv/megamek/savegames
#   sudo rm /etc/cron.d/megamek-saves    (then run save-backup.sh and daily-upkeep.sh again for the cron lines)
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
container_running() { command -v docker >/dev/null && docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true; }
# Count players wherever MegaMek runs now: in the container (its own network namespace) or the old service.
count_players() {
    if container_running; then
        nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$CONTAINER")" -n ss -Htn state established '( sport = :2346 )' | wc -l
    else
        ss -Htn state established '( sport = :2346 )' | wc -l
    fi
}
RUNNING_IMAGE=""
container_running && RUNNING_IMAGE=$(docker inspect -f '{{.Config.Image}}' "$CONTAINER")
PLAYERS=$(count_players)
if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ] && [ "$RUNNING_IMAGE" != "$IMAGE" ]; then
    echo "STOPPED: $PLAYERS connection(s) on port 2346. Nothing was changed."
    exit 1
fi

# Start options of the old service: the container gets the image's "-dedicated -port 2346" unless told otherwise.
COMMAND=()
if [ -z "$RUNNING_IMAGE" ] && systemctl cat megamek.service >/dev/null 2>&1; then
    OLD_ARGS=$(systemctl show -p ExecStart --value megamek.service | grep -o 'MegaMek.jar[^;]*' | head -1 | sed 's/^MegaMek.jar *//; s/ *$//')
    EXTRA_ARGS=$(echo " $OLD_ARGS " | sed 's/ -dedicated / /; s/ -port 2346 / /' | xargs)
    if [ -n "$EXTRA_ARGS" ]; then
        if [ "${PASS_OPTIONS:-0}" != "1" ]; then
            echo "STOPPED: the old service starts MegaMek with: $OLD_ARGS"
            echo "   The container would drop: $EXTRA_ARGS"
            echo "   Run again with PASS_OPTIONS=1 to pass them on. Nothing was changed."
            exit 1
        fi
        # shellcheck disable=SC2206
        COMMAND=(-dedicated -port 2346 $EXTRA_ARGS)
        echo "   passing the old service's options to the container: ${COMMAND[*]}"
    fi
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
cat > /usr/local/bin/megamek-archive-saves <<'SCRIPT'
#!/bin/bash
# Move saves older than 30 days into archive/. Never overwrites: if archive/ already has a save with
# that name, this one is kept as <name>-<date it was saved>.sav.gz instead.
SAVES=/srv/megamek/savegames
find "$SAVES" -maxdepth 1 -type f -name '*.sav.gz' -mtime +30 -print0 |
while IFS= read -r -d '' file; do
    name=$(basename "$file")
    target="$SAVES/archive/$name"
    if [ -e "$target" ]; then
        target="$SAVES/archive/${name%.sav.gz}-$(date -r "$file" +%Y%m%d-%H%M).sav.gz"
        [ -e "$target" ] && continue
    fi
    mv -n -- "$file" "$target"
done
SCRIPT
chmod 755 /usr/local/bin/megamek-archive-saves
# Keep the delete age daily-upkeep.sh set, if it set one.
DELETE_LINE=$(crontab -u megamek -l 2>/dev/null | grep -F '/srv/megamek/savegames/archive -type f' | head -1)
DELETE_LINE=${DELETE_LINE:-"30 4 * * * find /srv/megamek/savegames/archive -type f -name '*.sav.gz' -mtime +90 -delete; find /srv/megamek/savegames/archive -mindepth 1 -type d -empty -delete"}
if [ ! -e /etc/cron.d/megamek-saves ]; then
    {
        echo "# MegaMek saves: move to archive/ at 30 days, delete from archive/ later (age set by daily-upkeep.sh)."
        echo "20 4 * * * root /usr/local/bin/megamek-archive-saves"
        echo "$DELETE_LINE" | sed 's/^\(\S* \S* \S* \S* \S*\) /\1 root /'
    } > /etc/cron.d/megamek-saves
    chmod 644 /etc/cron.d/megamek-saves
else
    sed -i 's#^20 4 \* \* \* root find /srv/megamek/savegames -maxdepth 1 .*#20 4 * * * root /usr/local/bin/megamek-archive-saves#' /etc/cron.d/megamek-saves
fi
if crontab -u megamek -l >/dev/null 2>&1; then
    crontab -u megamek -l | grep -v -F '/srv/megamek/savegames' | grep -v -F 'megamek-archive-saves' | crontab -u megamek - || true
fi

if [ "$RUNNING_IMAGE" != "$IMAGE" ]; then
    # The download can take minutes; count again right before MegaMek goes down.
    PLAYERS=$(count_players)
    if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ]; then
        echo "STOPPED before the switch: $PLAYERS connection(s) on port 2346 now. MegaMek was not stopped;"
        echo "   Docker, the image, folder owners and the save jobs are set up. Run again when the server is empty."
        exit 1
    fi
fi

echo "== 5. Stop the old service (kept installed, but off, so it can be turned back on)"
systemctl disable --now megamek.service >/dev/null 2>&1 || true
systemctl reset-failed megamek.service >/dev/null 2>&1 || true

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
    "$IMAGE" "${COMMAND[@]}" >/dev/null
put_old_service_back() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    chown -R megamek:megamek /srv/megamek/savegames
    systemctl enable --now megamek.service
}
LISTENING=0
for second in $(seq 1 120); do
    # Docker opens 2346 on the host at once; only inside the container does it show MegaMek itself listening.
    container_pid=$(docker inspect -f '{{.State.Pid}}' "$CONTAINER" 2>/dev/null || echo 0)
    if [ "$container_pid" != "0" ] && nsenter -t "$container_pid" -n ss -Htln '( sport = :2346 )' | grep -q .; then
        echo "   MegaMek is listening ($second s)"
        LISTENING=1
        break
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]; then
        echo "MegaMek stopped while starting. Last log lines:"
        docker logs --tail 20 "$CONTAINER"
        echo "Turning the old service back on."
        put_old_service_back
        exit 1
    fi
    sleep 1
done
if [ "$LISTENING" != 1 ]; then
    echo "MegaMek did not start listening within 120 s. Last log lines:"
    docker logs --tail 20 "$CONTAINER" 2>&1 || true
    tail -n 20 /srv/megamek/logs/megamek.log 2>/dev/null || true
    echo "Turning the old service back on."
    put_old_service_back
    exit 1
fi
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
echo "   players connected right now (inside the container): $(count_players)"

echo "== Done."
docker ps --filter "name=$CONTAINER" --format '   {{.Names}}  {{.Image}}  {{.Status}}  {{.Ports}}'
