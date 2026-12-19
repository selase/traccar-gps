# Traccar GPS server

The GPS server for the school system's vehicle tracking. It runs on its own server, apart from the app (Laravel Cloud).

```
Trackers ─┐                                  ┌─ positions ─▶ school system  /api/tracking/traccar
Phones ───┼─▶ GPS server (this repo) ─▶ Traccar
          │   Caddy · Traccar · Postgres     └─◀ API ──────── school system adds/removes devices
```

| Folder                                                       | What it is                                                           | Use for                          |
| ------------------------------------------------------------ | -------------------------------------------------------------------- | -------------------------------- |
| [`traccar/`](traccar/README.md)                             | Runs the **official Traccar Docker image** (pinned version)    | **Production.** This guide |
| [`traccar-source/server/`](traccar-source/server/README.md) | Builds Traccar from its latest source code on the server             | Trying newer Traccar code        |
| [`traccar-source/`](traccar-source/README.md)               | Builds and runs Traccar from source on your computer, without Docker | Local experiments                |

Use one kit per server: both open the same ports.

---

## Deploy

### What you need

- An Ubuntu server (22.04 or 24.04), **1 CPU, 2 GB memory**, in the same region as the app (AWS Lightsail or EC2).
- A name for it, such as `gps.yourdomain.com`.
- The app's public address, such as `https://yourdomain.com`, with the tracking code deployed.
- Access to the app's environment settings (Laravel Cloud: Environment → Settings).

### 1. Firewall

In the provider's firewall (AWS security group or Lightsail networking), add these inbound rules and nothing else:

| Port | Protocol | Source                        | Serves                                                                                                  |
| ---- | -------- | ----------------------------- | ------------------------------------------------------------------------------------------------------- |
| 22   | TCP      | Your IP only (`x.x.x.x/32`) | SSH, to manage the server                                                                               |
| 80   | TCP      | Anywhere (`0.0.0.0/0`)      | HTTPS certificate issuing and renewal; redirects to 443                                                 |
| 443  | TCP      | Anywhere (`0.0.0.0/0`)      | Phones (`/track`), the app's API calls, and the Traccar admin page (only addresses listed in the app) |
| 443  | UDP      | Anywhere (`0.0.0.0/0`)      | Optional: HTTP/3 for the same traffic                                                                   |
| 5013 | TCP      | Anywhere (`0.0.0.0/0`)      | H02 trackers                                                                                            |
| 5023 | TCP      | Anywhere (`0.0.0.0/0`)      | GT06 / Concox trackers                                                                                  |
| 5027 | TCP      | Anywhere (`0.0.0.0/0`)      | Teltonika trackers                                                                                      |
| 5093 | TCP      | Anywhere (`0.0.0.0/0`)      | Watch trackers                                                                                          |

Trackers and phones use mobile data and their addresses change, so their ports must be open to anywhere. Leave out any tracker port you don't use.

Never open `8082` (Traccar admin) or `5055` (phone port). Caddy reaches them inside the server.

### 2. DNS

Point `gps.yourdomain.com` at the server's IP (an A record). Check it before going on:

```bash
dig +short gps.yourdomain.com     # must print the server's IP
```

HTTPS fails until this resolves.

### 3. Get this repo onto the server

```bash
ssh ubuntu@SERVER_IP              # root@ on some providers
sudo apt-get update && sudo apt-get install -y git
sudo git clone https://github.com/selase/traccar-gps.git /opt/traccar-gps
```

If the repo is private, use a read-only deploy key:

1. On the server: `sudo ssh-keygen -t ed25519 -f /root/.ssh/traccar_gps -N ""`, then `sudo cat /root/.ssh/traccar_gps.pub`.
2. GitHub → this repo → Settings → Deploy keys → add that key (read-only).
3. Clone with:
   ```bash
   sudo GIT_SSH_COMMAND="ssh -i /root/.ssh/traccar_gps" git clone git@github.com:selase/traccar-gps.git /opt/traccar-gps
   sudo git -C /opt/traccar-gps config core.sshCommand "ssh -i /root/.ssh/traccar_gps"
   ```

### 4. Run the setup

```bash
cd /opt/traccar-gps/traccar
sudo ./setup.sh
```

When asked, enter:

- the GPS server's address: `gps.yourdomain.com`
- the app's address: `https://yourdomain.com`

The script:

1. installs Docker if it's missing;
2. creates `.env` with the addresses, new random tokens and a database password;
3. opens the ports above in `ufw`, if `ufw` is on;
4. starts Postgres, Traccar and Caddy (Caddy gets the HTTPS certificate by itself);
5. checks that the app answers at `/api/tracking/traccar` (`OK` means a 401 came back, which is correct);
6. prints the settings for the app.

### 5. Connect the app

1. Add the five settings the script printed to the app's environment:
   ```
   TRACCAR_WEBHOOK_TOKEN=<printed>
   TRACCAR_WEBHOOK_PRIVATE_ONLY=false
   TRACCAR_API_URL=https://gps.yourdomain.com
   TRACCAR_API_TOKEN=<printed>
   TRACKING_DEVICE_HOST=gps.yourdomain.com
   ```

   To see them again: `sudo cat /opt/traccar-gps/traccar/.env`. Keep them private.
2. Redeploy the app.
3. In the app's environment, check that the scheduler and a queue worker are on.

### 6. First login

1. In the app, open **Tracking → GPS server access** and add your own IP address. If the address it shows differs from whatismyip.com, type the real one.
2. Open `https://gps.yourdomain.com` and create the administrator account. The first sign-up becomes the administrator, and the app switches sign-up off afterwards.

### 7. Connect devices

In the app, open **Tracking → Tracked assets**, add an asset, then choose **Connect phone** or **Connect tracker** and follow the steps shown.

| Device                     | Server                               | Port                  |
| -------------------------- | ------------------------------------ | --------------------- |
| Phone (Traccar Client app) | `https://gps.yourdomain.com/track` | (part of the address) |
| H02 tracker                | `gps.yourdomain.com`               | `5013`              |
| GT06 / Concox tracker      | `gps.yourdomain.com`               | `5023`              |
| Teltonika tracker          | `gps.yourdomain.com`               | `5027`              |
| Watch tracker              | `gps.yourdomain.com`               | `5093`              |

### 8. Check it works

- `sudo docker compose ps` shows `traccar-db`, `traccar` and `caddy` running.
- The asset shows **Online** in the app and moves on the live map.
- `sudo docker compose logs -f traccar` shows positions arriving.
- `https://gps.yourdomain.com` opens for your address and refuses addresses that aren't listed in the app.

---

## Running it

Run these in `/opt/traccar-gps/traccar`:

| To                         | Run                                                      |
| -------------------------- | -------------------------------------------------------- |
| See what's running         | `sudo docker compose ps`                               |
| Read Traccar's log         | `sudo docker compose logs -f traccar`                  |
| Restart                    | `sudo docker compose restart`                          |
| Stop                       | `sudo docker compose down` (data is kept)              |
| Apply a changed `.env`   | `sudo docker compose up -d`                            |
| Get changes from this repo | `sudo git -C /opt/traccar-gps pull && sudo ./setup.sh` |

### Update Traccar

The version is pinned in `.env` as `TRACCAR_VERSION` (tested: `6.17.0`). To move to a newer one, test it first, then:

```bash
sudo sed -i 's/^TRACCAR_VERSION=.*/TRACCAR_VERSION=6.18.1/' .env
sudo docker compose pull traccar && sudo docker compose up -d
```

To undo, set the old version back and run the same two commands.

### Back up Traccar's database

```bash
sudo docker compose exec -T traccar-db pg_dump -U traccar traccar | gzip > ~/traccar-$(date +%F).sql.gz
```

Restore into a fresh database:

```bash
gunzip -c ~/traccar-DATE.sql.gz | sudo docker compose exec -T traccar-db psql -U traccar traccar
```

### Change the app's address or a token

1. Edit `/opt/traccar-gps/traccar/.env`.
2. Run `sudo docker compose up -d`.
3. If a token changed, put the same value in the app's settings and redeploy the app.

---

## Good to know

- **`.env` is private.** It holds the tokens and the database password. It's created on the server and never committed.
- **Keep the app up.** If the app is down when Traccar forwards a position, Traccar's retry can fail for phones and that point never reaches the app (a gap on the map). Traccar still keeps it in its own database.
- **Another tracker brand?** Add its port under `traccar` in `docker-compose.yml`, open it in the firewall, then run `sudo docker compose up -d`. Each brand's port is listed at https://www.traccar.org/devices/.
- **Not working?**
  | Symptom                                 | Look at                                                                                      |
  | --------------------------------------- | -------------------------------------------------------------------------------------------- |
  | No HTTPS certificate                    | DNS points at the server, ports 80/443 are open, `docker compose logs caddy`               |
  | Asset stays offline                     | Tracker port open, right server and port set in the tracker, `docker compose logs traccar` |
  | Positions in Traccar but not in the app | `TRACCAR_WEBHOOK_TOKEN` is the same on both sides; the app's log                           |
  | App can't add devices                   | `TRACCAR_API_URL` and `TRACCAR_API_TOKEN` in the app's settings                          |
  | Admin page refuses you                  | Your current IP is listed under **Tracking → GPS server access**                      |
