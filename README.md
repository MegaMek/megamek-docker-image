# dedicated-megamek-container

This repo is to aid in setting up and running a dedicate MegaMek server as a container. The Dockerfile is set to automatically download the latest released version.

## Use a published image

Images are published to the GitHub Container Registry, for amd64 and arm64.
Sentry is enabled on the published images.

```bash
docker run --rm -d -p 2346:2346 -e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m" -v ./userdata:/app/userdata -v megamek-saves:/app/savegames ghcr.io/megamek/megamek:v0.51.01.15
```

| Tag | What you get |
|-----|--------------|
| `latest`, `core` | The newest Core (stable) release |
| `experimental` | The newest Experimental release |
| `v0.51.00.1` | That exact release. Every release has its own tag |

Your server and your players must run the same MegaMek version, so pin a version tag for a long-running game.

### Pin a version tag

`latest` and `core` are the newest Core release. `experimental` is the newest Experimental release, and it can be
older than `latest`. For a server, give the exact version your players run, such as `v0.51.01.15`, rather than
`latest` or `experimental`.

### Memory

In a container, Java uses a quarter of the host's memory unless told otherwise. On a 1 GB server that is about
240 MB. The run lines here pass `-e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m"` to give MegaMek 768 MB. Change both
numbers to suit your server, and leave about 256 MB for the system.

### Running it day to day

The [`server-tools`](server-tools/) folder has scripts the MegaMek Team uses on its own servers: keeping saves
across updates, a web page that lists them, a daily restart when nobody is connected, Ubuntu upgrades, and moving
a server from a systemd service to this image. See [`server-tools/README.md`](server-tools/README.md).

## How the images are built

The `Docker image` workflow runs by itself:

- **Every 3 hours** it looks for a new MegaMek release, Core or Experimental. It builds one only when its image is missing.
- **Every Monday** it builds the current Core and Experimental images again. That picks up Java and Ubuntu security patches.
- **Every build** starts the server and waits for port 2346 before anything is published.

To build by hand, run the workflow from the Actions tab. You can name one release, force a rebuild, or do a dry run that publishes nothing.

## Build the docker container to run dedicated server

```bash
docker build --build-arg MM_VERSION=<version to build> --build-arg SENTRY_ENABLED=<true or false> --tag megamek:<version> .
```

## To build for multiple platforms

```bash
docker buildx build --platform=linux/amd64,linux/arm64  --build-arg MM_VERSION=<version to build> --build-arg SENTRY_ENABLED=<true or false> -t megamek:<version> .
```

## Running the container

We should now have a megamek container built. You can run the container with the following command:

```bash
docker run --rm -d -p 2346:2346 -e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m" -v megamek-saves:/app/savegames megamek:<version>
```

You should now be able to connect to the above dedicate megamek server on localhost or your LAN IP and port 2346

## Running the container with custom user folders

Create a folder to store all of your custom user data, meks, maps, etc.. Recommend a `userdata` folder
locally. The command below assumes it is created within the folder you're running the command from.
Change the `./userdata` portion to be the path where you wish to have it stored.

```bash
docker run --rm -d -p 2346:2346 -e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m" -v ./userdata:/app/userdata -v megamek-saves:/app/savegames megamek:<version>
```

## Keeping saved games

Players save a game on the server with `/save <name>`, and the server writes autosaves each round. Both go to
`/app/savegames` inside the container. Without a volume there, every save is lost when the container is removed,
which `--rm` does each time it stops.

The commands above keep them in a Docker volume named `megamek-saves`. It lives on after the container, so a
restart or a new MegaMek version keeps the saves. Run one volume per server, such as `megamek-saves-2346` and
`megamek-saves-2348`, so two servers never share a folder.

To keep the saves in a host folder instead, for example to back them up or share them on a web page, mount the
folder. The server runs as user 999 in the container, so that user must be able to write to it:

```bash
mkdir -p ./savegames
sudo chown 999:999 ./savegames
docker run --rm -d -p 2346:2346 -e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m" -v ./savegames:/app/savegames megamek:<version>
```

Saves from one MegaMek version may not load in another, so pin a version tag for a long-running game.

## Showing who is playing

A dedicated server started with `-statusport` answers `GET /status` with one line of JSON: the version, whether the game is in the lobby, the round, and how many players, bots and observers are on. It never shows player names. The MegaMek websites use it to show which servers have a game going.

It needs a MegaMek version that has the option (MegaMek/megamek#9832). An older version does not know `-statusport` and will not start with it, so add it only to an image that has it.

```bash
docker run -d --name megamek --restart unless-stopped -p 2346:2346 -p 127.0.0.1:2347:2347 -e JAVA_TOOL_OPTIONS="-Xms768m -Xmx768m" -v megamek-saves:/app/savegames ghcr.io/megamek/megamek:<version> -dedicated -port 2346 -statusport 0.0.0.0:2347
```

- Inside the container it must be `0.0.0.0:2347`: a port mapping can't reach the container's own loopback.
- On the host, publish it as `127.0.0.1:2347:2347`, never plain `2347:2347`. Anyone who can reach the port sees the version and whether the server has a password.
- Put a web server in front for HTTPS. The MegaMek Team servers use nginx with `location = /status { proxy_pass http://127.0.0.1:2347/status; }`, plus an `Access-Control-Allow-Origin` header for the websites that read it.
- A request not finished within 10 seconds is dropped, so a stuck client can't block the page.
- `"connections":0` means nobody is on the server, which a restart script can check from the host with `curl -s http://127.0.0.1:2347/status`.

## Sentry Configuration

A point of note, this image is configured to allow the enable or disable of Sentry upon build. The published images have Sentry enabled for the MegaMek team to get as much error data as possible. You can disable in your own build by passing `false` to the above build arg.
