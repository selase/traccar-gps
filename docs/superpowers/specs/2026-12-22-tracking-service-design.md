# Tracking service: design

Status: draft for approval · 2026-12-22 (Antigravity marked it approved; not yet approved by the owner)

## 1. Why

Vehicle tracking was built inside the school management app (`selase/twoxcube`). Other applications will need tracking too, so it becomes a service of its own that any application can use. The school app is the first one.

Clients (for example, each school) want different things:

- some want live positions, others an update every 15 minutes;
- some want their data exported as CSV every day or every month, and then removed from our servers.

We will support both hardware trackers and phones. The tracker models aren't chosen yet.

## 2. Goals, non-goals, anti-goals

**Goals**

- One tracking service that any application can use through an API and webhooks, with no school-specific logic in it.
- Per-client settings: update speed, CSV export schedule, and how long detailed data is kept.
- Hardware trackers and phones, with tracker models added later through configuration rather than code.
- Data from one application, and from one client, is never visible to another.
- No position is lost when the service or an application is briefly down.
- The school app moves cleanly onto the service (`twoxcube` is currently in testing with no real vehicles in production yet, so no live cutover is needed).

**Non-goals (for now)**

- Custom app-specific UI and billing. Consuming applications draw their own maps and reports; the service provides only a simple Client Portal (live map, devices, trips, exports) for standalone customers without their own app.
- Geofences, alerts and remote engine stop. The design leaves room for them.
- Replacing Traccar.

**Anti-goals: these would make it a failure even if it works**

- Deleting a client's data before their export has been delivered and confirmed.
- Showing an old position as if it were live.
- One application, or one client, seeing another's vehicles.
- A design that only works for the school app.

## 3. Constraints

- **Laravel Cloud doesn't accept raw TCP connections.** Its documentation describes HTTP only, and hardware trackers need their own TCP ports, so the part that receives tracker data needs its own server. Confirm this with Laravel support before launch.
- **Traccar sends positions to a single address** with a single access token. Its JSON shape is `{"position": {...}, "device": {...}}`, as `twoxcube` already parses.
- **Traccar retries a failed delivery 10 times over about 100 seconds**, then drops it from the delivery queue. The position is still in Traccar's own database.
- **Traccar never deletes old positions by itself.** Its only cleanup task removes temporary users.
- **Laravel Cloud's Postgres must be in the same region as the app.** Postgres regions include `eu-west-2` (London) and `eu-central-1` (Frankfurt). Traccar's AWS server goes in the same region.
- **Tracker models are unknown.** Traccar supports more than 250 protocols. Changing the sending interval remotely is supported for some (H02, watch) and not others, so it is never assumed.

## 4. Approaches considered

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | A separate Laravel tracking service on Laravel Cloud, with Traccar on its own AWS server receiving device data | One more app to run. It reuses the Laravel tracking code that already works, and Traccar can be replaced later without changing any application. |
| B | A Go service that also replaces Traccar | Fewer parts to run, but means writing and testing protocol decoding before the tracker models are known, and rewriting tracking code that already works |
| C | Every application talks to Traccar directly | Least work at first, but each application rebuilds client rules, exports, deletion and trips. It isn't a shared service. |

**Laravel Go** (Laravel's new framework for the Go language) is a public beta from December 2026, and its interface may still change. It isn't suitable as the foundation now. If position intake ever outgrows PHP, that one part can be rewritten in Go (with Laravel Go, if it's stable by then) behind the same API.

## 5. Architecture

```
Trackers (TCP) ─┐                         ┌─────────────────────────┐   webhooks   ┌─ School app
Phones (HTTPS) ─┼─▶  Traccar server  ────▶│    Tracking service     │─────────────▶├─ Future app
                │    AWS, Docker:         │    Laravel Cloud        │◀──── API ────└─ Future app
                    Caddy · Traccar ·     │    Postgres · queues ·  │
                    Postgres              │    object storage       │
                         ▲                └────────────┬────────────┘
                         └──── device add/remove, ─────┘
                               catch-up reads
```

| Part | Runs on | Job |
|---|---|---|
| Traccar server (this repo, `traccar/`) | One small AWS server (start at 1 CPU, 2 GB), Docker | Receives tracker and phone data, decodes it, forwards it to the service, and keeps a short safety copy |
| Tracking service (new repo) | Laravel Cloud | Records of apps, clients and devices; positions, trips and mileage; per-client rules; exports and deletion; webhooks and API; Client Portal for standalone customers; your team's admin console |
| Applications | Wherever they run | Their own users, screens and maps. They hold only each vehicle's latest position. |

## 6. Building blocks

- **The starter kit, `selase/starterkit-master`**: Laravel 13, Inertia with React, Reverb, Sanctum, Pest, `spatie/laravel-permission`, `spatie/laravel-health` and `spatie/laravel-backup`. No Filament.
- **Reuse from the kit**: landlord and tenant tables with `TenantScope` and `BelongsToTenant`, hashed `TenantApiKey` keys, `WebhookEndpoint` and `WebhookCall`, `DataExportRequest`, the health checks, and the admin console design.
- **Finish in the kit before relying on it:**
  - `BuildDataExportJob` and `PurgeExpiredDataJob` reference classes that don't exist (`App\Services\Compliance\*`, `App\Models\RetentionPolicy`).
  - `SendWebhookJob` swallows failures, so it never retries, and its signature carries no timestamp.
  - The webhook tables live outside `migrations/landlord`.
- **Database**: Postgres for the whole service (the kit defaults to MySQL).
- **Reuse from `twoxcube`**: `MovementAnalyzer`, `GeoMath`, `PointSample`, `DeviceState`, `Decision`, the main logic of `PositionIngestor` (trips, mileage, daily stats, duplicate and out-of-order handling), `TraccarPayload` and `TraccarClient`. Strip the tenant, branch and lesson parts.

## 7. Data model

Terms:

- **Application**: a system that uses the service, such as the school app. It is the kit's **tenant**, with its own API keys and webhook endpoints.
- **Client**: an application's customer, such as one school. Each client has its own settings. Consuming apps handle their own clients' logins.
- **Standalone client**: a customer without their own application. Modeled as a **tenant** with portal login enabled, using the starter kit's `User` accounts and `TenantScope` isolation.
- **Device**: one tracker or phone.

Main tables (all tenant-scoped except where noted):

| Table | Key columns | Notes |
|---|---|---|
| `clients` | `id`, `tenant_id`, `external_ref` (the application's own id), `name`, `timezone` | Unique on (`tenant_id`, `external_ref`) |
| `client_settings` | `client_id`, `update_mode` (`live` / `interval`), `update_interval_minutes`, `export_frequency` (`off` / `daily` / `monthly`), `export_delivery` (`link` / `s3` / `sftp`), `export_destination` (encrypted jsonb for S3 config later), `keep_positions_days`, `delete_after_export`, `keep_summaries` | Defaults: live, `link` delivery, no export, positions kept for 365 days, summaries kept |
| `devices` | `id`, `tenant_id`, `client_id`, `unique_id` (IMEI or phone id; **unique across the whole service**), `kind` (`tracker` / `phone`), `protocol` (`gt06`, `teltonika` and so on, or null for phones), `asset_ref`, `label`, `traccar_device_id`, `is_active`, latest-position columns, movement and trip state columns | `asset_ref` is the application's id for the vehicle, so history survives a device swap |
| `positions` | as in `twoxcube` (`fix_time`, `server_time`, coordinates, speed, heading, satellites, hdop, accuracy, ignition, odometer, distance, validity, `attributes` jsonb) plus `client_id` and `asset_ref` | Unique on (`device_id`, `fix_time`). BRIN index on `fix_time`. Monthly partitions when volume calls for it. |
| `trips`, `daily_stats` | as in `twoxcube`, with `client_id` and `asset_ref` in place of lesson and branch columns | |
| `exports` | `client_id`, `period_start`, `period_end`, `status`, `file_path`, `row_counts`, `delivered_at`, `confirmed_at`, `data_deleted_at`, `expires_at` | Adapts the kit's `DataExportRequest` |
| `delivery_cursors` | `tenant_id`, `client_id`, `last_sent_at` | When interval updates last went out |

**Isolation:**

- Every query runs under the kit's `TenantScope`.
- Every client-facing call also checks that the client belongs to the calling application.
- Tests must prove that one application can't read another's clients, and that one client can't read another's devices.
- Start with the kit's `shared` database mode. `db_per_tenant` stays available for a large application.

## 8. Main flows

### 8.1 Adding a device

1. The application calls `POST /v1/clients/{ref}/devices` with `unique_id`, `kind`, `protocol` (trackers only), `asset_ref` and `label`.
2. The service registers the device in Traccar through its API with the service account token. If another application or client already owns that `unique_id`, it answers `409`.
3. It returns the set-up details: the server name and port for that protocol, or the phone address `https://<gps host>/track`.
4. `DELETE` removes the device from Traccar, so its data is refused from then on.
5. Traccar keeps `database.registerUnknown` off, so devices that aren't registered are refused.

Ports per protocol live in configuration. Adding a model means opening its port on the Traccar server and adding one configuration line.

### 8.2 Receiving positions

1. Traccar forwards each position to `POST /ingest/traccar`. The request must carry the bearer token and come from the Traccar server's fixed IP (an AWS Elastic IP).
2. The service parses it, finds the device, and stores it in one transaction, using `twoxcube`'s logic: lock the device row, skip duplicates by `fix_time`, flag late points, then update trips, mileage, daily stats and the latest position.
3. Answers:
   - `2xx` for stored, duplicate, late or unknown-device positions;
   - `5xx` only on real failures, so Traccar retries.
4. A stored position is passed to delivery (8.3).

Synchronous processing is kept from `twoxcube` because it already handles concurrency and order. It must pass the load test in section 12 before launch.

### 8.3 Sending updates to applications

The client's update speed applies only to delivery. Positions are always received and stored at the device's own rate.

- **Live clients:** positions are collected per application and sent as one signed `positions.batch` webhook about every 2 seconds, holding the latest position for each vehicle that moved. That's one request per application, not one per vehicle.
- **Interval clients:** every N minutes, a `positions.snapshot` webhook carries each vehicle's latest position.
- **Other events:** `trip.started`, `trip.ended`, `device.online`, `device.offline`, `export.ready` and `export.failed`.
- **Signing and retries:**
  - Each webhook carries `X-Signature: t=<unix time>,v1=<HMAC-SHA256 of "t.body">`. Applications reject anything older than 5 minutes.
  - Failed deliveries retry with backoff for up to 24 hours, logged in `webhook_calls`.
  - Live batches are not retried once a newer batch has replaced them, because a newer position supersedes an old one.
- **Online status:** "offline" depends on the client's speed: three missed intervals, or 10 minutes for live clients. Every payload includes `fix_time`, so applications can show "Updated 8 seconds ago".
- **Pulling instead of pushing:** applications can also call the API (8.6) instead of, or as well as, receiving webhooks.
- **Client Portal live updates:** for signed-in standalone clients, live positions also broadcast over the starter kit's Reverb WebSockets (`tracking.tenant.{id}`) to update their portal map.

### 8.4 Recovering missed positions

Every 5 minutes, a job compares each active device's `lastUpdate` in Traccar with the service's latest `server_time` for that device. When the service is behind, it reads the missing window from Traccar's `GET /api/positions?deviceId&from&to` and feeds it through intake (8.2). Duplicates are skipped by `fix_time`.

Recovered points are stored and counted in daily stats and history. Like any late point, they don't change a trip that has already been worked out. The job also runs once at start-up and after every deployment.

### 8.5 Export, then delete

For each client with exports switched on, in the client's timezone (daily at 02:00 or monthly on the 1st):

1. Build the export for the previous period: `positions.csv`, `trips.csv` and `daily_stats.csv`, with ISO 8601 UTC times, zipped. Store it in private object storage (with the exporter interface and `export_destination` column ready for direct S3 delivery later).
2. Send `export.ready` with a download link that expires after 7 days. The application shows or forwards it to the client.
3. The export counts as **confirmed** only when the application calls `POST /v1/exports/{id}/confirm`. Downloading does not confirm it: email link scanners and chat previews open links too, and confirmation starts the deletion countdown (owner's decision, 2026-12-24).
4. If the client chose `delete_after_export`, delete the period's detailed positions **3 days after confirmation**. Delete trips and daily stats too, unless `keep_summaries` is on.
5. If an export isn't confirmed within 7 days, keep the data, send `export.failed`, and alert your team. **Nothing is deleted without confirmation.**
6. Delete export files after 30 days.

**Retention without exports:** a nightly job deletes positions older than the client's `keep_positions_days`, in batches.

**Backups** of the service database are kept for 14 days. Deleted data is therefore fully gone 14 days after deletion, and client-facing wording should say so.

### 8.6 API (version 1)

Calls are authenticated with the application's API key (the kit's `AuthenticateWithApiKey`) and scoped by client reference. An OpenAPI description ships with the service.

| Method and path | Purpose |
|---|---|
| `PUT /v1/clients/{ref}` | Create or update a client and their settings |
| `GET /v1/clients/{ref}/devices` | Devices with their latest position and status |
| `POST /v1/clients/{ref}/devices` · `DELETE …/devices/{id}` | Add or remove a device |
| `GET /v1/devices/{id}/positions?from&to&simplify=` | History, up to 7 days per request, optionally simplified (Douglas-Peucker, as in `twoxcube`) |
| `GET /v1/clients/{ref}/trips?from&to&asset_ref=` | Trips |
| `GET /v1/clients/{ref}/daily-stats?from&to` | Daily mileage, driving and idle time |
| `GET /v1/clients/{ref}/exports` · `POST /v1/exports/{id}/confirm` | Exports |

### 8.7 Admin console (your team only)

The starter kit's Inertia and React console shows:

- applications, their API keys and webhook endpoints;
- clients and their settings;
- devices, with the last time each was heard from;
- webhook delivery history and failures;
- exports and their status;
- system health.

The Traccar admin page stays behind its IP gate. The Caddyfile's `forward_auth` moves from `twoxcube` to the service.

### 8.8 Client Portal (standalone customers)

For customers who don't have their own application, the starter kit's Inertia/React login and `TenantScope` power a simple Client Portal where signed-in users can:

- view a live map (updated via Reverb, showing "updated N seconds ago") and trip/mileage history;
- add or remove their own devices and view setup instructions;
- manage their update speed and retention settings, and download CSV exports.

## 9. Maps and the school app

**Maps:**

- Applications draw their own maps from webhooks and the API.
- They keep only each vehicle's latest position and fetch history when it's needed, so deleting a client's data leaves no copies behind.
- Standalone customers without their own app use the service's Client Portal map (8.8).

**Changes to the school app:**

- Replace `TraccarClient` and `TraccarWebhookController` with a client for the service, plus a webhook receiver that checks signatures.
- Keep its map, Reverb channels (`fleet.{tenant}.{branch}`), permissions and screens.
- Link trips to lessons and instructors when `trip.ended` arrives, using its existing `LessonResolver`.
- Switch cleanly to the service (no live production vehicles yet, so no live cutover or production history migration is required; a one-off import remains optional if test data is ever needed). Show history from the service API.
- Remove `tracking:prune-positions` and `tracking:secure-traccar`; the service takes over both jobs.

## 10. Traccar server changes (this repo)

- **Forwarding:** `FORWARD_URL` points at `https://<service>/ingest/traccar`, with a new token.
- **Protocols:** enable only those in use (`protocols.enable`), and publish their ports.
- **Safety copy:** a nightly job deletes Traccar positions and events older than **7 days**, keeping each device's latest position (`tc_devices.positionid`). This keeps the catch-up window without holding a second long-term copy.
- **Backups and alerts:** a nightly `pg_dump` to S3 kept for 7 days, an uptime alert, and a written, tested restore procedure.
- **Fixed address:** an Elastic IP, so the service can accept positions only from this server.

## 11. Security

- API keys are hashed (kit) and can be restricted by IP.
- Webhooks are signed with a timestamp.
- The intake endpoint needs both a token and the Traccar server's IP.
- Secrets live in Laravel Cloud secrets and the server's private `.env`.
- Device identifiers are unique across the whole service, so one client can't take over another's tracker.
- Phones identify themselves only by device id, as Traccar Client works today. That is acceptable for now; signed phone links can come later.
- Telescope stays off in production.

## 12. Testing and launch checks

- Pest tests for every API endpoint, the intake answers, webhook signing and retries, isolation between applications and between clients, export-then-delete including the "never delete unconfirmed" rule, retention, and catch-up.
- Port `twoxcube`'s tracking tests for trips and mileage with them.
- **Load test** on the planned Laravel Cloud size, at the expected peak plus headroom (expecting 10–50 vehicles in year 1, test at 100–200 vehicles every 10 seconds, about 10–20 positions per second), together with webhook delivery.
- **Field test** with at least one of each chosen tracker model and one Android and one iPhone phone, on real drives. Compare positions, ignition and mileage.
- **Outage drill:** stop the service for 10 minutes and confirm catch-up fills the gap.

## 13. Delivery stages

| Stage | Result |
|---|---|
| 1. Foundation | Service created from the starter kit on Postgres; the kit's webhook, export and retention gaps fixed; applications, clients and API keys working; deployed to a Laravel Cloud staging environment |
| 2. Devices and intake | Device API with Traccar registration; intake; trips, mileage and daily stats ported from `twoxcube`; catch-up; Traccar staging server pointed at the service |
| 3. Delivery | Live and interval webhooks, events, history API, OpenAPI document |
| 4. School app on the service | The school app reads from the service; tested on staging; clean switch-over (no live vehicles to migrate) |
| 5. Client rules | CSV exports, confirmation, deletion after export, per-client retention, expiring backups |
| 6. Client Portal | Standalone customer login, Reverb live map, device management, trips/stats history, settings, and export downloads |
| 7. Operations | Admin console, health checks and alerts, Traccar backups and restore drill, load test, field test |

If a client needs export and deletion from day one, stage 5 moves ahead of stage 4. A step-by-step implementation plan follows once this design is approved.

## 14. Decisions made by Claude (to check)

- Consuming applications' clients don't sign in to the service (apps act for them); standalone customers without their own app sign in to the service's Client Portal as a tenant.
- Live webhooks are batched about every 2 seconds per application.
- An export is confirmed by the application, or by the first download; data is deleted 3 days later.
- Summaries (trips and daily stats) are kept after deletion unless the client opts out.
- Traccar keeps a 7-day safety copy; service backups are kept for 14 days.
- Intake stays synchronous, as in `twoxcube`, subject to the load test.
- CSV times are in UTC.

## 15. Left to the builder

Table and class names, queue names and worker counts, partitioning timing, the exact CSV columns (follow the tables above), the admin console layout within the kit's design system, and the Laravel Cloud instance sizes after the load test.

## 16. Resolved questions (2026-12-22)

1. **Production vehicles in `twoxcube`:** None yet (`twoxcube` is set up for testing only), so Stage 4 is a clean switch-over without a live cutover or production history migration.
2. **Expected first-year scale:** Roughly 10 to 50 vehicles. Start with the smallest server sizes and load-test at 100–200 vehicles for headroom.
3. **Export delivery:** Download links are enough for launch, with schema and interface provisions (`export_delivery` and `export_destination`) ready for S3 delivery.
