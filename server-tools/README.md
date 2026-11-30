# Server tools

Scripts for looking after a MegaMek dedicated server on Ubuntu. The MegaMek Team uses them on its own
servers. They suit a server set up with the
[installation guide](https://megamek.org/dedicated-servers/install.html): a user named `megamek`, and
MegaMek run by a systemd service named `megamek.service`.

Each script says what it will do, stops with "Nothing was changed" if something is not as expected,
and is safe to run again. Copy a script to the server, then run it as shown. Scripts that change the
system ask for your sudo password.

## What each script does

| Script | Run as | What it does |
|---|---|---|
| `save-backup.sh <name>` | `bash save-backup.sh game.example.com` | Keeps saves in one folder, `/srv/megamek/savegames`, that every MegaMek version shares. Moves the saves you have now into it. Lists them at `https://<name>/backup/` with nginx, and turns on HTTPS with Let's Encrypt. Moves saves older than 30 days into `archive/` each night. |
| `saves-page.sh` | `bash saves-page.sh` | Turns the `/backup/` listing into a styled page with a table of saves. Download links stay the same. |
| `daily-upkeep.sh` | `bash daily-upkeep.sh` | Restarts MegaMek once a day at 09:00 UTC, but only when nobody is connected. If someone is, it checks again every 15 minutes for up to 3 hours, then skips that day. Deletes saves in `archive/` once they are 90 days old. |
| `os-upgrade-1-prepare.sh` | `sudo bash os-upgrade-1-prepare.sh` | Gets ready for an Ubuntu upgrade: adds a 2 GB swap file, stops MegaMek, installs every update, and reboots. |
| `os-upgrade-2-release.sh` | `sudo bash os-upgrade-2-release.sh` | Moves up one Ubuntu LTS release (20.04 to 22.04, or 22.04 to 24.04) and reboots. Run it once per step. |
| `os-upgrade-3-tidy.sh` | `sudo bash os-upgrade-3-tidy.sh` | After the last upgrade: turns DigitalOcean's agent sources back on, installs the last updates, removes Java 11 and 17, and tests certificate renewal. |
| `docker-switch.sh <image>` | `sudo bash docker-switch.sh ghcr.io/megamek/megamek:v0.51.01.15` | Moves MegaMek from the systemd service to the Docker image. Keeps the saves folder, the `/backup/` page and the daily restart working. |

## Which order

**Keep running MegaMek as a service (no Docker):**

1. `save-backup.sh <your server's name>`
2. `saves-page.sh`
3. `daily-upkeep.sh`

**Upgrade Ubuntu (for example 20.04 to 24.04):**

1. Take a snapshot of the server first, so you can undo everything.
2. `os-upgrade-1-prepare.sh`, wait for the reboot.
3. `os-upgrade-2-release.sh`, wait for the reboot. Run it again for each further step.
4. `os-upgrade-3-tidy.sh`

**Move to Docker:** do the three service steps first, then `docker-switch.sh <image>`.

## What the scripts ask

- **Your sudo password**, once per run.
- **`save-backup.sh` runs certbot**, which asks for an email address and for you to accept the
  Let's Encrypt terms. Your server's name must already point at the server in DNS, or the
  certificate cannot be issued.
- **`docker-switch.sh` needs the image with a version tag.** Use the same version your players use.

## Things to know

- **Restarts check for players first.** The scripts that stop or restart MegaMek refuse to do it
  while someone is connected.
- **Pin a version tag.** `latest` and `core` are the newest Core release. `experimental` is the
  newest Experimental release, which can be older than `latest`. A server should run exactly the
  version its players use, so give the version tag, for example `v0.51.01.15`.
- **Memory.** In a container, Java uses a quarter of the server's memory unless told otherwise.
  `docker-switch.sh` gives MegaMek 768 MB. For another amount:
  `sudo MEMORY=1536m bash docker-switch.sh ghcr.io/megamek/megamek:v0.51.01.15`
- **In Docker, the container's user (999) owns the save, user data and log folders.** On the host
  that number may show as another name, such as `systemd-coredump`. That is expected. The nightly
  save jobs then run as root, from `/etc/cron.d/megamek-saves`.
- **MegaMek's log in Docker** is `/srv/megamek/logs/megamek.log`.
- **DigitalOcean's package mirror stops the Ubuntu upgrader** with "ubuntu-minimal could not be
  located". `os-upgrade-2-release.sh` switches to Ubuntu's own server first and keeps a copy of the
  original list.
- **During an upgrade, new SSH logins can time out for a few minutes** while the firewall packages
  are replaced. Your open session keeps working. Wait and try again.
- **The first player to join after a restart waits a few minutes** while MegaMek builds its unit list.

## How to undo

- **The Ubuntu upgrade:** restore the snapshot you took first.
- **The Docker switch** (back to the systemd service):

  ```bash
  sudo docker rm -f megamek
  sudo chown -R megamek:megamek /srv/megamek/savegames
  sudo rm /etc/cron.d/megamek-saves
  sudo systemctl enable --now megamek.service
  ```

  Then put the two nightly save jobs back in the `megamek` user's crontab (`crontab -e`):

  ```
  20 4 * * * find /srv/megamek/savegames -maxdepth 1 -type f -name '*.sav.gz' -mtime +30 -exec mv -t /srv/megamek/savegames/archive/ {} +
  30 4 * * * find /srv/megamek/savegames/archive -type f -name '*.sav.gz' -mtime +90 -delete; find /srv/megamek/savegames/archive -mindepth 1 -type d -empty -delete
  ```

  Do not run `save-backup.sh` again for this: it rewrites the nginx site and would drop the HTTPS
  settings certbot added.
- **The daily restart:** `sudo systemctl disable --now megamek-restart.timer`
- **The saves page:** `sudo cp /etc/nginx/sites-available/megamek-backup.before-saves-page /etc/nginx/sites-available/megamek-backup`
  then `sudo systemctl reload nginx`
