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
    read -rp "Public address of the school system (e.g. https://app.yourschool.com): " app_url
    app_url="${app_url%/}"
    [ -n "$domain" ] || fail "The Traccar address is required."
    case "$app_url" in https://*) ;; *) fail "The school system address must start with https://" ;; esac

    sed -e "s|^TRACCAR_DOMAIN=.*|TRACCAR_DOMAIN=${domain}|" \
        -e "s|^APP_URL=.*|APP_URL=${app_url}|" \
        -e "s|^TRACCAR_WEBHOOK_TOKEN=.*|TRACCAR_WEBHOOK_TOKEN=$(openssl rand -hex 32)|" \
        -e "s|^TRACCAR_API_TOKEN=.*|TRACCAR_API_TOKEN=$(openssl rand -hex 32)|" \
        -e "s|^TRACCAR_DB_PASSWORD=.*|TRACCAR_DB_PASSWORD=$(openssl rand -hex 24)|" \
        .env.example > .env
    chmod 600 .env
    echo "Saved to .env (private: it holds the passwords)."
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

# 5. Can Traccar's positions reach the school system? A request without the token
#    must be refused with 401: that proves the address and route are right, and stores nothing.
say "Checking the school system"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 15 -X POST "${APP_URL}/api/tracking/traccar" \
    -H 'Content-Type: application/json' -d '{}' || true)
case "$code" in
    401) echo "OK: the school system answers at ${APP_URL}/api/tracking/traccar" ;;
    404) echo "WARNING: ${APP_URL} answers, but has no tracking route yet. Deploy the tracking code there." ;;
    5??) echo "WARNING: ${APP_URL} answers with an error (${code}). Check the school system's log." ;;
    *)   echo "WARNING: could not reach ${APP_URL}/api/tracking/traccar (answer: ${code:-none}). Check the address." ;;
esac

say "Done. Next steps:"
cat <<EOF
  1. Put these in the school system's environment settings (Laravel Cloud: Environment > Settings), then redeploy:
       TRACCAR_WEBHOOK_TOKEN=${TRACCAR_WEBHOOK_TOKEN}
       TRACCAR_WEBHOOK_PRIVATE_ONLY=false
       TRACCAR_API_URL=https://${TRACCAR_DOMAIN}
       TRACCAR_API_TOKEN=${TRACCAR_API_TOKEN}
       TRACKING_DEVICE_HOST=${TRACCAR_DOMAIN}
     Keep them private. To see them again later: cat /opt/traccar/.env
  2. In the school system, open Tracking > GPS server access and add your own address.
  3. Open https://${TRACCAR_DOMAIN} and create the administrator account (the first sign-up becomes the
     administrator; the school system switches sign-up off afterwards).
  4. Connect phones and trackers from Tracking > Tracked assets: the app shows each one's set-up steps.
EOF
