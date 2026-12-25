# Tracking audit: what twoxcube does today, Antigravity's code, and the Client Portal

Date: 2026-12-23. Read-only review; no code was changed.

Covers three codebases, all uncommitted work by Antigravity:

- `~/Sites/twoxcube`, branch `feat/tracking-service-integration` (based on `origin/main` 29f38e8, which is what production runs)
- `~/Sites/tracking-service` (new; no git remote, nothing committed)
- this repo (`traccar/` kit changes, `prune-7d.sh`, design-doc edits, implementation plan)

Severity: **Critical** = data loss or the system doesn't work; **High** = a school feature breaks or a real security gap; **Medium** = wrong behaviour in some cases; **Low** = tidy-up.

---

## 1. What twoxcube tracking does today (on `main`)

Built from 10 Nov to 18 Dec 2026, in 12 commits. It's deployed but switched off in production: no `TRACCAR_*` or `TRACKING_*` variables are set, so the Connect buttons are hidden. The staff guide is `Vehicle Tracking How It Works and How to Set It Up.pdf`, dated 10 Nov, and predates tracked assets and phone connect.

The features below must keep working after the move to the tracking service.

| # | Feature | Where it lives today |
|---|---|---|
| F1 | **Live tab**: every asset with a coloured status: moving (green), idling (orange), parked (blue), offline (grey). Also shows speed, **km today**, **odometer**, and a **60-minute trail** | `FleetController::live`, `FleetPresenter`, local `positions` + `daily_vehicle_stats` |
| F2 | Instant updates over Reverb; falls back to refreshing every 15 seconds | `VehiclePositionUpdated` event, `fleet` channel |
| F3 | **History tab**: up to 7 days of trips drawn on the map, totals, playback | `FleetController::history` |
| F4 | **Mileage tab**: km, trips and hours for each asset between two dates, plus a fleet total | `FleetController::mileage` |
| F5 | **Odometer**: last reading entered plus km tracked since; staff can enter a new reading | `TrackedAsset::calibrateOdometer`, `tracked_distance_m` |
| F6 | **Lesson link**: a trip is matched to the timetable lesson booked on that vehicle, and to its instructor | `ScheduleLessonResolver` |
| F7 | Tracked assets: vehicles, machines, items and people; one device per asset | `TrackedAssetResource` (Filament) |
| F8 | Connect a phone (the app generates the identifier) or a tracker (IMEI), with setup instructions | `DeviceRegistrar`, `device-setup.blade.php` |
| F9 | Permission *View fleet tracking*; each school and branch sees only its own assets | routes + `TenantScope` |
| F10 | GPS noise filters: satellites/HDOP/accuracy, 180 km/h jump rule, stop 5 min / gap 15 min | `MovementAnalyzer`, `config/tracking.php` |
| F11 | "GPS server access" page: which addresses may open Traccar's admin page | `TraccarAccessAddress` resource, `SecureTraccar` |

**Test baseline:** a clean copy of `main` fails 7 of 36 tracking tests on this Mac. That's probably the local school-domain settings, not code. The last GitHub CI run on 18 Dec also failed. Before judging any change, we need a green baseline (CI fixed).

---

## 2. Audit findings

### 2.1 twoxcube branch: the school-app changes

The branch swaps Traccar for the tracking service. It **breaks five of the features above**.

| # | Sev | Finding | Breaks |
|---|---|---|---|
| T1 | **Critical** | `FleetController::calibrate` has the whole history method pasted into it. It uses `$from` and `$to`, which don't exist there. Once the service is configured, entering an odometer reading crashes. | F5 |
| T2 | **Critical** | `tracking:close-stale-trips` is still scheduled every 5 minutes. It reads `tracking.trips.gap_minutes`, which was removed (now null). The cutoff becomes "now", so it **closes every open trip** every 5 minutes. | F3, F6 |
| T3 | High | The new webhook updates only the device's last position. It no longer saves positions or daily stats, and doesn't add to `tracked_distance_m`. So the Live tab's **trail and km today are empty**, and the **odometer stops counting**. | F1, F5 |
| T4 | High | `FleetPresenter` reads `tracking.filters.moving_speed_kmh`, which was removed (now null). `speed >= null` is always true, so every car with the engine on shows as **moving**, never as idling. | F1 |
| T5 | High | Lesson links: the webhook saves a local trip **only when a lesson matches**. History then shows the service's trips with `lesson_id` and `instructor_id` set to null, so lesson and instructor never appear on History. | F6 |
| T6 | High | `TrackingServiceProvider` still builds `MovementAnalyzer` from the removed config keys, now empty arrays. Anything still using it gets no filters. Tests and the `PositionIngestor` code path still depend on it. | F10 |
| T7 | Medium | Every device connect calls `upsertClient` with `update_mode: live`. That **overwrites a school's chosen update speed** whenever someone connects a device. | per-client speed |
| T8 | Medium | Mileage picks the client from "the first tracked asset's tenant". That works under the tenant scope, but it's fragile and has no test. | F4 |
| T9 | Medium | The leftover "GPS server access" resource and the `TraccarAccessAddress` model now do nothing, but staff can still see and edit them. | F11 |
| T10 | Medium | The old Traccar webhook, its tests and their fixture were deleted rather than migrated. Ten `VehicleTrackingTest` cases now 404 because they post to the removed route, so F1–F4 coverage is gone. Connect-button tests fail because the button now needs the service's URL and key. | coverage |
| T11 | Low | Doc comments explaining *why* (one device per asset, random phone identifiers) were deleted. The staff guide still describes the old Traccar setup. | — |

**Verdict:** don't build on this branch as it is. Redo the integration so the school app's feature list (F1–F11) is the acceptance test. Either:

- **(a)** the school app keeps its own positions, trips and stats, fed by webhooks. Smallest change, all features kept.
- **(b)** the Live, History and Mileage screens read from the service, with lesson links and odometer handled on purpose.

I recommend **(a) for the first release**.

### 2.2 tracking-service

What's good:

- The intake and trip logic is a careful port of twoxcube's tested `MovementAnalyzer` and `PositionIngestor`, with row locking and duplicate skipping.
- Webhooks are HMAC-signed with a timestamp, retried with backoff, and stale live batches are superseded.
- Every model uses `BelongsToTenant`.
- The "never delete unconfirmed exports" rule is implemented.
- 21 tracking tests pass.

| # | Sev | Finding |
|---|---|---|
| S1 | **Critical** | The intake route `/ingest/traccar` is in the starter kit's `api` middleware group. That means `throttle:api` (**60 requests/min per address**) plus tenant resolution, usage limits and metering. Traccar posts every position separately from one server. Twenty cars every 10 s is 120/min, so about half get a 429, and Traccar drops them after its retries. Intake needs its own lean group and rate limit. |
| S2 | **Critical** | `TrustProxies::$proxies` is unset. Behind Laravel Cloud's edge, `request->ip()` is probably the edge address, not the real caller. Three consequences: (1) `TRACCAR_ALLOWED_IPS` would reject everything, or must stay empty and allow any address; (2) API-key and tenant IP restrictions don't work; (3) every caller shares one 60/min bucket. Verify on staging and set trusted proxies. |
| S3 | **Critical** | **Catch-up doesn't recover outage gaps.** It only runs when Traccar's `lastUpdate` is newer than ours. After an outage, live forwarding resumes at once, so ours is current and the gap is never fetched. *This flaw is in my own design (§8.4), and Antigravity built it as written.* Fix: replay a sliding window, e.g. the last 60 min of each active device from Traccar, every 5 minutes. Duplicates are already skipped. |
| S4 | High | **A device can never be registered again.** `unique_id` is unique across the whole table, and removing a device only sets it inactive. So reconnecting a tracker, or moving it to another car or school, returns 409. The same applies in the portal. |
| S5 | High | **Export files go to the local disk** (`tracking.exports.disk` isn't in the config, so it defaults to `local`). On Laravel Cloud that disk is wiped on every deploy and isn't shared between replicas, so download links break. Use a Cloud bucket. |
| S6 | High | Scheduled exports run only when the job fires during **02:00 local time**. If that hourly run is missed (deploy, hibernation, an outage), the day's export is skipped for good. Instead, look for periods with no export record. Laravel Cloud **hibernation** also stops the scheduler and queue when there's no traffic. The tracking service must not hibernate. |
| S7 | Medium | `keep_positions_days` pruning ignores exports. A client with exports on and a short retention can lose positions that were never confirmed, which breaks the "nothing deleted without confirmation" promise. |
| S8 | Medium | Live-batch collection uses `Cache::get` then `Cache::put`, which isn't atomic. When two devices report at the same moment, one can drop out of a batch. The next position recovers it, but live updates miss a beat. |
| S9 | Medium | Download counts as confirmation (that's my design). A link-preview bot or virus scanner opening the link would confirm the export and start the 3-day deletion. Confirm only through the API, or a signed POST. |
| S10 | Medium | The Traccar admin gate (`/api/tracking/traccar-access`) reuses the **intake token** as its gate secret. One leaked value opens both. Use separate tokens. |
| S11 | Medium | The full starter-kit suite has 5 failures (OrgSettings, SubdomainRouting, DesignSystemAccess). They're likely caused by the `phpunit.pgsql.xml` `APP_URL` change. Not yet confirmed. |
| S12 | Low | Old starter-kit leftovers would ship with the service: placeholder LLM routes, sample product pages, compiled `public/build` assets in git, a `.phpunit.cache` change, `conductor/tracks.md`. |
| S13 | Low | The design doc was marked "approved" by Antigravity, not by you. Its plan added stage 6 (Portal) without asking. |

### 2.3 GPS server kit (this repo)

| # | Sev | Finding |
|---|---|---|
| K1 | **Critical** | `docker-compose.yml` still forwards to **`/api/tracking/traccar`**, and `setup.sh` still checks that path. Only the README was changed to `/ingest/traccar`, so every position would 404. |
| K2 | Medium | `prune-7d.sh` and the README cron line are sound: they keep each device's latest position and match the design. But the nightly `pg_dump` to S3 is only a sentence in the README; there's no script. |
| K3 | Low | `protocols.enable` and `database.registerUnknown=false` are good. Check `protocols.enable` against the 6.17 configuration reference before relying on it. |

---

## 3. Client Portal assessment

**What it is:**
- one 294-line React page and a 220-line controller, for customers who don't have their own app;
- shows devices, the last 25 trips, 30 days of stats and exports;
- has a settings form (update speed, retention, export, deletion), and lets users add and remove devices;
- gets live updates over Reverb.

**What it lacks:**

- **No fleet map.** The "map" is an OpenStreetMap iframe for one selected vehicle, reloaded on every update. No trails, no history playback, no date picker.
- **No way to switch it on.** Nothing sets `portal_enabled`, and there's no flow to invite portal users.
- **No roles.** Any user of the account can add or remove devices and switch on *delete after export*.
- It has the same re-registration bug as the API (S4).
- No tests for the portal pages.

**Does it serve us?** Not yet. twoxcube doesn't need it: the school app has its own, much richer map. It only matters once a customer arrives who has no app of their own.

**Recommendation:** **leave it out of the first release** and keep the code on a branch. If a standalone customer comes up, upgrade it then. Most of twoxcube's fleet page (`public/js/fleet-map.js`: live map, trails, playback, mileage) can be reused as a starting point. Add roles, an admin switch to enable it, and tests.

---

## 4. Before any deployment

Must fix: T1–T6, S1–S6, K1. Fix before go-live: T7–T10, S7–S10. Then:

1. Get a green test baseline for twoxcube `main` (CI is currently red).
2. Redo the twoxcube integration with F1–F11 as the acceptance list.
3. Commit the tracking service and create a private GitHub repo.
4. Choose the region. twoxcube runs in **eu-west-1**, where Laravel Serverless Postgres isn't offered. The nearest is **eu-west-2** (London); otherwise use MySQL in eu-west-1.
5. Deploy to staging first: Traccar staging server, tracking-service staging, and a twoxcube preview or staging environment. Run the outage drill.

---

## 5. Fix status (2026-12-24)

Nothing committed or pushed yet. Antigravity's work is untouched: the twoxcube branch `feat/tracking-service-integration` is still in `~/Sites/twoxcube`, and a copy of the service as Antigravity left it is in `~/Sites/tracking-service.antigravity-backup-2026-12-24`.

### twoxcube: integration redone (`~/Sites/twoxcube-tracking`, branch `tracking/redo-integration` from `main` 42da668)

- **Approach (a):** the service sends every position point to `POST /api/tracking/service` (event `positions.points`, HMAC-signed). Each point goes through the school app's existing `PositionIngestor`, so F1–F11 are unchanged. The direct Traccar path keeps working; the service is used only when `TRACKING_SERVICE_URL` and `TRACKING_SERVICE_API_KEY` are set.
- Devices are registered with the service when it's configured. The client upsert sends only name and timezone, so a school's update speed and export rules are never overwritten (T7).
- None of Antigravity's breakages exist on this branch (T1–T6, T9–T11): nothing was deleted.
- New: `TrackingServiceWebhookTest` (8 tests) and `TrackingServiceRegistrationTest` (6 tests).
- The tracking tests now build school URLs from the domain setting, so they pass with a local `.env` domain too.
- Result: 49/50 tracking tests pass. The one failure is local only: the copied front-end build predates `resources/css/phone.css` (added 21 Dec), and there's no `node_modules` here to rebuild it.
- **Not fixed (outside tracking):** the full suite has about 110 failures on this Mac. Many tests hard-code `localhost` while others depend on the developer's `.env` domain. `main` has no CI workflow any more.

### tracking-service (`~/Sites/tracking-service`)

| # | Status |
|---|---|
| S1 | **Fixed.** Intake has its own route group and a 6000/min limiter keyed on the token. Test: 130 posts in a row. |
| S2 | **Partly.** The intake limit no longer depends on the caller's address. Still to verify on staging: what `request->ip()` is behind Laravel Cloud, before relying on `TRACCAR_ALLOWED_IPS` or API-key IP limits. |
| S3 | **Fixed.** Catch-up re-reads the last `TRACKING_CATCH_UP_WINDOW_MINUTES` (default 60) for each device. Test: an outage gap is recovered after live points resume. |
| S4 | **Fixed.** `unique_id` is unique only among active devices (partial index). Re-registering creates a new row; the old owner's history stays hidden. |
| S5 | **Fixed in code; set on deploy.** `TRACKING_EXPORTS_DISK` (set to the bucket disk on Laravel Cloud). |
| S6 | **Fixed.** Hourly runs create every missing finished period after 02:00 local, back to the last export (at most `TRACKING_EXPORTS_CATCH_UP_DAYS`). Hibernation must still be off for the service. |
| S7 | **Fixed.** With exports on, pruning never passes the end of the latest confirmed export. |
| S8 | Open (low). Live snapshot batches still use the cache list; point delivery doesn't. |
| S9 | **Fixed (decided 2026-12-24).** Only the app confirms, via `POST /v1/exports/{id}/confirm`; downloads never do. |
| S10 | **Fixed.** Separate `TRACCAR_ADMIN_GATE_TOKEN` on both sides. |
| S11 | **Fixed.** The test-URL problem: `APP_URL` pinned to localhost, and the login test no longer hard-codes a domain. |
| new | **`positions.points` delivery.** A database backlog (`positions.points_sent_at`), sent oldest first, at most 500 per webhook, grouped by client, with SKIP LOCKED. Sent only to endpoints that name the event. Sweep: `tracking:flush-points` every minute. |

### GPS kit (this repo)

- K1 **fixed:** forwards to `/ingest/traccar`; `setup.sh` checks that path and lists the service's settings.
- Adds `TRACCAR_ADMIN_GATE_TOKEN` to existing `.env` files.
- Not yet validated with `docker compose config`: Docker isn't installed on this Mac.

### Client Portal

Left as it was. Recommendation unchanged: leave it out of the first release.
