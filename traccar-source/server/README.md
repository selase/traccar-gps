# GPS server built from Traccar's source

The same GPS server as [`traccar/`](../../traccar/README.md): Traccar, Postgres, Caddy, HTTPS, `/track` for phones, and the access gate.
The difference: **Traccar is built on the server from its latest source code** instead of pulling the published Docker image.

Use one kit per server. Both open the same ports.

## Put it online

1. Rent a Linux server (Ubuntu, 2 CPU, **4 GB** memory recommended; with 2 GB the script adds swap and the build is slower).
2. Point a name such as `gps.yourschool.com` at its IP address (DNS A record).
3. In the provider's firewall, open `80, 443, 5013, 5023, 5027, 5093` (see [the port table](../../README.md#1-firewall)).
4. Clone this repo onto the server and run it:
   ```bash
   sudo git clone https://github.com/selase/traccar-gps.git /opt/traccar-gps
   cd /opt/traccar-gps/traccar-source/server && sudo ./setup.sh
   ```
5. Do the steps it prints at the end (settings for Laravel Cloud, your address, the admin account).

## Update and undo

| To | Run in `/opt/traccar-gps/traccar-source/server` |
|---|---|
| Update to the latest Traccar code | `sudo ./setup.sh` |
| Build a fixed version instead | set `TRACCAR_REF=v6.18.1` (or a commit) in `.env`, then `sudo ./setup.sh` |
| Undo the last update | `sudo ./setup.sh rollback` |
| See which code is running | `cat REVISION` |
| Read Traccar's log | `docker compose logs -f traccar` |

An update keeps all data. If the new build doesn't answer within about 3 minutes, the script puts the previous build back by itself.

## What `setup.sh` does

1. Installs Docker and git if missing.
2. Creates `.env` with the addresses, tokens and database password.
3. Adds swap on small servers, and opens the firewall when `ufw` is on.
4. Fetches `traccar/traccar` and `traccar/traccar-web` at `TRACCAR_REF` into `src/`.
5. Builds the image `school-traccar:latest` from `Dockerfile` (Java server + React web page), keeping the running one as `school-traccar:previous`.
6. Starts everything, waits until Traccar answers through HTTPS, and rolls back if it doesn't.
7. Checks that the school system answers at `/api/tracking/traccar`.

## Files

| File | What it is |
|---|---|
| `setup.sh` | Install, update and rollback |
| `Dockerfile` | Builds Traccar from `src/` |
| `docker-compose.yml` | Traccar (our build), Postgres, Caddy |
| `traccar.xml` | Traccar settings without secrets; only our five protocols are on |
| `Caddyfile` | HTTPS, `/track`, the API bypass for the school system, and the access gate |
| `.env` | Addresses, tokens, passwords and `TRACCAR_REF`. Created by `setup.sh`, private |
| `src/` | The fetched source code (not committed) |

## Good to know

- **"Latest" means untested.** `master` can contain new bugs. For production, pin a tag in `TRACCAR_REF` once a build has proven itself.
- **The Traccar name and logo** still appear in this build. That's fine for running it ourselves. Remove them before offering it to others as our product (Apache 2.0 licence).
