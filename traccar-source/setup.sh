#!/usr/bin/env bash
# EXPERIMENT: build and run Traccar from its latest source code, without Docker.
# Separate from deploy/traccar (which runs the official Docker image). Local use first.
#
#   ./setup.sh          get the latest code, build it, put it together in work/traccar
#   ./setup.sh run      start it (Ctrl+C stops it)
#   ./setup.sh update   same as ./setup.sh, then keeps your data
#
# Needs: git, Node/npm, curl. Java 21 is downloaded into work/jdk if it isn't installed.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
WORK="$HERE/work"
SRC="$WORK/src"
APP="$WORK/traccar"

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\n\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

# Settings, kept in .env next to this script (private, never committed).
if [ ! -f .env ]; then
    cat > .env <<EOF
# Where Traccar forwards every position (the school system, running locally).
APP_URL=http://twoxcube.test
# Shared with the school system: TRACCAR_WEBHOOK_TOKEN and TRACCAR_API_TOKEN in its .env.
TRACCAR_WEBHOOK_TOKEN=$(openssl rand -hex 32)
TRACCAR_API_TOKEN=$(openssl rand -hex 32)
# Traccar's web page and API. 8082 is Traccar's usual port; 8092 avoids a clash on this computer.
WEB_PORT=8092
# Which code to build: a branch, tag (e.g. v6.18.1) or commit. "master" is the latest.
TRACCAR_REF=master
EOF
    chmod 600 .env
fi
set -a; . ./.env; set +a

# Java 21: uses one already installed, otherwise downloads Eclipse Temurin 21 into work/jdk (nothing installed
# system-wide; Homebrew has no ready-made Java for Intel Macs on recent macOS and would compile it for hours).
use_java() {
    local os arch
    case "$(uname -s)" in Darwin) os=mac ;; Linux) os=linux ;; *) fail "Unsupported system: $(uname -s)" ;; esac
    case "$(uname -m)" in x86_64 | amd64) arch=x64 ;; arm64 | aarch64) arch=aarch64 ;; *) fail "Unsupported CPU: $(uname -m)" ;; esac

    JAVA_HOME=""
    if [ "$os" = mac ]; then
        JAVA_HOME=$(/usr/libexec/java_home -v 21 2>/dev/null || true)
    elif command -v java >/dev/null 2>&1 && java -version 2>&1 | grep -q '"21'; then
        JAVA_HOME=$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")
    fi

    if [ -z "$JAVA_HOME" ]; then
        if [ ! -x "$WORK/jdk/bin/java" ]; then
            if [ ! -d "$WORK/jdk.tmp" ] || [ -z "$(find "$WORK/jdk.tmp" -type f -path '*/bin/java' 2>/dev/null)" ]; then
                say "Downloading Java 21 (Eclipse Temurin) into work/jdk"
                rm -rf "$WORK/jdk.tmp" && mkdir -p "$WORK/jdk.tmp"
                curl -fsSL "https://api.adoptium.net/v3/binary/latest/21/ga/${os}/${arch}/jdk/hotspot/normal/eclipse" \
                    | tar -xz -C "$WORK/jdk.tmp"
            fi
            # The archive holds one folder (jdk-21…); on a Mac, Java itself is inside Contents/Home.
            rm -rf "$WORK/jdk-dist" "$WORK/jdk"
            mv "$(find "$WORK/jdk.tmp" -mindepth 1 -maxdepth 1 -type d | head -1)" "$WORK/jdk-dist" && rm -rf "$WORK/jdk.tmp"
            local java_bin
            java_bin=$(find "$WORK/jdk-dist" -type f -path '*/bin/java' | head -1)
            [ -n "$java_bin" ] || fail "The Java download didn't contain bin/java."
            ln -s "$(dirname "$(dirname "$java_bin")")" "$WORK/jdk"
        fi
        JAVA_HOME="$WORK/jdk"
    fi
    export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"
    java -version 2>&1 | head -1
}

fetch() { # fetch <repo> <folder>
    if [ -d "$2/.git" ]; then
        git -C "$2" fetch -q --depth 1 origin "$TRACCAR_REF"
        git -C "$2" checkout -q FETCH_HEAD
    else
        git clone -q --depth 1 --branch "$TRACCAR_REF" "https://github.com/traccar/$1.git" "$2" 2>/dev/null \
            || { git clone -q "https://github.com/traccar/$1.git" "$2" && git -C "$2" checkout -q "$TRACCAR_REF"; }
    fi
    echo "$1: $(git -C "$2" log -1 --format='%h  %cd' --date=short)"
}

build() {
    for tool in git npm openssl curl; do command -v "$tool" >/dev/null || fail "$tool is missing."; done
    use_java
    mkdir -p "$SRC"

    say "1/4 Getting the latest source code ($TRACCAR_REF)"
    fetch traccar "$SRC/server"
    fetch traccar-web "$SRC/web"

    say "2/4 Building the server (Java, takes a few minutes the first time)"
    (cd "$SRC/server" && ./gradlew --quiet assemble)

    say "3/4 Building the web page (React)"
    (cd "$SRC/web" && npm ci --no-audit --no-fund --loglevel=error && npm run build --silent)

    say "4/4 Putting it together in work/traccar (same layout as the official install)"
    mkdir -p "$APP"/{conf,data,logs,media}
    rm -rf "$APP/lib" "$APP/web" "$APP/schema" "$APP/templates"
    cp "$SRC/server/target/tracker-server.jar" "$APP/"
    cp -R "$SRC/server/target/lib" "$SRC/server/schema" "$SRC/server/templates" "$APP/"
    cp -R "$SRC/web/build" "$APP/web"
    config
    printf 'server %s\nweb    %s\n' "$(git -C "$SRC/server" rev-parse --short HEAD)" "$(git -C "$SRC/web" rev-parse --short HEAD)" > "$APP/VERSION"

    say "Built. Start it with: ./setup.sh run"
}

config() {
    sed -e "s|{{APP_URL}}|${APP_URL%/}|" \
        -e "s|{{TRACCAR_WEBHOOK_TOKEN}}|${TRACCAR_WEBHOOK_TOKEN}|" \
        -e "s|{{TRACCAR_API_TOKEN}}|${TRACCAR_API_TOKEN}|" \
        -e "s|{{WEB_PORT}}|${WEB_PORT}|" \
        "$HERE/traccar.xml" > "$APP/conf/traccar.xml"
    chmod 600 "$APP/conf/traccar.xml"
}

run() {
    [ -f "$APP/tracker-server.jar" ] || fail "Not built yet. Run ./setup.sh first."
    use_java >/dev/null
    config
    cat <<EOF

Traccar from source ($(tr '\n' ' ' < "$APP/VERSION"))
  Web page:  http://localhost:${WEB_PORT}   (first sign-up becomes the administrator)
  Phones:    http://<this computer's IP>:5055
  Trackers:  5013 H02 · 5023 GT06 · 5027 Teltonika · 5093 watch
  Forwards:  ${APP_URL%/}/api/tracking/traccar

For the school system's .env (then: php artisan config:clear):
  TRACCAR_WEBHOOK_TOKEN=${TRACCAR_WEBHOOK_TOKEN}
  TRACCAR_API_URL=http://localhost:${WEB_PORT}
  TRACCAR_API_TOKEN=${TRACCAR_API_TOKEN}
  TRACKING_DEVICE_HOST=localhost

Log: work/traccar/logs/tracker-server.log  ·  Ctrl+C stops it
EOF
    cd "$APP"
    exec java -XX:+ExitOnOutOfMemoryError -jar tracker-server.jar conf/traccar.xml
}

case "${1:-build}" in
    build | update) build ;;
    run) run ;;
    *) fail "Use: ./setup.sh [build|update|run]" ;;
esac
