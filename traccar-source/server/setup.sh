#!/usr/bin/env bash
# Puts the Traccar GPS server online, built from Traccar's latest source code. Run it on the server, in this folder:
#   sudo ./setup.sh             first time, and to update to the latest code (keeps all data)
#   sudo ./setup.sh rollback    go back to the build that ran before the last update
#
# Same server as deploy/traccar (Postgres, Caddy, HTTPS, the access gate). The difference: Traccar is built here from
# github.com/traccar/traccar and traccar-web (TRACCAR_REF in .env) instead of pulling the published image.
# Use one of the two kits per server: they open the same ports.
set -euo pipefail
cd "$(dirname "$0")"

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\n\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

# 1. Tools
need_root() { [ "$(uname -s)" = "Linux" ] && [ "$(id -u)" -eq 0 ] || fail "$1"; }
if ! command -v docker >/dev/null 2>&1; then
    need_root "Docker is not installed. Run this script with sudo on the Linux server, or install Docker first."
    say "Installing Docker"
    curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null 2>&1 || fail "Docker Compose is missing. Install the docker-compose-plugin package."
if ! command -v git >/dev/null 2>&1; then
    need_root "git is not installed. Run this script with sudo, or install git first."
    apt-get update -qq && apt-get install -y -qq git
fi

# 2. Settings
if [ ! -f .env ]; then
    say "First-time settings"
    read -rp "Web address of the GPS server (e.g. gps.yourschool.com): " domain
    read -rp "Public address of the school system (e.g. https://app.yourschool.com): " app_url
    app_url="${app_url%/}"
    [ -n "$domain" ] || fail "The GPS server address is required."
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
TRACCAR_REF="${TRACCAR_REF:-master}"

# Waits until Traccar answers through Caddy (HTTPS, API with the service token). Returns 1 after about 3 minutes.
healthy() {
    for _ in $(seq 1 60); do
        code=$(curl -sk -o /dev/null -w '%{http_code}' -m 5 --resolve "${TRACCAR_DOMAIN}:443:127.0.0.1" \
            -H "Authorization: Bearer ${TRACCAR_API_TOKEN}" "https://${TRACCAR_DOMAIN}/api/server" || true)
        [ "$code" = "200" ] && return 0
        sleep 3
    done
    return 1
}

if [ "${1:-}" = "rollback" ]; then
    docker image inspect school-traccar:previous >/dev/null 2>&1 || fail "There is no previous build to go back to."
    say "Going back to the previous build"
    docker tag school-traccar:previous school-traccar:latest
    docker compose up -d --no-build traccar
    healthy && echo "OK: the previous build is running." || fail "Traccar didn't answer. Read: docker compose logs traccar"
    exit 0
fi

# 3. Memory: building Traccar needs about 3 GB. Small servers get a swap file so the build doesn't run out.
if [ "$(uname -s)" = "Linux" ] && [ "$(id -u)" -eq 0 ]; then
    mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
    swap_mb=$(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo)
    if [ $((mem_mb + swap_mb)) -lt 3500 ] && [ ! -f /swapfile ]; then
        say "Adding a 2 GB swap file (the server has ${mem_mb} MB memory; the build needs more)"
        fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
        grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
fi

# 4. Firewall (only touched when ufw is already switched on)
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    say "Opening firewall ports"
    for port in 22 80 443 5013 5023 5027 5093; do ufw allow "${port}/tcp" >/dev/null; done
    ufw allow 443/udp >/dev/null
fi

# 5. Source code
fetch() { # fetch <repo> <folder>
    if [ -d "$2/.git" ]; then
        git -C "$2" fetch -q --depth 1 origin "$TRACCAR_REF"
        git -C "$2" checkout -q --force FETCH_HEAD
    else
        rm -rf "$2"
        git clone -q --depth 1 --branch "$TRACCAR_REF" "https://github.com/traccar/$1.git" "$2" 2>/dev/null \
            || { git clone -q "https://github.com/traccar/$1.git" "$2" && git -C "$2" checkout -q "$TRACCAR_REF"; }
    fi
    echo "$1: $(git -C "$2" log -1 --format='%h  %cd' --date=short)"
}
say "Getting Traccar's source code (${TRACCAR_REF})"
mkdir -p src
fetch traccar src/server
fetch traccar-web src/web
source_rev="server $(git -C src/server rev-parse --short HEAD), web $(git -C src/web rev-parse --short HEAD)"

# 6. Build. The running build is kept as "previous" first, so a bad update can be undone.
if docker image inspect school-traccar:latest >/dev/null 2>&1; then
    docker tag school-traccar:latest school-traccar:previous
fi
say "Building Traccar (5-15 minutes the first time)"
docker compose build --build-arg TRACCAR_SOURCE="$source_rev" traccar

# 7. Start
say "Starting"
docker compose up -d --no-build
if ! healthy; then
    if docker image inspect school-traccar:previous >/dev/null 2>&1; then
        say "The new build didn't answer. Going back to the previous one."
        docker tag school-traccar:previous school-traccar:latest
        docker compose up -d --no-build traccar
        fail "Update failed and was undone. Read why: docker compose logs traccar"
    fi
    fail "Traccar didn't answer. Read why: docker compose logs traccar (and check the domain points at this server)"
fi
echo "Running: ${source_rev}"
echo "$source_rev" > REVISION
docker image prune -f >/dev/null

# 8. Can Traccar's positions reach the school system? A request without the token must be refused with 401: that
#    proves the address and route are right, and stores nothing.
say "Checking the school system"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 15 -X POST "${APP_URL}/api/tracking/traccar" \
    -H 'Content-Type: application/json' -d '{}' || true)
case "$code" in
    401) echo "OK: the school system answers at ${APP_URL}/api/tracking/traccar" ;;
    404) echo "WARNING: ${APP_URL} answers, but has no tracking route yet. Deploy the tracking code there." ;;
    5??) echo "WARNING: ${APP_URL} answers with an error (${code}). Check the school system's log." ;;
    *)   echo "WARNING: could not reach ${APP_URL}/api/tracking/traccar (answer: ${code:-none}). Check the address." ;;
esac

say "Done. Next steps (first time only):"
cat <<EOF
  1. Put these in the school system's environment settings (Laravel Cloud: Environment > Settings), then redeploy:
       TRACCAR_WEBHOOK_TOKEN=${TRACCAR_WEBHOOK_TOKEN}
       TRACCAR_WEBHOOK_PRIVATE_ONLY=false
       TRACCAR_API_URL=https://${TRACCAR_DOMAIN}
       TRACCAR_API_TOKEN=${TRACCAR_API_TOKEN}
       TRACKING_DEVICE_HOST=${TRACCAR_DOMAIN}
     Keep them private. To see them again later: cat $(pwd)/.env
  2. In the school system, open Tracking > GPS server access and add your own address.
  3. Open https://${TRACCAR_DOMAIN} and create the administrator account (the first sign-up becomes the
     administrator; the school system switches sign-up off afterwards).
  4. Connect phones and trackers from Tracking > Tracked assets: the app shows each one's set-up steps.

  To update to the latest Traccar code later: sudo ./setup.sh   (undo with: sudo ./setup.sh rollback)
EOF
