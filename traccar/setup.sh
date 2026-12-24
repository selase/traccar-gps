#!/usr/bin/env bash
# Puts the Traccar GPS server online. Run it on the server, inside this folder:
#   sudo ./setup.sh
# Safe to run again: it keeps an existing .env and only restarts what changed.
set -euo pipefail
cd "$(dirname "$0")"

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\n\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

# 1. Docker
if ! command -v docker >/dev/null 2>&1; then
    [ "$(uname -s)" = "Linux" ] && [ "$(id -u)" -eq 0 ] || fail "Docker is not installed. Run this script with sudo on the Linux server, or install Docker first."
    say "Installing Docker"
    curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null 2>&1 || fail "Docker Compose is missing. Install the docker-compose-plugin package."

# 2. Settings
if [ ! -f .env ]; then
    say "First-time settings"
    read -rp "Web address for the Traccar admin page (e.g. gps.yourschool.com): " domain
    read -rp "Public address of the tracking service (e.g. https://tracking.example.com): " app_url
    app_url="${app_url%/}"
    [ -n "$domain" ] || fail "The Traccar address is required."
    case "$app_url" in https://*) ;; *) fail "The tracking service address must start with https://" ;; esac

    sed -e "s|^TRACCAR_DOMAIN=.*|TRACCAR_DOMAIN=${domain}|" \
        -e "s|^APP_URL=.*|APP_URL=${app_url}|" \
        -e "s|^TRACCAR_WEBHOOK_TOKEN=.*|TRACCAR_WEBHOOK_TOKEN=$(openssl rand -hex 32)|" \
        -e "s|^TRACCAR_API_TOKEN=.*|TRACCAR_API_TOKEN=$(openssl rand -hex 32)|" \
        -e "s|^TRACCAR_ADMIN_GATE_TOKEN=.*|TRACCAR_ADMIN_GATE_TOKEN=$(openssl rand -hex 32)|" \
        -e "s|^TRACCAR_DB_PASSWORD=.*|TRACCAR_DB_PASSWORD=$(openssl rand -hex 24)|" \
        .env.example > .env
    chmod 600 .env
    echo "Saved to .env (private: it holds the passwords)."
fi
# An .env made before the admin gate had its own secret: add one.
if ! grep -q '^TRACCAR_ADMIN_GATE_TOKEN=.' .env; then
    sed -i.bak '/^TRACCAR_ADMIN_GATE_TOKEN=/d' .env && rm -f .env.bak
    echo "TRACCAR_ADMIN_GATE_TOKEN=$(openssl rand -hex 32)" >> .env
    echo "Added TRACCAR_ADMIN_GATE_TOKEN to .env."
fi
set -a; . ./.env; set +a

# 3. Firewall (only touched when ufw is already switched on)
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    say "Opening firewall ports"
    for port in 22 80 443 5013 5023 5027 5093; do ufw allow "${port}/tcp" >/dev/null; done
    ufw allow 443/udp >/dev/null
fi

# 4. Start
say "Starting Traccar"
docker compose up -d

# 5. Can Traccar's positions reach the tracking service? A request without the token
#    must be refused with 401: that proves the address and route are right, and stores nothing.
say "Checking the tracking service"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 15 -X POST "${APP_URL}/ingest/traccar" \
    -H 'Content-Type: application/json' -d '{}' || true)
case "$code" in
    401) echo "OK: the tracking service answers at ${APP_URL}/ingest/traccar" ;;
    404) echo "WARNING: ${APP_URL} answers, but has no intake route. Is it the tracking service's address?" ;;
    5??) echo "WARNING: ${APP_URL} answers with an error (${code}). Check the tracking service's log." ;;
    *)   echo "WARNING: could not reach ${APP_URL}/ingest/traccar (answer: ${code:-none}). Check the address." ;;
esac

say "Done. Next steps:"
cat <<EOF
  1. Put these in the tracking service's environment settings (Laravel Cloud: Environment > Settings), then redeploy:
       TRACCAR_WEBHOOK_TOKEN=${TRACCAR_WEBHOOK_TOKEN}
       TRACCAR_API_URL=https://${TRACCAR_DOMAIN}
       TRACCAR_API_TOKEN=${TRACCAR_API_TOKEN}
       TRACCAR_ADMIN_GATE_TOKEN=${TRACCAR_ADMIN_GATE_TOKEN}
       TRACCAR_ADMIN_ALLOWED_IPS=<your own address, comma-separated>
       TRACKING_DEVICE_HOST=${TRACCAR_DOMAIN}
     Keep them private. To see them again later: cat $(pwd)/.env
  2. Open https://${TRACCAR_DOMAIN} from an allowed address and create the administrator account (the first
     sign-up becomes the administrator), then switch sign-up off in Traccar's server settings.
  3. Connect phones and trackers from the apps that use the tracking service (or its API): each device gets its
     set-up steps there.
EOF
