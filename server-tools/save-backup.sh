#!/bin/bash
# Keep a MegaMek dedicated server's saved games across updates, and list them on a web page.
# For a droplet set up by https://megamek.org/dedicated-servers/install.html (systemd service
# "megamek", run as user "megamek" from /home/megamek/stable).
#
# Run it as the megamek user, with the server's name:
#     bash save-backup.sh game.example.com
# Safe to run again: it skips what is already done, never overwrites the web server settings,
# and never stops MegaMek while someone is connected (override: SKIP_PLAYER_CHECK=1).
# It is for the systemd setup only; after docker-switch.sh it stops without changing anything.

SAVES=/srv/megamek/savegames
HOME_DIR=/home/megamek
SERVICE=megamek.service
SITE_FILE=/etc/nginx/sites-available/megamek-backup
SERVER_NAME=${1:-}

if [ -z "$SERVER_NAME" ]; then
    echo "STOPPED: give the server's name, for example:  bash save-backup.sh game.example.com"
    exit 1
fi
if command -v docker >/dev/null && sudo docker inspect megamek >/dev/null 2>&1; then
    echo "STOPPED: this server already runs MegaMek in Docker; its saves are set up. Nothing was changed."
    exit 1
fi

# The folder the service runs MegaMek from (normally /home/megamek/stable) is where saves land.
WORKING_DIR=$(systemctl show -p WorkingDirectory --value "$SERVICE")
CURRENT=$(readlink -f "$WORKING_DIR")
if [ -z "$WORKING_DIR" ] || [ ! -f "$CURRENT/MegaMek.jar" ]; then
    echo "STOPPED: could not find MegaMek.jar in the service's folder ($WORKING_DIR). Nothing was changed."
    exit 1
fi
echo "   the server runs from $WORKING_DIR -> $CURRENT"

# Save folders still to gather: real folders (not links) in each installed version.
TO_GATHER=()
for install_dir in "$HOME_DIR"/*/; do
    install_dir=${install_dir%/}
    save_dir="$install_dir/savegames"
    if [ -L "$install_dir" ] || [ -L "$save_dir" ] || [ ! -d "$save_dir" ]; then
        continue
    fi
    TO_GATHER+=("$install_dir")
done
if [ "${#TO_GATHER[@]}" -gt 0 ] || [ ! -L "$CURRENT/savegames" ]; then
    PLAYERS=$(ss -Htn state established '( sport = :2346 )' | wc -l)
    if [ "$PLAYERS" -gt 0 ] && [ "${SKIP_PLAYER_CHECK:-0}" != "1" ]; then
        echo "STOPPED: $PLAYERS connection(s) on port 2346, and this step restarts MegaMek. Nothing was changed."
        exit 1
    fi
fi

echo "== 1. Make one save folder that every MegaMek version shares"
sudo mkdir -p "$SAVES/archive"
sudo chown -R megamek:megamek /srv/megamek
sudo chmod 755 /srv/megamek "$SAVES" "$SAVES/archive"

if [ "${#TO_GATHER[@]}" -gt 0 ] || [ ! -L "$CURRENT/savegames" ]; then
    echo "== 2. Stop the server and gather the saves already on the droplet"
    sudo systemctl stop "$SERVICE"
    for install_dir in "${TO_GATHER[@]}"; do
        save_dir="$install_dir/savegames"
        if [ "$install_dir" = "$CURRENT" ]; then
            # Saves from the version running now go straight into the shared folder.
            cp -an "$save_dir"/. "$SAVES"/
            echo "   current version: $(basename "$install_dir") -> $SAVES"
        else
            # Saves from older versions go to archive/<version>, so nothing overwrites anything.
            mkdir -p "$SAVES/archive/$(basename "$install_dir")"
            cp -an "$save_dir"/. "$SAVES/archive/$(basename "$install_dir")"/
            echo "   old version: $(basename "$install_dir") -> $SAVES/archive/$(basename "$install_dir")"
        fi
        mv "$save_dir" "$save_dir.moved"
    done

    echo "== 3. Point the running version at the shared folder, then start the server"
    if [ ! -L "$CURRENT/savegames" ]; then
        ln -s "$SAVES" "$CURRENT/savegames"
    fi
    sudo systemctl start "$SERVICE"
else
    echo "== 2-3. Saves are already in the shared folder; MegaMek left running"
fi

echo "== 4. List the saves on a web page at https://$SERVER_NAME/backup/"
sudo apt-get install -y -q nginx >/dev/null
if [ -e "$SITE_FILE" ]; then
    echo "   $SITE_FILE already exists; left as it is (it may hold HTTPS and saves-page settings)"
else
    HAD_DEFAULT=0
    [ -e /etc/nginx/sites-enabled/default ] && HAD_DEFAULT=1
    sudo tee "$SITE_FILE" >/dev/null <<NGINX
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name $SERVER_NAME;

    location = / {
        return 302 /backup/;
    }

    location /backup/ {
        alias /srv/megamek/savegames/;
        autoindex on;
        autoindex_exact_size off;
        autoindex_localtime on;
        default_type application/octet-stream;
    }

    location / {
        return 404;
    }
}
NGINX
    sudo rm -f /etc/nginx/sites-enabled/default
    sudo ln -sf "$SITE_FILE" /etc/nginx/sites-enabled/megamek-backup
    if ! sudo nginx -t; then
        echo "STOPPED: nginx did not accept the new site. Removing it and putting nginx back as it was."
        sudo rm -f /etc/nginx/sites-enabled/megamek-backup "$SITE_FILE"
        [ "$HAD_DEFAULT" = 1 ] && sudo ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
        exit 1
    fi
    sudo systemctl reload nginx
fi
if command -v ufw >/dev/null && sudo ufw status | grep -q "Status: active"; then
    sudo ufw allow 80/tcp
    sudo ufw allow 443/tcp
fi

echo "== 5. Turn on HTTPS (many browsers refuse plain http; the name must already point at this server in DNS)"
if sudo test -d "/etc/letsencrypt/live/$SERVER_NAME"; then
    echo "   a certificate for $SERVER_NAME already exists; certbot renews it by itself"
else
    sudo apt-get install -y -q certbot python3-certbot-nginx >/dev/null
    echo "   certbot asks for an email, the Let's Encrypt terms, and whether to redirect (pick 2)."
    sudo certbot --nginx -d "$SERVER_NAME"
fi

echo "== 6. Each night at 04:20, move saves older than 30 days into archive/ (never overwriting one there)"
sudo tee /usr/local/bin/megamek-archive-saves >/dev/null <<'SCRIPT'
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
sudo chmod 755 /usr/local/bin/megamek-archive-saves
if [ -e /etc/cron.d/megamek-saves ]; then
    echo "   /etc/cron.d/megamek-saves runs the save jobs already"
else
    CRON_LINE="20 4 * * * /usr/local/bin/megamek-archive-saves"
    ( crontab -l 2>/dev/null | grep -v -F "$SAVES -maxdepth 1" | grep -v -F 'megamek-archive-saves' ; echo "$CRON_LINE" ) | crontab -
fi

echo "== Done. Check:"
ls -l "$CURRENT/savegames"
sudo systemctl --no-pager --lines=0 status "$SERVICE" | head -3
