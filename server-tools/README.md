# Server tools

Scripts for looking after a MegaMek dedicated server on Ubuntu. The MegaMek Team uses them on its own
servers. They suit a server set up with the
[installation guide](https://megamek.org/dedicated-servers/install.html): a user named `megamek`, and
MegaMek run by a systemd service named `megamek.service`. For a brand-new server, `docker-new-server.sh`
sets everything up on Docker in one go.

## What you need

- **Ubuntu 24.04 LTS.** That is what these scripts are tested on. The service scripts and the upgrade
  scripts also ran on 20.04 and 22.04 on the way up; 22.04 should work for the rest, but is not tested.
  Other Linux systems are not supported: the scripts use `apt`, `systemd`, `ufw` and Ubuntu's own
  `docker.io`, `nginx` and `certbot` packages.
- **A 64-bit server**, Intel/AMD (`amd64`) or ARM (`arm64`); the image is built for both.
- **1 CPU and 1 GB of memory at least**, and about 25 GB of disk. MegaMek gets 768 MB; with 1 GB, add
  the 2 GB swap file (`os-upgrade-1-prepare.sh` adds one).
- **A user with sudo** that you log in as by SSH, not `root`.
- **A DNS name pointing at the server** (for example `game.example.com`), for HTTPS and the saves page.
- **Open ports:** 22 (SSH), 80 and 443 (web, certificate renewal) and 2346 (the game). If your provider
  has its own firewall, open them there too. Port 2347 must stay closed; it is only for the local
  web server.
- **For the service (non-Docker) setup:** Java 21 (`sudo apt install openjdk-21-jre-headless`).

Each script says what it will do and stops with "Nothing was changed" if something is not as
expected. Copy a script to the server, then run it as shown. Scripts that change the system ask for
your sudo password.

**Safe to run again:** `save-backup.sh`, `saves-page.sh`, `daily-upkeep.sh`, `os-upgrade-3-tidy.sh`,
`docker-new-server.sh` and `docker-switch.sh`. They skip what is already done, and none of them overwrites the nginx site
or the HTTPS settings. `save-backup.sh` stops at once on a server already moved to Docker.
`os-upgrade-1-prepare.sh` and `os-upgrade-2-release.sh` reboot the server each time, so run them only
as part of an upgrade.

## What each script does

| Script | Run as | What it does |
|---|---|---|
| `save-backup.sh <name>` | `bash save-backup.sh game.example.com` | Keeps saves in one folder, `/srv/megamek/savegames`, that every MegaMek version shares. Moves the saves you have now into it. Lists them at `https://<name>/backup/` with nginx, and turns on HTTPS with Let's Encrypt. Moves saves older than 30 days into `archive/` each night. |
| `saves-page.sh` | `bash saves-page.sh` | Turns the `/backup/` listing into a styled page with a table of saves. Download links stay the same. |
| `daily-upkeep.sh` | `bash daily-upkeep.sh` | Restarts MegaMek once a day at 09:00 UTC, but only when nobody is connected. If someone is, it checks again every 15 minutes for up to 3 hours, then skips that day. Deletes saves in `archive/` once they are 90 days old. |
| `os-upgrade-1-prepare.sh` | `sudo bash os-upgrade-1-prepare.sh` | Gets ready for an Ubuntu upgrade: adds a 2 GB swap file, stops MegaMek, installs every update, and reboots. |
| `os-upgrade-2-release.sh` | `sudo bash os-upgrade-2-release.sh` | Moves up one Ubuntu LTS release (20.04 to 22.04, or 22.04 to 24.04) and reboots. Run it once per step. |
| `os-upgrade-3-tidy.sh` | `sudo bash os-upgrade-3-tidy.sh` | After the last upgrade: turns DigitalOcean's agent sources back on, installs the last updates, removes Java 11 and 17 (only if Java 21 is installed or MegaMek runs in Docker), and tests certificate renewal. |
| `docker-new-server.sh <name> <image>` | `sudo bash docker-new-server.sh game.example.com ghcr.io/megamek/megamek:v0.51.01.15` | For a brand-new server with nothing MegaMek on it. Installs Docker, nginx and certbot, starts MegaMek in Docker on a pinned version (saves, custom data and logs kept in `/srv/megamek`, restart after reboot, Docker live-restore), lists saves at `https://<name>/backup/`, adds `/status` for the MegaMek websites, opens the firewall, turns on HTTPS, and sets the nightly save jobs. Then run `saves-page.sh` and `daily-upkeep.sh`. |
| `docker-switch.sh <image>` | `sudo bash docker-switch.sh ghcr.io/megamek/megamek:v0.51.01.15` | Moves MegaMek from the systemd service to the Docker image. Keeps the saves folder, the `/backup/` page and the daily restart working. Stops if the service starts MegaMek with more than `-dedicated -port 2346` (a `-password`, say); `PASS_OPTIONS=1` passes those on. If MegaMek does not start in the container within 2 minutes, it turns the old service back on. |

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

**Brand-new server on Docker:**

1. `sudo bash docker-new-server.sh <your server's name> <image>`
2. `bash saves-page.sh`
3. `bash daily-upkeep.sh`

## What the scripts ask

- **Your sudo password**, once per run.
- **`save-backup.sh` and `docker-new-server.sh` run certbot**, which asks for an email address and for you to accept the
  Let's Encrypt terms. Your server's name must already point at the server in DNS, or the
  certificate cannot be issued.
- **`docker-switch.sh` needs the image with a version tag.** Use the same version your players use.

## What these scripts set up and share

Read this before you run them. You can turn off anything you don't want (see "Opting out" below).

**What anyone on the internet can see**

- **The game port, 2346**, the same as any MegaMek server.
- **Every saved game, at `https://<your server>/backup/`** (and the list behind it at `/backup-list/`).
  Anyone can download them, with no login. A save holds the whole game: the units, the map, where
  everything stands, and any names players typed. MegaMek also saves by itself at the start of every
  round (`autosave.sav.gz`; no game option turns that one off), and those autosaves are public too.
  **So in a double-blind game, anyone can see the hidden units while it is being played.** Tell your
  players, or turn this off.
- **A status page, at `https://<your server>/status`** (set up by `docker-new-server.sh` only), once
  MegaMek runs with `-statusport` (a version that has it, MegaMek/megamek#9832). It shows the MegaMek version, whether a game is in the lobby or
  running, the round and phase, how many players, bots and observers are on, and whether the server
  has a password. It never shows player names or addresses. Any visitor can read it, and the
  megamek.org and megamek.games pages are allowed to read it from a player's browser, to show which
  servers have a game going. Until MegaMek has the option, the address answers "502" and shows
  nothing.

**What goes to outside services**

- **Let's Encrypt** gets your server's name, and the email address you give certbot, which it uses
  for certificate warnings. To give no email, see "Opting out".
- **The official MegaMek image has Sentry crash reporting turned on.** When MegaMek hits an error, a
  report goes to the MegaMek team. To turn it off, build your own image with `SENTRY_ENABLED=false`
  (see the main README).
- **Downloads:** the image from GitHub (`ghcr.io`) and Ubuntu packages from Ubuntu's servers.
- **Nothing is sent to megamek.org.** The scripts do not register your server anywhere. The websites
  only read `/status` from a visitor's own browser, and only if you list your server with them.

**What runs by itself, and what it deletes**

- **Every night at 04:20 UTC**, saves older than 30 days move into `archive/`.
- **Every night at 04:30 UTC**, saves in `archive/` older than 90 days are **deleted for good.**
- **Every day at 09:00 UTC**, MegaMek restarts, but only when nobody is connected.
- **Ubuntu's automatic security updates** keep running. With Docker, live-restore keeps MegaMek
  running through a Docker update.

**What is added to the server**

- Packages: `docker.io`, `nginx`, `certbot` and `python3-certbot-nginx`.
- Folders: `/srv/megamek/savegames`, `/srv/megamek/userdata`, `/srv/megamek/logs` and
  `/srv/megamek/www` (the saves page).
- Settings: the nginx site `/etc/nginx/sites-available/megamek-backup`, with
  `/etc/nginx/snippets/megamek-saves.conf`, `/etc/nginx/snippets/megamek-status.conf` and
  `/etc/nginx/conf.d/megamek-status-cors.conf`, `/etc/docker/daemon.json` (live-restore),
  `/etc/cron.d/megamek-saves`, `/usr/local/bin/megamek-archive-saves`,
  `/usr/local/bin/megamek-quiet-restart`, and the systemd timer `megamek-restart.timer`.
- Firewall (`ufw`, if it is on): ports 22, 80, 443 and 2346 opened.
- The upgrade scripts add a 2 GB swap file, `/swapfile`.

## Opting out

**When you set up a new Docker server**, put these in front of the command:

- `NO_STATUS=1`: no `/status` page, and port 2347 is not even mapped.
- `NO_PUBLIC_SAVES=1`: saves stay on the server only, with no public `/backup/` list. Skip
  `saves-page.sh`.

```bash
sudo NO_STATUS=1 NO_PUBLIC_SAVES=1 bash docker-new-server.sh game.example.com ghcr.io/megamek/megamek:v0.51.01.15
```

- **No daily restart, and keep archived saves forever:** don't run `daily-upkeep.sh`.
- **No email to Let's Encrypt:** get the certificate yourself first, then run the script; it sees the
  certificate and skips certbot:
  `sudo certbot --nginx -d game.example.com --register-unsafely-without-email`

**On a server that is already set up:**

- **Stop sharing saves:** in `/etc/nginx/sites-available/megamek-backup`, delete the line
  `include snippets/megamek-saves.conf;` (or, if `saves-page.sh` never ran, the whole
  `location /backup/ { ... }` block and the `location = /` block above it). Then
  `sudo nginx -t && sudo systemctl reload nginx`. The saves stay in `/srv/megamek/savegames`.
- **Stop the status page:** delete the line `include snippets/megamek-status.conf;` from the same file,
  then `sudo rm /etc/nginx/conf.d/megamek-status-cors.conf` and
  `sudo nginx -t && sudo systemctl reload nginx`. Then start the container again without
  `-p 127.0.0.1:2347:2347` and without `-statusport`. MegaMek never answers on 2347 unless it is
  started with `-statusport`.
- **Keep the status page, but not for the MegaMek websites:** delete the `megamek.org` and
  `megamek.games` lines from `/etc/nginx/conf.d/megamek-status-cors.conf` and reload nginx. Browsers
  on other sites can then no longer read it; anyone can still open the address directly.
- **Stop the daily restart:** `sudo systemctl disable --now megamek-restart.timer`
- **Keep saves longer, or forever:** edit `/etc/cron.d/megamek-saves`. Change `-mtime +90` to another
  number of days, or delete that line to never delete archived saves. Delete the `megamek-archive-saves`
  line to stop moving saves into `archive/`.
- **No Sentry crash reports:** build your own image (see the main README), then start the container
  from it.

## Things to know

- **Nothing stops MegaMek while someone is connected.** Every script that stops or restarts MegaMek
  counts players first, in the container when MegaMek runs in Docker, and stops if anyone is on.
  `SKIP_PLAYER_CHECK=1` overrides that, for when the connections are known to be your own.
- **Archived saves are never overwritten.** If `archive/` already has a save with the same name, the
  newer one is kept as `<name>-<date>.sav.gz`.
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

  Then run `bash save-backup.sh <your server's name>` and `bash daily-upkeep.sh` again. They put the
  two nightly save jobs back in the `megamek` user's crontab and leave the nginx site as it is.
- **The daily restart:** `sudo systemctl disable --now megamek-restart.timer`
- **The saves page:** each run of `saves-page.sh` keeps a copy of the site as
  `/etc/nginx/sites-available/megamek-backup.before-saves-page.<date>`. Copy the one you want back over
  `/etc/nginx/sites-available/megamek-backup`, then `sudo systemctl reload nginx`.
