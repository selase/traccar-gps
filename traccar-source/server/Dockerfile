# Builds Traccar from the source fetched by setup.sh (src/server and src/web) into one image.
# Same layout as the official image: /opt/traccar with tracker-server.jar, lib, web, schema, templates, conf.

# 1. Server (Java)
FROM eclipse-temurin:21-jdk AS server
WORKDIR /build
COPY src/server .
RUN ./gradlew --no-daemon --quiet assemble

# 2. Web page (React)
FROM node:22-slim AS web
WORKDIR /build
COPY src/web .
RUN npm ci --no-audit --no-fund --loglevel=error && npm run build

# 3. What runs
FROM eclipse-temurin:21-jre
WORKDIR /opt/traccar
COPY --from=server /build/target/tracker-server.jar ./
COPY --from=server /build/target/lib ./lib
COPY --from=server /build/schema ./schema
COPY --from=server /build/templates ./templates
COPY --from=web /build/build ./web
RUN mkdir -p conf logs data media
ARG TRACCAR_SOURCE=unknown
LABEL org.opencontainers.image.revision=$TRACCAR_SOURCE
ENTRYPOINT ["java", "-XX:+ExitOnOutOfMemoryError", "-jar", "tracker-server.jar", "conf/traccar.xml"]
