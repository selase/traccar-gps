# Tracking Service: Step-by-Step Implementation Plan

Approved design: [`docs/superpowers/specs/2026-12-22-tracking-service-design.md`](../specs/2026-12-22-tracking-service-design.md)
Target repo: `/Users/selase/Sites/tracking-service` (cloned from `https://github.com/selase/starterkit-master.git` — never modify `~/Sites/starterkit-master`)
Database: PostgreSQL (Laravel Cloud Neon in same region as app)

> **Note:** When `/Users/selase/Sites/tracking-service` is initialized, mirror this plan into `conductor/tracks.md` and `conductor/track.md` per workspace conventions.

---

## Stage 1: Foundation (Clone, Starter Kit Fixes, Core Tenant/Client/API)

**Goal:** Bootable Laravel 13 + Postgres service cloned from `starterkit-master` with kit gaps fixed, `clients` + `client_settings` + `TenantApiKey` working, and deployed to Laravel Cloud staging.

1. **Clone and decouple repository**
   - Clone `~/Sites/starterkit-master` (or GitHub `selase/starterkit-master`) into `/Users/selase/Sites/tracking-service`.
   - Remove/replace `origin` remote so pushes never target `starterkit-master`.
   - Configure `.env` and `phpunit.pgsql.xml` for PostgreSQL (`pgsql`).
   - Run `composer install` and `npm install` (with nvm + Herd PHP active), verify baseline Pest suite passes on Postgres.

2. **Fix starter kit gaps**
   - **Webhook migrations:** Move `2026_01_26_223123_create_webhook_endpoints_table.php` and `2026_01_26_223124_create_webhook_calls_table.php` into `database/migrations/landlord/`.
   - **Webhook signing & retries (`app/Jobs/SendWebhookJob.php`):**
     - Implement `X-Signature: t=<unix>,v1=<HMAC-SHA256("t.body")>` using `WebhookEndpoint->secret`.
     - Add `$tries`, exponential `$backoff` (up to 24 hours), and re-throw on HTTP failure or exception so the queue retries.
     - Support a `supersedes_key` / `skip_retry_on_superseded` option for `positions.batch` live batches so stale live batches are not retried once replaced.
   - **Compliance / export / retention jobs:**
     - `BuildDataExportJob.php` and `PurgeExpiredDataJob.php` reference missing `App\Services\Compliance\*` and `App\Models\RetentionPolicy`. Replace/implement clean tracking-specific services (`TrackingExportService`, `TrackingRetentionService`) and remove/fix broken references so `phpstan` and Pest pass with zero missing classes.

3. **Core schema & models (Postgres)**
   - Create migrations in `database/migrations/landlord/` (or tenant-scoped under `shared` mode with `BelongsToTenant` + `TenantScope`):
     - `clients` (`id`, `tenant_id`, `external_ref`, `name`, `timezone`, unique `['tenant_id', 'external_ref']`).
     - `client_settings` (`client_id`, `update_mode` [`live`/`interval`], `update_interval_minutes`, `export_frequency` [`off`/`daily`/`monthly`], `export_delivery` [`link`/`s3`/`sftp`], `export_destination` [encrypted jsonb], `keep_positions_days`, `delete_after_export`, `keep_summaries`).
     - `delivery_cursors` (`tenant_id`, `client_id`, `last_sent_at`).
   - Add `portal_enabled` boolean on `tenants` (for Stage 6 standalone customers).

4. **API v1 foundation & auth**
   - Wire `routes/api_v1.php` under `/v1` using the kit's `AuthenticateWithApiKey` middleware (hashed `TenantApiKey`, optional IP allowlist).
   - Implement `PUT /v1/clients/{ref}` to create/update `Client` and `ClientSetting`.
   - Enforce strict tenant + client ownership checks on every endpoint.

5. **Tests & Stage 1 gate**
   - Pest tests: API key auth (401/403 on missing/invalid/wrong-IP keys), `PUT /v1/clients/{ref}`, tenant isolation (Tenant A cannot read/overwrite Tenant B's client), `SendWebhookJob` timestamped HMAC signature and retry behavior.
   - Run `phpstan`, Pint, and Pest. Deploy to Laravel Cloud staging and verify `/health`.

---

## Stage 2: Devices, Traccar Integration, Intake & Catch-Up

**Goal:** Register/remove devices in Traccar via API, ingest positions synchronously with `twoxcube`'s trip/mileage/daily-stats engine, and recover missed positions.

1. **Device & tracking tables**
   - `devices` (`id`, `tenant_id`, `client_id`, `unique_id` **globally unique**, `kind` [`tracker`/`phone`], `protocol`, `asset_ref`, `label`, `traccar_device_id`, `is_active`, latest-position columns, movement/trip state columns).
   - `positions` (`id`, `tenant_id`, `client_id`, `device_id`, `asset_ref`, `fix_time`, `server_time`, coordinates, speed, heading, satellites, hdop, accuracy, ignition, odometer, distance, validity, `attributes` jsonb; unique `['device_id', 'fix_time']`, BRIN index on `fix_time`).
   - `trips` and `daily_stats` (ported from `twoxcube` with `tenant_id`, `client_id`, `device_id`, `asset_ref` — no school/lesson/branch columns).

2. **Port `twoxcube` tracking engine**
   - Fetch latest `app/Tracking/*` from `selase/twoxcube` `main` via `gh api` (do not use out-of-date local clone).
   - Port `GeoMath`, `PointSample`, `DeviceState`, `Decision`, `MovementAnalyzer`, `TraccarPayload`, `TraccarClient`, and `PositionIngestor` into `app/Tracking/`.
   - Strip `twoxcube`-specific `tenant`/`branch`/`lesson` references; bind to `Device`, `Position`, `Trip`, `DailyStat`.

3. **Device API & Traccar registration**
   - `config/tracking.php`: protocol-to-port mapping (OsmAnd/phones, H02, GT06, Teltonika, watch) and Traccar connection config.
   - `GET /v1/clients/{ref}/devices` (latest position + computed online/offline status).
   - `POST /v1/clients/{ref}/devices` (registers in Traccar, returns setup host/port or `https://<gps-host>/track`; returns `409` if `unique_id` already exists anywhere in the service).
   - `DELETE /v1/clients/{ref}/devices/{id}` (removes from Traccar and deactivates/soft-deletes).

4. **Position intake (`POST /ingest/traccar`)**
   - Middleware: verify bearer token (`TRACCAR_WEBHOOK_TOKEN`) AND Traccar server Elastic IP allowlist.
   - Lock `devices` row (`lockForUpdate`), skip duplicate `fix_time`, flag late points, update trips/mileage/daily stats/latest position in one DB transaction.
   - Return `2xx` for stored, duplicate, late, or unknown devices; `5xx` only on real failures so Traccar retries.
   - Move Traccar admin `forward_auth` endpoint (`/api/tracking/traccar-access`) to the service.

5. **Catch-up job & `traccar-gps` repo updates**
   - Scheduled job every 5 minutes (plus startup/post-deploy command): compare Traccar `lastUpdate` vs `devices.server_time`, fetch missing window via `GET /api/positions?deviceId&from&to`, feed through `PositionIngestor`.
   - In `selase/traccar-gps` (`traccar/`): update `FORWARD_URL` template, enable only configured protocols (`protocols.enable`), add nightly 7-day cleanup keeping `tc_devices.positionid`.

6. **Tests & Stage 2 gate**
   - Port `twoxcube`'s movement/trip/mileage tests.
   - Add Pest tests for: global `unique_id` conflict (`409`), intake auth + IP check (401/403), duplicate/late/out-of-order points, catch-up job backfilling gaps.
   - Point staging Traccar server at staging service and verify live ingestion.

---

## Stage 3: Delivery (Webhooks, Events, History API, OpenAPI)

**Goal:** Deliver live (`~2s` batched) and interval (`positions.snapshot`) updates, lifecycle events, history/trip/stats endpoints, and OpenAPI spec.

1. **Live & interval delivery**
   - Live clients: buffer/collect moved vehicles per tenant and dispatch `positions.batch` every ~2 seconds via `SendWebhookJob` (with latest position + `fix_time`, no retry once superseded).
   - Interval clients: scheduled job checking `delivery_cursors` every minute, sending `positions.snapshot` for clients due (`now - last_sent_at >= update_interval_minutes`).
   - Lifecycle events: `trip.started`, `trip.ended`, `device.online`, `device.offline` (online/offline thresholds: `3 * interval` for interval clients, `10 minutes` for live clients).

2. **History, trips & stats API**
   - `GET /v1/devices/{id}/positions?from&to&simplify=` (enforce max 7-day window; optional Douglas-Peucker simplification ported from `twoxcube`).
   - `GET /v1/clients/{ref}/trips?from&to&asset_ref=`
   - `GET /v1/clients/{ref}/daily-stats?from&to`
   - Generate OpenAPI 3.1 spec (served at `/v1/openapi.json` / docs route).

3. **Tests & Stage 3 gate**
   - Pest tests for batching, interval cursor advancement, offline detection, 7-day window guard, Douglas-Peucker simplification, and cross-tenant/cross-client isolation on all read endpoints.

---

## Stage 4: School App (`twoxcube`) Integration

**Goal:** Switch `twoxcube` cleanly onto the tracking service on staging, then production (no live vehicles or production history to migrate).

1. **In `selase/twoxcube`:**
   - Replace `TraccarClient` and `TraccarWebhookController` with a `TrackingServiceClient` and signed webhook receiver (`X-Signature` with 5-minute replay window).
   - Keep `twoxcube`'s map UI, Reverb channels (`fleet.{tenant}.{branch}`), permissions, and `ScheduleLessonResolver` (linking trips to lessons/instructors on `trip.ended`).
   - Fetch history/trips/daily-stats from the tracking service API; store only latest position per vehicle locally.
   - Remove `tracking:prune-positions` and `tracking:secure-traccar`.

2. **Verification**
   - Run `twoxcube` test suite + staging end-to-end test (phone/simulator -> staging Traccar -> staging Tracking Service -> webhook -> staging `twoxcube` map).

---

## Stage 5: Client Rules (Exports, Confirmation, Deletion, Retention)

**Goal:** Per-client scheduled CSV exports, confirm-before-delete safety guarantee, S3 provision, and automated retention purging.

1. **Exports schema & builder**
   - `exports` table (`id`, `tenant_id`, `client_id`, `period_start`, `period_end`, `status`, `file_path`, `row_counts`, `delivered_at`, `confirmed_at`, `data_deleted_at`, `expires_at`).
   - Exporter interface (`ExportDeliveryDriver`) with `LinkDeliveryDriver` implemented (private object storage + 7-day signed download URL) and `S3DeliveryDriver` stub/interface ready for `export_destination` config.
   - Scheduled job running hourly, dispatching daily (02:00 in client timezone) and monthly (1st of month in client timezone) builds: `positions.csv`, `trips.csv`, `daily_stats.csv` (UTC ISO 8601) zipped.
   - Send `export.ready` webhook.

2. **Confirmation & safe deletion**
   - `GET /v1/clients/{ref}/exports` and `POST /v1/exports/{id}/confirm`. Downloading does not confirm (owner's decision, 2026-12-24).
   - Nightly deletion job:
     - Only delete period positions when `delete_after_export = true` AND `confirmed_at` is at least **3 days** ago (delete trips/daily_stats too unless `keep_summaries = true`).
     - If unconfirmed after 7 days: keep data, emit `export.failed`, alert team. **Hard invariant: never delete unconfirmed data.**
     - Delete expired export zip files after 30 days.
   - Nightly retention job for non-export clients: batch-delete positions older than `keep_positions_days`.

3. **Tests & Stage 5 gate**
   - Adversarial Pest tests: unconfirmed export after 7+ days retains 100% of positions; confirmed export deletes only after 3 days and respects `keep_summaries`; timezone boundary tests; retention batch deletion.

---

## Stage 6: Client Portal (Standalone Customers)

**Goal:** Browser portal for standalone customers without their own app, using the starter kit's Inertia + React + Reverb stack.

1. **Auth & tenant scoping**
   - Enable portal login for tenants with `portal_enabled = true` using the kit's existing `User` + `TenantScope` + `spatie/laravel-permission`.
   - Ensure portal users only see their own tenant's client/devices/exports.

2. **Portal UI & Reverb live map**
   - Broadcast `VehiclePositionUpdated` on private channel `tracking.tenant.{id}` when `portal_enabled = true`.
   - Inertia/React pages:
     - **Live Map & History:** vehicle markers, "Updated N seconds ago" badge, trip polyline & daily stats.
     - **Devices:** add/remove tracker or phone, display setup host/port or phone URL.
     - **Settings & Exports:** update speed (live/interval), retention/export schedule, download ready CSVs.

3. **Tests & Stage 6 gate**
   - Pest tests for portal auth, Reverb channel authorization (Tenant A cannot subscribe to Tenant B's channel), device CRUD, and export download authorization.

---

## Stage 7: Operations, Load Test & Launch Checks

**Goal:** Admin console, observability, backup/restore drills, load test, and field test before production launch.

1. **Admin console (team-only)**
   - Inertia/React pages using starter kit design system: Applications (tenants, API keys, webhook endpoints), Clients & settings, Devices & last-heard-from, Webhook delivery logs/failures, Exports & statuses, System health (`spatie/laravel-health`).
2. **Traccar server ops (`traccar-gps`)**
   - Confirm Laravel Cloud TCP limitation with Laravel support.
   - Nightly `pg_dump` to S3 (7-day retention), uptime alert, written & tested restore drill.
3. **Pre-launch drills**
   - **Load test:** 100–200 simulated vehicles sending every 10s (10–20 pos/sec) + webhook delivery on target Laravel Cloud instance sizes.
   - **Outage drill:** Stop service for 10 minutes, verify Traccar retries + catch-up job fills 100% of the gap.
   - **Field test:** Real drives with chosen hardware tracker(s) + Android + iPhone, comparing positions, ignition, and mileage.
