# Traccar GPS server

Trackers and phones send their positions here. Traccar passes each one on to the school system at
`/api/tracking/traccar`.

## Put it online

1. Rent a small Linux server (Ubuntu, 1 CPU, 2 GB memory) and note its IP address.
2. At your domain provider, point a name such as `gps.yourschool.com` at that IP (an A record).
3. Copy this folder to the server and run the setup:
   ```bash
   scp -r traccar root@SERVER_IP:/opt/traccar
   ssh root@SERVER_IP
   cd /opt/traccar && ./setup.sh
   ```

   It asks for two addresses, creates the passwords, and starts everything with HTTPS.
4. Do the three steps it prints at the end.

If your provider has its own firewall panel, open ports 80, 443, 5013, 5023, 5027 and 5093 there too.

## Everyday commands

| To                       | Run in `/opt/traccar`            |
| ------------------------ | ---------------------------------- |
| See if it is running     | `docker compose ps`              |
| Read Traccar's log       | `docker compose logs -f traccar` |
| Restart                  | `docker compose restart`         |
| Stop                     | `docker compose down`            |
| Apply a changed `.env` | `docker compose up -d`           |

## Files

| File                     | What it is                                                                 |
| ------------------------ | -------------------------------------------------------------------------- |
| `.env`                 | Addresses and passwords. Private: created by `setup.sh`, never committed |
| `docker-compose.yml`   | Traccar, its database, and Caddy for HTTPS                                 |
| `traccar.xml`          | Traccar settings without secrets                                           |
| `Caddyfile`            | HTTPS for the admin page                                                   |
| `sample-position.json` | A sample position, for testing the school system                           |
