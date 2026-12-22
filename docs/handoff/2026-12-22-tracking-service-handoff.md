# Handoff: application-agnostic tracking service

Date: 2026-12-22. Written for an AI coding agent picking this up with no prior context.

## What you're helping with

The owner runs a school management app (`selase/twoxcube`, Laravel) that has vehicle tracking built in. Vehicles and phones send GPS positions to a Traccar server (Java), which forwards them to the app.

The owner wants tracking turned into a **separate service that any application can use**, with the school app as its first user.

**Current state: design written, not yet approved.** Nothing has been built.

The design is in [`docs/superpowers/specs/2026-12-22-tracking-service-design.md`](../superpowers/specs/2026-12-22-tracking-service-design.md). **Read it in full before doing anything.** This handoff only summarises it and adds context.

## Your next steps, in order

1. Get the owner's answers to the three open questions (section "Open questions" below).
2. Update the design with those answers, and get the owner's explicit approval.
3. Only then write a step-by-step implementation plan, then build stage by stage (design section 13).

**Don't write product code, create the new repo or install anything before the design is approved.** Don't commit or push unless the owner asks.

## Decisions already made by the owner (don't reopen)

| Decision | Detail |
|---|---|
| Device types | Both **hardware trackers and phones**. Tracker models are not chosen yet: keep the design model-agnostic. |
| Shape | An **application-agnostic tracking service**. The school app is the first consumer, and more will follow. |
| Per-client needs | Clients choose update speed (live, or for example every 15 minutes) and optional **CSV export daily or monthly, after which the data is removed from our servers**. |
| Architecture | **Option A:** Traccar (Java) on its own small AWS server receives device data, and a **Laravel** tracking service on **Laravel Cloud** does everything else. |
| Maps | Map screens live **in each consuming app**. The service provides the data, metrics and live updates. |
| Live map | Live clients see positions within seconds. Show "updated N seconds ago" so an old position is never mistaken for a live one. |
| Framework | Laravel (PHP). **Not Go, and not Laravel Go** (Laravel's Go framework is a public beta from December 2026). Go can replace position intake later if volume requires. |
| Starting point | The owner's starter kit `selase/starterkit-master`, **without Filament**. |

## Why it's built this way (verified facts)

- **Laravel Cloud documents HTTP-only ingress**, and hardware trackers need raw TCP ports (for example 5013, 5023, 5027 and 5093). So Traccar can't run on Laravel Cloud. This is inferred from the docs not mentioning TCP; confirm with Laravel support before launch.
- **Laravel Cloud runs PHP, Go, Rust, Node, Python and Ruby, but not Java or custom Docker images.** Its file system is temporary. Its Postgres (Neon) must be in the same region as the app.
- **Traccar is about 121,000 lines of Java.** The five protocols currently configured (OsmAnd phones, H02, GT06, Teltonika and watch) are about 5,000 of those lines, which is why a full Go rewrite was rejected.
- **Traccar retries a failed forward 10 times over about 100 seconds** (`forward.retry.*`), then gives up. Traccar keeps the position in its own database.
- **Traccar never deletes old positions by itself.**
- **Traccar's forward headers apply only to the global forward URL.** So all positions go to one service endpoint, and the service routes them on.
- **Traccar's `GET /api/positions?deviceId&from&to` and each device's `lastUpdate`** make the catch-up job possible (design 8.4).
- A pure-Go decoder library exists (`github.com/cB-Sigma/trackers`, Apache 2.0, covering all five protocols), but it was only published in October 2026 by one author. It's a reference for later, not a dependency.

## Where things are

| What | Where |
|---|---|
| This repo: Traccar server setup kits | `/Users/selase/Sites/traccar-gps` (GitHub `selase/traccar-gps`). Use `traccar/` (official Docker image) for production. `traccar-source/` builds from source and is experimental. |
| The design | `docs/superpowers/specs/2026-12-22-tracking-service-design.md` in this repo |
| School app | GitHub `selase/twoxcube`. **The tracking code is on GitHub `main`; the local clone at `~/Sites/twoxcube` is out of date**, so read from GitHub (for example `gh api repos/selase/twoxcube/contents/<path>`). |
| School app files to reuse | `app/Tracking/*` (`PositionIngestor`, `MovementAnalyzer`, `GeoMath`, `PointSample`, `DeviceState`, `Decision`, `TraccarPayload`, `TraccarClient`), `app/Http/Controllers/Tracking/*`, `app/Events/VehiclePositionUpdated.php`, `config/tracking.php`, `routes/tracking.php`, the migrations `2026_11_10_004838_create_vehicle_tracking_tables.php` and `2026_12_17_*`, and `deploy/README.md` |
| Starter kit | `~/Sites/starterkit-master` (GitHub `selase/starterkit-master`): Laravel 13, Inertia and React, Reverb, Sanctum, Pest, spatie permission, health and backup |
| Upstream Traccar | `github.com/traccar/traccar`. The configuration keys are documented in `src/main/java/org/traccar/config/Keys.java`. |

## Starter kit: what to reuse and what to fix

- **Reuse:**
  - landlord and tenant migrations with `isolation_mode` (`shared`, `db_per_tenant` or `byo`);
  - `TenantScope` and `BelongsToTenant`;
  - hashed `TenantApiKey` keys and the `AuthenticateWithApiKey` middleware;
  - `WebhookEndpoint`, whose secret is stored encrypted, and `WebhookCall`;
  - `DataExportRequest`, the health checks and the admin console design.
- **Fix first:**
  - `app/Jobs/BuildDataExportJob.php` and `app/Jobs/PurgeExpiredDataJob.php` import classes that don't exist (`App\Services\Compliance\DataExportService`, `LegalHoldService`, `RetentionPolicyService` and `App\Models\RetentionPolicy`).
  - `app/Jobs/SendWebhookJob.php` swallows failures, so it never retries, and signs without a timestamp.
  - The webhook migrations sit outside `database/migrations/landlord`.
- **Database:** the kit defaults to MySQL. The service uses Postgres.

## How the current school-app integration works (to be replaced)

- **Traccar to app:** Traccar forwards each position as JSON (`{"position":{...},"device":{...}}`, speed in knots) to `POST /api/tracking/traccar` with `Authorization: Bearer <TRACCAR_WEBHOOK_TOKEN>`.
- **Storing positions:** the app locks the device row, skips duplicates by (`tracking_device_id`, `fix_time`), and updates trips, mileage, daily stats and live state in one transaction. It then broadcasts on `fleet.{tenant}.{branch}` with Reverb.
- **Managing Traccar:** the app adds and removes Traccar devices through Traccar's REST API using the service account token. Its daily `tracking:secure-traccar` job switches Traccar sign-up off and shares devices with Traccar's administrators.
- **Admin page gate:** Caddy protects Traccar's admin page with `forward_auth` to the app's `/api/tracking/traccar-access`. In the new design this moves to the tracking service.
- **Current retention:** one setting for everyone, `TRACKING_RETENTION_DAYS` (default 365), applied by `tracking:prune-positions`.

## Open questions (ask the owner)

1. Is the school app's tracking already used in production with real vehicles? This decides whether stage 4 needs a careful live switch-over with history import, or a fresh start.
2. Roughly how many vehicles in the first year? This sets the load test and starting server sizes.
3. Is a download link enough for exports at first, or does a client need delivery to their own S3 or SFTP?

Design section 14 also lists smaller choices Claude made (batching, the confirm-then-delete timing, retention periods and others) for the owner to check.

## Rules for working here

- **Production servers are read-only by default.** Ask before any deploy, migration, seed, restart or `.env` change.
- **Never print, log or commit tokens, passwords or private keys.** Each server's `.env` is created by `setup.sh` and is never committed.
- **Local toolchain (macOS):** Node comes from nvm and PHP and Composer from Laravel Herd, and neither loads in a non-interactive shell. Activate them before use, and don't report them as missing until you have:
  ```bash
  export NVM_DIR="$HOME/.nvm"; . "$NVM_DIR/nvm.sh"
  PHP="$HOME/Library/Application Support/Herd/bin/php"
  ```
- **Disk space is tight** on this Mac (about 33 GB free). Clean up anything large you create.
- **Follow existing patterns.** Check the starter kit and `twoxcube` before inventing new ones.
- **Writing style for the owner:** plain language, short answers, a recommendation rather than a list of options, and honest reporting of anything skipped or unverified.
