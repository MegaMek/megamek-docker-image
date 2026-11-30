#!/bin/bash
# Keep a MegaMek dedicated server's saved games across updates, and list them on a web page.
# For a droplet set up by https://megamek.org/dedicated-servers/install.html (systemd service
# "megamek", run as user "megamek" from /home/megamek/stable).
#
# Run it as the megamek user, with the server's name:
#     bash save-backup.sh game.example.com
# Safe to run again: it skips anything already done.

SAVES=/srv/megamek/savegames
HOME_DIR=/home/megamek
SERVICE=megamek.service
SERVER_NAME=${1:-}

if [ -z "$SERVER_NAME" ]; then
    echo "STOPPED: give the server's name, for example:  bash save-backup.sh game.example.com"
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

echo "== 1. Make one save folder that every MegaMek version shares"
sudo mkdir -p "$SAVES/archive"
sudo chown -R megamek:megamek /srv/megamek
sudo chmod 755 /srv/megamek "$SAVES" "$SAVES/archive"

echo "== 2. Stop the server and gather the saves already on the droplet"
sudo systemctl stop "$SERVICE"
for install_dir in "$HOME_DIR"/*/; do
    install_dir=${install_dir%/}
    save_dir="$install_dir/savegames"
    # Skip the "stable" link itself, and folders that are already linked or have no saves.
    if [ -L "$install_dir" ] || [ -L "$save_dir" ] || [ ! -d "$save_dir" ]; then
        continue
    fi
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

echo "== 4. List the saves on a web page at https://$SERVER_NAME/backup/"
sudo apt-get install -y -q nginx >/dev/null
sudo tee /etc/nginx/sites-available/megamek-backup >/dev/null <<NGINX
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
sudo ln -sf /etc/nginx/sites-available/megamek-backup /etc/nginx/sites-enabled/megamek-backup
sudo nginx -t && sudo systemctl reload nginx
if command -v ufw >/dev/null && sudo ufw status | grep -q "Status: active"; then
    sudo ufw allow 80/tcp
    sudo ufw allow 443/tcp
fi

echo "== 5. Turn on HTTPS (many browsers refuse plain http; the name must already point at this server in DNS)"
sudo apt-get install -y -q certbot python3-certbot-nginx >/dev/null
echo "   certbot asks for an email, the Let's Encrypt terms, and whether to redirect (pick 2)."
sudo certbot --nginx -d "$SERVER_NAME"

echo "== 6. Each night at 04:20, move saves older than 30 days into archive/"
CRON_LINE="20 4 * * * find $SAVES -maxdepth 1 -type f -name '*.sav.gz' -mtime +30 -exec mv -t $SAVES/archive/ {} +"
( crontab -l 2>/dev/null | grep -v -F "$SAVES -maxdepth 1" ; echo "$CRON_LINE" ) | crontab -

echo "== Done. Check:"
ls -l "$CURRENT/savegames"
sudo systemctl --no-pager --lines=0 status "$SERVICE" | head -3
