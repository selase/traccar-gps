# Traccar GPS server

Trackers and phones send their positions here. Traccar passes each one on to the tracking service at
`/ingest/traccar`.

## Put it online

1. Rent a small Linux server (Ubuntu, 1 CPU, 2 GB memory) and note its IP address.
2. At your domain provider, point a name such as `gps.yourschool.com` at that IP (an A record).
3. Clone this repo onto the server and run the setup (full guide: [the main README](../README.md)):
   ```bash
   sudo git clone https://github.com/selase/traccar-gps.git /opt/traccar-gps
   cd /opt/traccar-gps/traccar && sudo ./setup.sh
   ```
   It asks for two addresses, creates the passwords, and starts everything with HTTPS.
4. Do the three steps it prints at the end.

If your provider has its own firewall panel, open ports 80, 443, 5013, 5023, 5027 and 5093 there too.

## Everyday commands

| To | Run in `/opt/traccar-gps/traccar` |
| --- | --- |
| See if it is running | `docker compose ps` |
| Read Traccar's log | `docker compose logs -f traccar` |
| Restart | `docker compose restart` |
| Stop | `docker compose down` |
| Apply a changed `.env` | `docker compose up -d` |

## Files

| File | What it is |
| --- | --- |
| `.env` | Addresses and passwords. Private: created by `setup.sh`, never committed |
| `docker-compose.yml` | Traccar, its database, and Caddy for HTTPS |
| `traccar.xml` | Traccar settings without secrets |
| `Caddyfile` | HTTPS for the admin page |
| `sample-position.json` | A sample position, for testing the tracking service |
| `prune-7d.sh` | Nightly cleanup: deletes positions and events older than 7 days (keeps latest per device) |

## Nightly cleanup & backups

Schedule `prune-7d.sh` nightly via cron (`0 3 * * * /opt/traccar-gps/traccar/prune-7d.sh`), and run a nightly `pg_dump` of `traccar-db` to S3 with 7-day retention.
