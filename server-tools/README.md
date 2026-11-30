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
