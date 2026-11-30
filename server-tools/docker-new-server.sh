#!/bin/bash
# Set up a brand-new MegaMek dedicated server on Docker, the way the MegaMek Team runs its own servers.
# For a fresh Ubuntu 24.04 server with nothing MegaMek on it yet. (Already running MegaMek as a systemd
# service? Use save-backup.sh, saves-page.sh, daily-upkeep.sh and docker-switch.sh instead.)
#
# Run with:   sudo bash docker-new-server.sh <server name> <image>
#   for example:  sudo bash docker-new-server.sh game.example.com ghcr.io/megamek/megamek:v0.51.01.15
#   Memory:       sudo MEMORY=1536m bash docker-new-server.sh ...   (default 768m)
#   Opt out:      sudo NO_STATUS=1 bash ...        no /status page, and port 2347 is not mapped at all
#                 sudo NO_PUBLIC_SAVES=1 bash ...  saves stay on the server; no public /backup/ list
#                                                  (then skip saves-page.sh)
# Then, as your normal user:   bash saves-page.sh   and   bash daily-upkeep.sh
#
# It sets up: Docker, the MegaMek container (pinned version, saves/userdata/logs folders on the server,
# restart after reboot, Docker updates do not restart it), nginx with HTTPS (certbot asks you a few
# questions), a public /backup/ list of saves (anyone can download them), a /status location the MegaMek
# websites can read (it answers 502 until MegaMek runs with -statusport; counts only, never names), the
# firewall, and nightly jobs that archive saves at 30 days and delete them at 90.
# Safe to run again: it skips what is already done and never replaces a running container.
set -e

SERVER_NAME=${1:-}
IMAGE=${2:-}
MEMORY=${MEMORY:-768m}
NO_STATUS=${NO_STATUS:-0}
NO_PUBLIC_SAVES=${NO_PUBLIC_SAVES:-0}
CONTAINER=megamek
CONTAINER_UID=999          # the megamek user inside the image
SAVES=/srv/megamek/savegames
SITE_FILE=/etc/nginx/sites-available/megamek-backup

if [ "$(id -u)" != "0" ]; then
    echo "STOPPED: run it with sudo:  sudo bash docker-new-server.sh <server name> <image>. Nothing was changed."
    exit 1
fi
if [ -z "$SERVER_NAME" ] || [ -z "$IMAGE" ]; then
    echo "STOPPED: give the server's name and the image, for example:"
    echo "  sudo bash docker-new-server.sh game.example.com ghcr.io/megamek/megamek:v0.51.01.15"
    echo "Nothing was changed."
    exit 1
fi
IMAGE_TAG=${IMAGE##*:}
if [ "$IMAGE_TAG" = "$IMAGE" ] || [[ "$IMAGE_TAG" == */* ]] || [[ "$IMAGE_TAG" =~ ^(latest|core|experimental)$ ]]; then
    echo "STOPPED: pin a version tag, for example ghcr.io/megamek/megamek:v0.51.01.15."
    echo "  latest/core is the newest Core release, and experimental can be older. Nothing was changed."
    exit 1
fi
if ! [[ "$MEMORY" =~ ^[0-9]+[mMgG]$ ]]; then
    echo "STOPPED: MEMORY must look like 768m or 2g. Nothing was changed."
    exit 1
fi
if systemctl is-active --quiet megamek.service 2>/dev/null; then
    echo "STOPPED: MegaMek already runs here as megamek.service. Use docker-switch.sh to move it to Docker."
    echo "Nothing was changed."
    exit 1
fi

echo "== 1. Install Docker, nginx and certbot (Ubuntu's own packages)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q >/dev/null
apt-get install -y -q docker.io nginx certbot python3-certbot-nginx >/dev/null
systemctl enable --now docker >/dev/null 2>&1 || true
docker --version

echo "== 2. Docker live-restore, so a Docker update (for example a security update) does not restart MegaMek"
if [ ! -f /etc/docker/daemon.json ]; then
    printf '{\n  "live-restore": true\n}\n' > /etc/docker/daemon.json
    systemctl reload docker
elif ! grep -q '"live-restore"' /etc/docker/daemon.json; then
    echo "   /etc/docker/daemon.json has other settings; add \"live-restore\": true to it by hand."
fi

echo "== 3. Folders for saves, custom data and logs (owned by the container's user, $CONTAINER_UID)"
mkdir -p "$SAVES/archive" /srv/megamek/userdata /srv/megamek/logs
chown -R "$CONTAINER_UID:$CONTAINER_UID" "$SAVES" /srv/megamek/userdata /srv/megamek/logs
chmod 755 /srv/megamek "$SAVES" "$SAVES/archive" /srv/megamek/userdata /srv/megamek/logs

echo "== 4. Start MegaMek ($IMAGE, $MEMORY of memory)"
if docker inspect "$CONTAINER" >/dev/null 2>&1; then
    echo "   a container named $CONTAINER already exists ($(docker inspect -f '{{.Config.Image}}' "$CONTAINER")); left as it is"
else
    docker pull -q "$IMAGE"
    STATUS_PORT_MAPPING=(-p 127.0.0.1:2347:2347)
    if [ "$NO_STATUS" = 1 ]; then STATUS_PORT_MAPPING=(); fi
    docker run -d --name "$CONTAINER" --restart unless-stopped \
        -p 2346:2346 \
        "${STATUS_PORT_MAPPING[@]}" \
        -e JAVA_TOOL_OPTIONS="-Xms$MEMORY -Xmx$MEMORY" \
        -v "$SAVES:/app/savegames" \
        -v /srv/megamek/userdata:/app/userdata \
        -v /srv/megamek/logs:/app/logs \
        "$IMAGE" >/dev/null
    listening=0
    for second in $(seq 1 120); do
        # Docker opens 2346 on the host at once; only inside the container does it show MegaMek itself listening.
        container_pid=$(docker inspect -f '{{.State.Pid}}' "$CONTAINER" 2>/dev/null || echo 0)
        if [ "$container_pid" != "0" ] && nsenter -t "$container_pid" -n ss -Htln '( sport = :2346 )' | grep -q .; then
            echo "   MegaMek is listening ($second s)"
            listening=1
            break
        fi
        sleep 1
    done
    if [ "$listening" != 1 ]; then
        echo "STOPPED: MegaMek did not start within 2 minutes. Last log lines:"
        docker logs --tail 20 "$CONTAINER" 2>&1 || true
        tail -n 20 /srv/megamek/logs/megamek.log 2>/dev/null || true
        echo "The container is left in place to look at; remove it with:  sudo docker rm -f $CONTAINER"
        exit 1
    fi
fi

echo "== 5. nginx: the saves list at /backup/ and /status for the MegaMek websites"
if [ "$NO_PUBLIC_SAVES" = 1 ]; then echo "   NO_PUBLIC_SAVES=1: no public /backup/ list; saves stay in $SAVES on the server"; fi
if [ "$NO_STATUS" = 1 ]; then echo "   NO_STATUS=1: no /status page"; fi
if [ "$NO_STATUS" != 1 ]; then
cat > /etc/nginx/conf.d/megamek-status-cors.conf <<'NGINX'
# Which websites may read /status: echo back the asking site if it is allowed, send nothing otherwise.
map $http_origin $megamek_status_cors {
    default "";
    "https://megamek.org" $http_origin;
    "https://megamek.games" $http_origin;
}
NGINX
cat > /etc/nginx/snippets/megamek-status.conf <<'NGINX'
# Live server status. 502 until MegaMek runs with -statusport 0.0.0.0:2347 (a version that has it).
location = /status {
    proxy_pass http://127.0.0.1:2347/status;
    proxy_connect_timeout 3s;
    proxy_read_timeout 3s;
    add_header Access-Control-Allow-Origin $megamek_status_cors always;
    add_header Vary Origin always;
    add_header Cache-Control "no-store" always;
}
NGINX
fi
if [ -e "$SITE_FILE" ]; then
    echo "   $SITE_FILE already exists; left as it is (it may hold HTTPS and saves-page settings)"
else
    HAD_DEFAULT=0
    [ -e /etc/nginx/sites-enabled/default ] && HAD_DEFAULT=1
    SAVES_BLOCK='    location = / {
        return 302 /backup/;
    }

    location /backup/ {
        alias /srv/megamek/savegames/;
        autoindex on;
        autoindex_exact_size off;
        autoindex_localtime on;
        default_type application/octet-stream;
    }
'
    STATUS_INCLUDE='    include snippets/megamek-status.conf;
'
    if [ "$NO_PUBLIC_SAVES" = 1 ]; then SAVES_BLOCK=''; fi
    if [ "$NO_STATUS" = 1 ]; then STATUS_INCLUDE=''; fi
    cat > "$SITE_FILE" <<NGINX
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name $SERVER_NAME;

$SAVES_BLOCK
$STATUS_INCLUDE
    location / {
        return 404;
    }
}
NGINX
    rm -f /etc/nginx/sites-enabled/default
    ln -sf "$SITE_FILE" /etc/nginx/sites-enabled/megamek-backup
    if ! nginx -t; then
        echo "STOPPED: nginx did not accept the new site. Removing it and putting nginx back as it was."
        rm -f /etc/nginx/sites-enabled/megamek-backup "$SITE_FILE"
        [ "$HAD_DEFAULT" = 1 ] && ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
        nginx -t && systemctl reload nginx
        exit 1
    fi
    systemctl reload nginx
fi

echo "== 6. Firewall: SSH, web (80 and 443) and the game port (2346). Port 2347 stays private."
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
    ufw allow OpenSSH >/dev/null
    ufw allow 80/tcp >/dev/null
    ufw allow 443/tcp >/dev/null
    ufw allow 2346 >/dev/null
    ufw status | sed -n '1,12p'
else
    echo "   ufw is not turned on; if your provider has its own firewall, open 80, 443 and 2346 there"
fi

echo "== 7. HTTPS (the name must already point at this server in DNS)"
if test -d "/etc/letsencrypt/live/$SERVER_NAME"; then
    echo "   a certificate for $SERVER_NAME already exists; certbot renews it by itself"
else
    echo "   certbot asks for an email, the Let's Encrypt terms, and whether to redirect (pick redirect)."
    certbot --nginx -d "$SERVER_NAME"
fi

echo "== 8. Each night: archive saves older than 30 days (never overwriting one there)"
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
if [ ! -e /etc/cron.d/megamek-saves ]; then
    cat > /etc/cron.d/megamek-saves <<'CRON'
# MegaMek saves: move to archive/ at 30 days (never overwriting), delete from archive/ at 90 days.
20 4 * * * root /usr/local/bin/megamek-archive-saves
30 4 * * * root find /srv/megamek/savegames/archive -type f -name '*.sav.gz' -mtime +90 -delete; find /srv/megamek/savegames/archive -mindepth 1 -type d -empty -delete
CRON
    chmod 644 /etc/cron.d/megamek-saves
fi

echo "== Done."
docker ps --filter "name=$CONTAINER" --format '   {{.Names}}  {{.Image}}  {{.Status}}  {{.Ports}}'
echo "   Next, as your normal user:  bash saves-page.sh   then   bash daily-upkeep.sh"
if [ "$NO_PUBLIC_SAVES" = 1 ]; then
    echo "   Saves stay on the server in $SAVES (not shared; skip saves-page.sh)."
else
    echo "   Saves (public: anyone can download them):  https://$SERVER_NAME/backup/"
fi
echo "   Game:  $SERVER_NAME port 2346"
