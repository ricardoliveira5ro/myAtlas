# Stage 3 — Deliver the first complete Atlas journey (detailed plan)

**Status:** In progress — M0 done (2026-12-17)
**Source:** [`ROADMAP.md`](../ROADMAP.md) §8 (Stage 3) and [`TECHNICAL_DESIGN.md`](../TECHNICAL_DESIGN.md) §§7–14
**Product concept:** [`IDEA.md`](../IDEA.md)
**Previous stages:** [`stage-1-foundation-plan.md`](stage-1-foundation-plan.md), [`stage-2-deployment-plan.md`](stage-2-deployment-plan.md)
**Scope note:** This plan does not predict dates. A task is done only when its acceptance check passes and the evidence is captured.

---

## 1. Purpose

Stage 3 builds the first part of the product. Before it, the services and web app are deployed but empty. When it is done, a person can:

1. Create an account with a handle and verify their email.
2. Search for Lisbon and select its canonical catalogue entry.
3. Record a visit from `2026-06-20` to `2026-06-28`, add a second visit, edit one, and delete one.
4. See Portugal coloured as visited on the full-screen flat map.
5. Share `/@handle`, where an anonymous visitor can browse world → country → city.

Only the Account service, the Atlas service and the web app gain features in Stage 3. Media and Social stay as they are.

This plan is written so that one developer or coding agent can work through it task by task. Every merge to `main` is deployed automatically by the rollout timers, so each task must leave production working (see §3).

---

## 2. Decisions locked

### 2.1 Decisions made for this stage (owner-confirmed)

| Topic | Decision | Consequence |
| --- | --- | --- |
| Public profile composition | **The web server looks up the handle through Account, then calls Atlas by account ID.** Next.js calls `GET /api/v1/identity/public/profiles/{handle}` to get the `accountId` and availability, then calls Atlas public routes keyed by `accountId`. | Stage 3 has **no service-to-service calls for reads**. Atlas never stores handles. This **changes TECHNICAL_DESIGN §7.4 / §9.3**: Atlas public routes become `/api/v1/atlas/public/accounts/{accountId}/…` instead of `/public/profiles/{handle}/…`. Record it in ADR-0008 and update the technical design. |
| Access-token verification | **Asymmetric signing with a JWKS endpoint.** Account signs access JWTs with a private key (ES256 recommended; RS256 acceptable). It publishes the public keys at `GET /api/v1/identity/.well-known/jwks.json`. Atlas, Media and Social verify tokens locally from that JWKS. | Only Account can mint tokens. Keys can be rotated by publishing two `kid`s at once. Record in ADR-0009. |
| Place catalogue | **A city is a municipality with a real border, from OpenStreetMap** (dated Geofabrik extracts). **Portugal first**; every other country is audited and added to the ADR-0010 level table before import. One pipeline produces the catalogue CSV and the city-border map tiles with the same IDs. | GeoNames was audited and rejected: points only, and no clean rule separated towns from neighbourhoods. See ADR-0010 and `data/place-import/AUDIT.md`. |
| Public access during the stage | **Registration stays closed until the usable-slice checks pass.** A registration gate (`closed` / `allowlist` / `open`) is set by configuration. | You can merge to `main` at any time. Production allows only allowlisted emails until M10 opens it. |

### 2.2 Defaults chosen by this plan (change any before starting the work)

These fill in items that TECHNICAL_DESIGN §4 leaves open. Each is a safe, reversible default.

| Topic | Default | Why |
| --- | --- | --- |
| Handle rules | 3–30 characters, `[a-z0-9]` plus single hyphens, no leading or trailing hyphen, case-insensitive. A reserved list is kept in code (see M1.2). | Matches TECHNICAL_DESIGN §7.4. |
| Handle rename | **Not offered in Stage 3.** Create the `handle_history` table now so that renames and redirects can be added later without a migration problem. | Avoids building a policy that hasn't been decided. |
| Who can sign in | Only `ACTIVE` (verified) accounts get a session. Unverified sign-in returns a generic "check your email" problem response. | Every issued JWT then belongs to a verified account, so resource services need no separate `verified` claim. |
| Password policy | 15–128 characters, no composition rules, rejected if it appears in a bundled list of common passwords (top 100k). Hashed with Argon2id (19 MiB, t=2, p=1); benchmark on the E2.1.Micro. | TECHNICAL_DESIGN §11. |
| "Future visit" check | A visit is rejected if `endDate` is later than **today in UTC+14** (the earliest time zone on Earth). | A visit that ended today, anywhere in the world, is never rejected. |
| Rate limiting | An in-memory token bucket per instance (Bucket4j or similar) on register, sign-in, resend verification, password reset and place search, keyed by IP and, where relevant, by normalized email. | Free, and there is only one instance per service. |
| Shared security code | One small Maven module, `services/platform-security` (JWT resource-server config, CSRF double-submit check, problem-JSON 401/403 handlers). Atlas, Media and Social depend on it. | Avoids copying security code three times. It shares **no persistence**, so ADR-0004 still holds. |
| CSRF across services | Double-submit cookie. Account issues a readable `__Host-XSRF-TOKEN` cookie (`GET /auth/csrf`). Every service checks that the `X-XSRF-TOKEN` header equals the cookie value and that `Origin` is the app origin. | Works without state across services on the same origin. |
| Search technology | PostgreSQL `pg_trgm` + `unaccent` over normalized names and aliases. Ranking: exact match, then prefix match, then trigram similarity, then population (OSM `population` tag, when present). | No new infrastructure. Adds a nullable `population` column (not in TECHNICAL_DESIGN §8.2). |
| Country boundaries | Natural Earth 1:110m admin-0 GeoJSON in `apps/web/public/map-data/`. Join on **`ADM0_A3`** (Natural Earth's own codes), not `ISO_A3`: some countries (France, Norway) have `-99` in `ISO_A3`. Atlas maps ISO alpha-3 to the asset's code in one tested table. | Known Natural Earth quirk. |
| Tiles | OpenFreeMap style URL from an environment variable, attribution always visible. | TECHNICAL_DESIGN §13 (D-021). |
| Internal routes | Service-to-service endpoints live under `/internal/**`. Caddy never routes them (they fall to the web catch-all and return 404). They are called only over the private network. | Keeps internal APIs off the public surface. |
| Indexing | Public profiles return `noindex` until M10. `robots.txt` disallows everything except `/@*` once the app is open. | Nothing half-finished gets indexed. |

---

## 3. Sequencing approach

**Chosen: build the shared dependencies first, then complete one vertical slice.**

Identity and the catalogue are what everything else depends on. Once both exist, visits, map and public pages connect them. Each milestone should be safe to ship as soon as it merges:

- Backend endpoints may ship before the UI that uses them.
- New web routes that are not ready sit behind `NEXT_PUBLIC_FEATURE_ATLAS=false` (or are not linked) in production.
- Registration is controlled by the gate (§2.1), so production can hold real code without real users.

Approaches not chosen:

- **UI first with mock data.** Fast feedback, but the riskiest parts (auth, catalogue quality) are left until last.
- **Finish each service one at a time.** ROADMAP §15 says not to build services in isolation before the journey works.

### Dependency graph

```mermaid
flowchart TD
  M0[M0 Decisions, ADRs, catalogue audit] --> M1[M1 Account service]
  M0 --> M3[M3 Atlas catalogue and search]
  M1 --> M2[M2 Shared resource-server security]
  M2 --> M4[M4 Visits and visited countries]
  M3 --> M4
  M1 --> M5[M5 Web foundation and auth screens]
  M5 --> M6[M6 Map]
  M3 --> M6
  M4 --> M7[M7 Owner visit flows]
  M6 --> M7
  M4 --> M8[M8 Public profile pages]
  M6 --> M8
  M1 --> M9[M9 Production wiring]
  M3 --> M9
  M7 --> M10[M10 Exit verification and opening]
  M8 --> M10
  M9 --> M10
```

M1 and M3 can run in parallel. So can M5 and M3/M4.

---

## 4. Milestones and tasks

Each task lists a **Deliverable** and an **Acceptance** check.

### M0 — Decisions, ADRs, and catalogue audit

- **M0.1 — ADR-0008: Public profile composition.** ✅ Done.
  - Deliverable: `docs/adr/ADR-0008-public-profile-composition.md`. Covers: Next.js looks up the handle through Account, Atlas public routes are keyed by `accountId`, and Atlas has no knowledge of handles. Also records that hiding deleted profiles is enforced by Account's availability response. Raw Atlas reads by `accountId` may still return data until the Atlas cleanup job finishes (accepted, because all content was public). Update TECHNICAL_DESIGN §7.4, §9.1 and §9.3 to match.
  - Acceptance: the ADR is merged, and the technical design has no remaining `atlas/public/profiles/{handle}` routes.
- **M0.2 — ADR-0009: Access-token signing and verification.** ✅ Done.
  - Deliverable: algorithm (ES256), claims (`iss`, `aud`, `sub`, `iat`, `exp`, `jti`, `kid` header), access-token lifetime (10 min), refresh-token lifetime (30 days, rotating, family revoked on reuse). Also: where the private key lives (mounted secret file, never in the image or Git), JWKS URL and caching, and the rotation procedure (publish new `kid` → switch signing → remove old `kid` after 15 min).
  - Acceptance: the ADR is merged. The rotation steps are copied into the runbook in M9.
- **M0.3 — ADR-0010: Catalogue source and mapping rules.** ✅ Done.
  - Deliverable: [`ADR-0010`](../adr/ADR-0010-place-catalogue-source.md). Source: OpenStreetMap administrative boundaries from dated Geofabrik extracts (ODbL). A city is the boundary at the country's city level (per-country table), inside the country. Place UUID = UUIDv5 of the OSM relation ID. One pipeline writes `places.csv` and `cities.pmtiles`. The `CITY`/`MUNICIPALITY` split is dropped.
  - Acceptance: the ADR is accepted for Portugal.
- **M0.4 — Catalogue audit.** ✅ Done for Portugal.
  - Deliverable: [`data/place-import/audit/audit_boundaries.py`](../../data/place-import/audit/audit_boundaries.py) and [`data/place-import/AUDIT.md`](../../data/place-import/AUDIT.md). Cases covered: Lisbon, Setúbal, Sintra, Porto vs Vila Nova de Gaia, Albufeira, the Azores and Madeira, duplicate names (Calheta, Lagoa), and villages and neighbourhoods resolving to one city (Campanhã → Porto, Belém → Lisbon).
  - Result: Portugal's city level is `admin_level` 7, with exactly 308 cities; region = level 6, else level 4.
  - Every further country (Spain, France, UK, US, Japan, …) repeats this audit and adds a row to the ADR-0010 table before it is imported. Known cases to check then: Paris (arrondissements), London (boroughs), US places without municipal government, Japanese `-shi`/`-machi`.

### M1 — Account service

Schema and endpoints follow TECHNICAL_DESIGN §8.1 / §9.2 unless a line here says otherwise.

- **M1.1 — Schema.**
  - Deliverable: `V2__accounts.sql` with `accounts`, `account_tokens`, `refresh_sessions`, `handle_history` (empty for now) and `deletion_jobs`. Add a `citext` or normalized-column unique index for email and handle. Drop the Stage 1 marker table in a later migration only if wanted; never edit V1.
  - Acceptance: Flyway applies cleanly in Testcontainers; Hibernate `validate` passes.
- **M1.2 — Handle and email validation.**
  - Deliverable: normalizers, validators and a reserved-handle list (`admin`, `api`, `app`, `atlas`, `auth`, `help`, `internal`, `login`, `logout`, `me`, `media`, `profile`, `settings`, `signin`, `signup`, `social`, `static`, `support`, `verify`, `www`, plus every top-level web route).
  - Acceptance: unit tests cover edge cases (case, hyphens, length, reserved words, Unicode look-alikes rejected).
- **M1.3 — Registration gate and registration.**
  - Deliverable: `ACCOUNT_REGISTRATION_MODE` (`closed` | `allowlist` | `open`) and `ACCOUNT_REGISTRATION_ALLOWLIST` (comma-separated normalized emails). `POST /accounts` creates a `PENDING_VERIFICATION` account. It always returns the same generic `202`, whether the email exists, is blocked by the gate, or succeeds. A handle conflict **is** reported, because handles are public anyway.
  - Acceptance: tests for each mode; response timing and body are identical whether the email exists or not.
- **M1.4 — Email verification.**
  - Deliverable: 32-byte random token, only its SHA-256 hash stored, 24 h expiry, link `https://{APP_DOMAIN}/verify#token=…`. `EmailSender` port with a Resend adapter (prod) and an SMTP/Mailpit adapter (local), as in ADR-0006. Plain-text plus simple HTML template. Endpoints for resend (rate-limited, earlier tokens invalidated) and consume.
  - Acceptance: an integration test catches the email in Mailpit (or a fake sender), consumes it once, and a second consume fails. Logs never contain the token or the full URL.
- **M1.5 — Signing keys and JWKS.**
  - Deliverable: load the private key from `ACCOUNT_JWT_PRIVATE_KEY_FILE` (PEM). Expose `GET /api/v1/identity/.well-known/jwks.json` with `Cache-Control: public, max-age=300`. Local dev generates a key on startup when none is configured (dev profile only).
  - Acceptance: the JWKS validates a token issued by the service. The prod profile fails to start without a key file.
- **M1.6 — Sessions: sign-in, refresh, sign-out.**
  - Deliverable: Argon2id verification, `ACTIVE` only. Sets `__Host-access` (10 min) and `__Host-refresh` (30 days, `Path=/`; scope it to `/api/v1/identity/auth` instead if `__Host-` path rules allow it in your browser matrix, otherwise keep `/`). Refresh rotation with reuse detection that revokes the whole family. Sign-out revokes the session and clears both cookies. In local HTTP dev, use non-`__Host-` names through a profile setting.
  - Acceptance: tests cover rotation, reuse detection (the old token revokes the family), expiry, and a disabled account.
- **M1.7 — CSRF endpoint and Origin check.**
  - Deliverable: `GET /auth/csrf` sets the readable `__Host-XSRF-TOKEN` cookie. All mutating Account routes require the header and a matching `Origin`.
  - Acceptance: a mutation without the header returns 403 problem-JSON; with it, the mutation succeeds.
- **M1.8 — `GET /me` and public profile summary.**
  - Deliverable: `/me` returns `accountId`, `handle` and `status` (email only on a separate settings endpoint, if one is added). `GET /public/profiles/{handle}` returns `{ accountId, handle, available }`. It answers 404 for unknown, pending, deletion-pending and deleted accounts.
  - Acceptance: a pending account is not publicly visible; an active one is.
- **M1.9 — Password reset.**
  - Deliverable: request (generic response, rate-limited) and consume (30 min token, revokes all sessions).
  - Acceptance: an integration test covers the full reset and confirms that an old refresh token fails afterwards.
- **M1.10 — Account deletion initiation.**
  - Deliverable: `DELETE /me` with password re-entry. Sets `DELETION_PENDING`, revokes sessions, makes the public profile return 404 immediately, and creates a `deletion_jobs` row for `atlas`. A scheduled worker calls Atlas `DELETE /internal/accounts/{id}` (M4.6), authenticated with a short-lived service JWT (`aud=atlas-internal`) signed by the same key. It retries with backoff. When every job is done, the worker removes the credentials and the email (keeping a tombstone with the normalized handle so it is never reused).
  - Acceptance: an integration test with a stubbed Atlas shows that the profile disappears at once, and that cleanup retries until it succeeds.
- **M1.11 — Rate limits.**
  - Deliverable: buckets on register, sign-in (per IP and per email), resend, reset request.
  - Acceptance: the limit is exceeded in a test → `429` problem-JSON with `Retry-After`.

### M2 — Shared resource-server security

- **M2.1 — `platform-security` module.**
  - Deliverable: a Maven module with Spring Security config. It verifies the JWT from the `__Host-access` cookie (or a `Bearer` header for tests) against the JWKS URI from config and checks `iss`/`aud`/`exp`. It also performs the CSRF double-submit and Origin check on unsafe methods, handles 401/403 with problem-JSON, adds an `@CurrentAccount UUID` argument resolver and leaves `/internal/**` for service JWTs with their own audience.
  - Acceptance: wired into Atlas with a protected test endpoint. Tests cover a missing token, an expired token, a wrong audience, a wrong key, a missing CSRF header and a valid request.
- **M2.2 — Wire Media and Social too.**
  - Deliverable: dependency added; no endpoints yet.
  - Acceptance: both services still start and pass their health checks.

### M3 — Atlas catalogue and search

- **M3.1 — Extensions.**
  - Deliverable: add `pg_trgm` and `unaccent` to the PostGIS provisioning (`infra/compose/postgres-init` and the local equivalent), plus a fail-early check in a new migration, as with PostGIS in V1.
  - Acceptance: local and Testcontainers DBs have both extensions; the migration fails clearly without them. (For production, see M9.2.)
- **M3.2 — Catalogue schema.**
  - Deliverable: `countries` (with `boundary` nullable for now), `places` (+ `population NULL`, `name_normalized`; no `place_type`, per ADR-0010), `place_aliases`, `catalog_imports`, per TECHNICAL_DESIGN §8.2. GIN trigram indexes on the normalized names and aliases.
  - Acceptance: migration applies; `validate` passes.
- **M3.3a — Catalogue pipeline.**
  - Deliverable: a script in `data/place-import/` that takes a dated Geofabrik extract and the ADR-0010 level table and writes, from one run, `places.csv` (UUID, OSM relation ID, Wikidata ID, display name, aliases, country iso2/iso3, region, point on surface, population) and `cities.pmtiles` (city borders carrying the same UUID and name). It also writes a small `countries.csv` (iso2, iso3, English name) for the countries in the run.
  - Acceptance: running it twice on the same extract gives byte-identical CSVs and the same UUIDs; for Portugal it produces 308 cities, and the tile file and CSV contain the same IDs.
- **M3.3 — Import command.**
  - Deliverable: a Spring Boot command in the Atlas service, started with `--spring.profiles.active=import` and `ATLAS_IMPORT_DIR`. It reads `places.csv` and `countries.csv` from M3.3a and upserts by `(source_name, source_id)`, keeping the pipeline's UUID. It retires records that have disappeared instead of deleting them, and writes a `catalog_imports` row with the source release and counts. The import never runs automatically.
  - Acceptance: running it twice gives the same row counts and the same UUIDs. A source record removed between runs is marked `active=false`.
- **M3.4 — Search endpoint.**
  - Deliverable: `GET /api/v1/atlas/places/search?q=&country=&limit=` (anonymous, rate-limited, `q` at least 2 characters, limit up to 20). Ranking as set in §2.2. Each result: `id`, `name`, `regionName`, `countryIso2`, `countryName`, `lat`, `lon`. Cursor pagination is not needed while the limit is capped at 20; say so in the OpenAPI description.
  - Acceptance: a test that runs the M0.4 audit queries as assertions. "Lisbon" returns Lisbon, Portugal first. Accents and case are ignored.
- **M3.5 — Place details.**
  - Deliverable: `GET /api/v1/atlas/places/{placeId}`.
  - Acceptance: 404 problem-JSON for an unknown ID; inactive places are still readable (old visits can reference them).

### M4 — Visits and visited countries

- **M4.1 — Schema.**
  - Deliverable: `place_visits` per TECHNICAL_DESIGN §8.2, plus `idempotency_keys(account_id, key, request_hash, response_status, response_body, created_at)` with a 24 h cleanup job.
  - Acceptance: the check constraint `end_date >= start_date` exists, and so does the index.
- **M4.2 — Owner visit endpoints.**
  - Deliverable: `GET/POST /me/places/{placeId}/visits`, `PATCH/DELETE /me/visits/{visitId}`, and also `GET /me/atlas` (the owner's visited countries and places, for the editing UI). Owner from `@CurrentAccount` only. POST requires `Idempotency-Key`. Validation: date order, future limit (UTC+14), place exists and is active (for creation).
  - Acceptance: tests cover another user's visit (404, not 403, so its existence isn't revealed), a replay with the same key and body (same response), a replay with the same key and a different body (422), and every date-validation case.
- **M4.3 — Derived visited state.**
  - Deliverable: a query that returns distinct country codes (iso2 + iso3 + Natural Earth `ADM0_A3`) and visited places with visit counts and first/last dates. Nothing is stored as a flag.
  - Acceptance: the roadmap rule as a test. Two PT places visited → remove one → PT still visited; remove the last → PT disappears.
- **M4.4 — Public read endpoints (keyed by account ID, ADR-0008).**
  - Deliverable:
    - `GET /api/v1/atlas/public/accounts/{accountId}/atlas`: visited countries and a summary of visited places.
    - `GET …/countries/{iso2}`: country, visited places and their visits.
    - `GET …/places/{placeId}`: place and its visits (memories arrive in Stage 4).
  - Short `Cache-Control: public, max-age=60`. An empty atlas returns 200 with empty lists, because Atlas cannot know whether the account exists.
  - Acceptance: an anonymous request works, and the responses contain no internal fields.
- **M4.5 — OpenAPI and types.**
  - Deliverable: `make contracts`, with regenerated `contracts/openapi/atlas.yaml`, `account.yaml` and the web types reviewed.
  - Acceptance: CI contract lint passes.
- **M4.6 — Internal account cleanup.**
  - Deliverable: `DELETE /internal/accounts/{accountId}`, which needs a service JWT with `aud=atlas-internal`. It deletes all visits (and idempotency rows) for the account and is idempotent.
  - Acceptance: the call is rejected with a user access token; a second call succeeds without changing anything.

### M5 — Web foundation and auth screens

- **M5.1 — App shell and design basics.**
  - Deliverable: layout, header with sign-in state, a small set of design tokens in Tailwind (colours for unvisited, visited, selected and focus that work for colour-blind users), focus styles, skip link, and empty, error and loading components.
  - Acceptance: keyboard-only navigation works across the shell; Lighthouse accessibility ≥ 90 on the shell.
- **M5.2 — `/@handle` routing.**
  - Deliverable: `next.config.ts` rewrites `/@:handle` and `/@:handle/:path*` to `/profile/:handle/:path*`. A folder named `@…` in the App Router would be read as a parallel-route slot, so a rewrite is needed. The existing `app/profile/[handle]` stub becomes the target. Direct `/profile/...` requests redirect to `/@...`.
  - Acceptance: `/@lisboeta` renders the stub, and the canonical URL shows `/@`.
- **M5.3 — API client wrapper.**
  - Deliverable: a typed fetch wrapper built on the generated types. In the browser: same-origin `/api/v1/...`, CSRF header added from the cookie, a call to `/auth/csrf` on first mutation, one automatic `refresh` and retry on 401, and problem-JSON mapped into form errors. On the server: base URLs from `ACCOUNT_INTERNAL_URL` / `ATLAS_INTERNAL_URL`, and incoming cookies forwarded only for owner pages.
  - Acceptance: unit tests for the 401 → refresh → retry path and for a failed refresh (→ signed-out state).
- **M5.4 — Auth screens.**
  - Deliverable: `/signup`, `/verify` (reads the token from the URL fragment and posts it), `/signin`, `/forgot-password`, `/reset-password` (fragment token), `/settings` (sign-out, delete account with password confirmation and a plain explanation of what deletion means). Server validation errors are shown, and the user's input is kept.
  - Acceptance: the full sign-up → Mailpit → verify → sign-in journey works by hand on a local `make dev` stack.

### M6 — Map

- **M6.1 — Map data asset.**
  - Deliverable: Natural Earth 110m admin-0 GeoJSON, reduced to the `ADM0_A3`, `ISO_A2_EH` and `NAME_EN` properties, at `apps/web/public/map-data/countries-110m.geojson`. Version, source and licence go in a `README` beside it.
  - Acceptance: the file is under roughly 1 MB gzipped, and a test checks that every country in the test-country list has a feature.
- **M6.2 — Map component.**
  - Deliverable: a client-only MapLibre component (`dynamic(..., { ssr: false })`) that uses the OpenFreeMap style from `NEXT_PUBLIC_MAP_STYLE_URL`, a GeoJSON country layer with `promoteId: ADM0_A3`, and `feature-state` for `visited`, `hover`, `selected`. Visited countries also get a pattern or outline, so colour isn't the only signal. Clicking a country selects it. Attribution for OpenFreeMap, OpenStreetMap ("© OpenStreetMap contributors", ODbL) and Natural Earth is always shown.
  - Acceptance: visited codes passed in as props colour the right countries. France and Norway show correctly (the `-99` problem).
- **M6.3 — Fallbacks.**
  - Deliverable: WebGL detection. Without WebGL, or if the tiles fail, show the accessible country list on its own with a notice. The list view (countries → places) is always available as a toggle next to the map.
  - Acceptance: with WebGL turned off in the browser, the list appears and remains fully usable.
- **M6.4 — Country view with city borders.**
  - Deliverable: selecting a country zooms the map to it and shows its cities from `cities.pmtiles` (M3.3a), served as a static file. Each city is drawn with its real border and name; visited cities are coloured by ID, with an outline or pattern as well as colour. Clicking a city opens its page.
  - Acceptance: Portugal shows 308 city shapes; Lisbon and Setúbal are separate, and a visited Setúbal is the only Setúbal shape highlighted.

### M7 — Owner visit flows

- **M7.1 — My Atlas page.**
  - Deliverable: `/me/atlas` (signed-in only): map plus list, an "Add a visit" action, and an empty state for a new account.
  - Acceptance: a signed-out user is redirected to `/signin?next=…`.
- **M7.2 — Place search and selection.**
  - Deliverable: a combobox with debounced search (≥ 2 characters, 250 ms) built on the ARIA combobox pattern. Each result shows the name, admin context and country. There is no free-text submission: a place must be chosen.
  - Acceptance: "Lisbon" → choose → the place summary shows "Lisbon · Lisbon · Portugal". Screen reader announcement works for the result count.
- **M7.3 — Add, edit, and delete visits.**
  - Deliverable: a date-range form (native date inputs, inclusive, future dates blocked by the client and rejected by the server), with an `Idempotency-Key` created once per form submission. Visit list per place with edit and delete (delete asks for confirmation). The map and list update after each change.
  - Acceptance: the whole roadmap "usable slice" script (§5) passes by hand on a phone-width viewport.

### M8 — Public profile pages

- **M8.1 — Profile world page.**
  - Deliverable: `/@handle`, rendered on the server. It looks up the handle with Account (404 page when unavailable), then fetches the Atlas data. The map and visited-country list are in the server-rendered HTML. It has a `<title>`, description, canonical URL, Open Graph tags without an image (images come in Stage 6), and `noindex` until M10.
  - Acceptance: with JavaScript disabled, the page still shows the handle and the visited countries and places as HTML.
- **M8.2 — Country and place pages.**
  - Deliverable: `/@handle/countries/{iso2}` and `/@handle/places/{placeId}`, with breadcrumbs world → country → city, visit date ranges, and empty states.
  - Acceptance: an anonymous visitor can navigate world → Portugal → Lisbon and back with links only.
- **M8.3 — Caching.**
  - Deliverable: profile fetches use `revalidate: 60`. Owner pages are never cached.
  - Acceptance: after a visit is added, the public page shows it within about 60 s, and the owner view shows it immediately.

### M9 — Production wiring

- **M9.1 — Secrets and config.**
  - Deliverable: JWT private key generated on the instance 1 host, mounted read-only into `account`, and documented in the runbook. New environment variables in `.env.production.example` and both compose files: `ACCOUNT_JWT_PRIVATE_KEY_FILE`, `ACCOUNT_REGISTRATION_MODE=allowlist`, `ACCOUNT_REGISTRATION_ALLOWLIST`, `APP_BASE_URL`, `ATLAS_JWT_JWKS_URI`, `ATLAS_INTERNAL_URL` (for web), `NEXT_PUBLIC_MAP_STYLE_URL`, and the JWKS URI for media and social.
  - **JWKS reachability:** Account isn't published on the private network today, so services on instance 2 fetch the JWKS through the public origin (`https://{APP_DOMAIN}/api/v1/identity/.well-known/jwks.json`) via Caddy. Public keys aren't secret, so this is safe. The Account → Atlas cleanup call goes to `${INSTANCE2_PRIVATE_IP}:8082/internal/...`.
  - Acceptance: both hosts roll out with the new configuration, and every service's health check stays green.
- **M9.2 — Database extensions on the existing volume.**
  - Deliverable: init scripts only run on a fresh volume, so write a runbook step that runs `CREATE EXTENSION IF NOT EXISTS pg_trgm; CREATE EXTENSION IF NOT EXISTS unaccent;` in `atlas_db` as the admin role **before** the M3.1 migration is deployed.
  - Acceptance: the extensions exist in production, and the M3.1 migration applies.
- **M9.3 — Production catalogue import.**
  - Deliverable: a runbook procedure to run the M3.3a pipeline locally, copy `places.csv`/`countries.csv` to instance 2 and run the Atlas import profile as a one-off container (`docker compose run --rm atlas …`), and publish `cities.pmtiles` from the same run with the web app. Check memory use on the 1 GB host first; if needed, import locally and restore that table set with `pg_dump`.
  - Acceptance: the `catalog_imports` row in production shows the expected counts, and search works on the live site.
- **M9.4 — Runbook and observability updates.**
  - Deliverable: runbook sections for key rotation, the registration gate, catalogue import, and the deletion job backlog. Add metrics or log lines for sign-in failures, email send failures and failed deletion jobs.
  - Acceptance: each new procedure has been rehearsed once.

### M10 — Exit verification and opening

- **M10.1 — Slice script in production** (§5), carried out with an allowlisted account, with screenshots or notes kept under `docs/operations/stage-3-verification.md` (same format as Stage 2).
- **M10.2 — Security checks:** cookies have the `__Host-`, `Secure`, `HttpOnly` and `SameSite` flags as specified; a cross-origin POST is rejected; another user's visit can't be changed; public responses don't leak email; logs contain no tokens.
- **M10.3 — Mobile and fallback:** run the journey on a real phone (iOS Safari and Android Chrome) and check the WebGL fallback.
- **M10.4 — Open up:** set `ACCOUNT_REGISTRATION_MODE=open` (or keep allowlist if you want a soft launch), remove `noindex` from profiles that have at least one visit, add `robots.txt` and a basic `sitemap.xml` of open profiles.
- Acceptance: every item in §5 is checked, with evidence.

---

## 5. Exit checks (from ROADMAP §8)

- [ ] A verified user can add Lisbon with exact start and end dates, add another Lisbon visit, edit a date range, and remove a visit.
- [ ] Portugal is visited while at least one Portuguese place has a visit, and becomes unvisited only after the last Portuguese visit is removed.
- [ ] Anonymous visitors can view `/@handle` and navigate world → country → city without an account.
- [ ] Places can't be created as free text; search results show enough context to tell same-named places apart.
- [ ] Ownership, validation, CSRF, error messages and indexing rules work end to end in production.
- [ ] Account deletion hides the profile immediately and removes Atlas data through the retried job.
- [ ] The map has a working list alternative and a no-WebGL fallback.

---

## 6. Out of scope for Stage 3

- Memories (Stage 4), media (Stage 5), social connections (Stage 7), statistics (Stage 8).
- Handle renames, social preview images, a full sitemap, abuse reporting (Stage 6).
- Catalogue countries beyond Portugal. Each is added after its own audit and ADR-0010 table row.
- Map polish beyond what's needed for clarity and accessibility.
- Email change, two-factor authentication, OAuth sign-in (D-010).

---

## 7. Risks and what to do if they hit

| Risk | Signal | Response |
| --- | --- | --- |
| OSM boundaries don't match "city" cleanly in a new country | Its audit cases fail (for example London boroughs) | Pick a different level for that country, or leave it out until it can be handled; record it in the ADR-0010 table. Don't hand-edit records. |
| Argon2id is too slow on the E2.1.Micro | Sign-in p95 > 1 s in the M1.6 benchmark | Lower memory cost within OWASP's alternative parameter sets and keep the rate limits; document the choice. |
| Import runs out of memory on instance 2 | OOM during M9.3 | Import locally and transfer the catalogue tables with `pg_dump`/`pg_restore` (the procedure goes in the runbook). |
| OpenFreeMap is unavailable | Tiles fail | The M6.3 fallback already covers this; the profile stays usable as a list. |
| Resend free quota or deliverability problems | Verification emails missing | The allowlist in production keeps volume small. Watch the email failure logs from M9.4; the runbook's email-outage section applies. |
| Cookie or CSRF problems across the two hosts | 403s in production that don't happen locally | The same origin through Caddy is required. Test with `make dev` behind a local Caddy before M9, not only against direct service ports. |

---

## 8. Follow-ups after this stage

- Update `AGENTS.md` to point to this plan and the new ADRs.
- Mark the TECHNICAL_DESIGN §4 open decisions settled here (catalogue source, token verification, profile composition) as decided.
- Revisit ROADMAP stages 4 and 6 using what you learned (ROADMAP §16).
