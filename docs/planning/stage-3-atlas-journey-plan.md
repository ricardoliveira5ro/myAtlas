# Stage 3 — Deliver the first complete Atlas journey (detailed plan)

**Status:** Ready for owner review
**Source:** [`ROADMAP.md`](../ROADMAP.md) §8 (Stage 3), [`TECHNICAL_DESIGN.md`](../TECHNICAL_DESIGN.md) §§7–18
**Product concept:** [`IDEA.md`](../IDEA.md)
**Engineering rules:** [`conventions.md`](../engineering/conventions.md), [`service-archetype.md`](../engineering/service-archetype.md)
**Scope note:** No dates. Work advances when each task's acceptance check passes. Stage 3 is the first product stage; it deliberately does **not** include memories, media, social, statistics, or full SEO.

> **For agentic workers:** Execute task-by-task with `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans`. Each task is independently reviewable. Do not start a task until its listed dependencies are complete. Run the task's acceptance checks and capture evidence before marking it done.

---

## 1. Outcome and definition of a usable slice

**Outcome (ROADMAP §8):** a verified person can create a public Atlas, record a real dated visit, and see that history on a map and an anonymous public profile.

**Usable slice (all must work end to end):**
1. Register with email, password, and handle; verify email through Resend (prod) or Mailpit (local).
2. Sign in, get a short-lived access session, and renew it.
3. Search the read-only catalogue, select Lisbon, and record `2026-06-20` → `2026-06-28`.
4. Add a second visit to Lisbon, edit a date range, and remove a visit.
5. Portugal is visited when at least one Portuguese place has a visit, and unvisited only after the last one is removed.
6. An anonymous visitor opens `/@handle`, sees the visited map, and navigates world → country → city.
7. A place cannot be created from user input; search shows enough context to disambiguate.
8. Ownership, verification, CSRF, validation, error format, and indexability work end to end.

---

## 2. Inputs and baseline

Already true in the repository:
- Four Spring Boot `4.1.2` services on Java 25, each with its own DB, Flyway baseline, request-ID filter, JSON logs, health probes, OpenAPI export, and Dockerfile.
- Local Compose: PostgreSQL 18 + PostGIS 3.6 on `127.0.0.1:55432`, Mailpit on SMTP `1025` / UI `8025`.
- Export/format/contract toolchain: `make contracts`, `scripts/generate-api-types.sh`, Redocly lint.
- Stage 2 deployment: Caddy routes `/api/v1/{identity,atlas,media,social}/*` to services; pull-based rollout; Resend delivery validated (ADR-0006).
- Web: Next.js 16 App Router shell, Tailwind 4, `/@:handle` → `/profile/:handle` rewrite.
- **No business tables exist.** Atlas/Account `V1__baseline.sql` are marker tables only.

Data/catalogue asset folders `data/natural-earth/` and `data/place-import/` are empty.

---

## 3. Decisions locked for Stage 3

| Topic | Decision | Rationale / note |
| --- | --- | --- |
| Product scope | World → Country → City/Municipality, dated visits, public profile. No memories/media/social/statistics. | ROADMAP §8. |
| Place source | GeoNames for places; Natural Earth 1:110m for country boundaries. Import a **small curated seed** (`PT,ES,FR,GB,US,BR,JP`), CITY features only; municipality coverage tracked as an open data-quality item. | §13; Stage 0 open item. Import is an admin script, idempotent by `(source_name, source_id)`. |
| Spatial storage | PostGIS `geometry(MultiPolygon,4326)` for country boundaries and `geography(Point,4326)` for place location. Import writes them with SQL; JPA reads scalar `latitude`/`longitude` only. No `hibernate-spatial` dependency in Stage 3. | Keeps JPA/`ddl-auto=validate` simple; spatial columns are populated by the importer. |
| Account auth | Email + password; Argon2id hashing; email verification required; session = short-lived access JWT + rotating opaque refresh token in `HttpOnly` cookies; CSRF double-submit cookie. | §11. |
| Access token | HS256 JWT, 10-minute TTL, claims `sub` (account UUID), `iss=myatlas-identity`, `aud=myatlas`, `iat`, `exp`, `jti`, `verified`, `handle`. Shared secret `AUTH_JWT_SECRET` on the private network. **Recorded as ADR-0008 (Stage 3 simplification; revisit RSA/JWKS before wider exposure).** | Services verify locally without a token-introspection call. |
| Refresh token | 32 random bytes, stored as SHA-256 hash, 30-day TTL, rotated each refresh, token family revoked on reuse. | §11. |
| Cookies | Prod: `__Host-at`, `__Host-rt`, `__Host-csrf` with `Secure`, `HttpOnly` (except csrf), `SameSite=Lax`, `Path=/`, no `Domain`. Local: `at`, `rt`, `csrf` with `Secure=false`. Cookie names/paths configured per profile. | `__Host-` requires HTTPS; local dev is HTTP. |
| CSRF | Double-submit cookie `csrf` (readable) + `X-CSRF-TOKEN` header on all state-changing routes in **both** Identity and Atlas. Disable Spring's XOR request handler for predictable double-submit. Validate `Origin` as defense in depth. | §11. |
| Cross-service reads | Atlas public endpoints are keyed by `handle`. Atlas resolves/validates the profile through an Identity **internal** endpoint (`X-Internal-Service-Token`, 60s TTL cache) so deleted/unverified profiles are hidden even if Atlas is called directly. | §7.1, §17.1. |
| Idempotency | `POST` visit and registration-related retryable create calls accept `Idempotency-Key`; Atlas stores request hash + stored response for 24h. | §9.1. |
| Public map codes | Atlas returns `visitedCountryCodes` as ISO **alpha-3** to join Natural Earth. Place/country APIs expose alpha-2 plus alpha-3 where relevant. | §13. |
| Rate limiting | Minimal in-memory fixed-window limiter for register/login/resend/reset and place search. Documented single-instance limitation. | §17. |
| Account deletion | Stage 3 implements **initiation**: mark `DELETION_PENDING`, hide public profile immediately, revoke sessions, create `deletion_jobs`, and purge Atlas content via internal call (best effort + retry). Media/Social purge is a later stage. | ROADMAP §8 step 3 says "initiation". |
| Web data access | Browser calls same-origin `/api/v1/*`. Dev: Next `rewrites` proxy to service ports. Prod: Caddy routes `/api/v1/*` directly. Server components call service origins via `IDENTITY_INTERNAL_URL` / `ATLAS_INTERNAL_URL`. | §15.2. |
| No new services/infra | No broker, Kubernetes, paid search, or media work. | ROADMAP §15. |

### Open items to resolve at execution (safe defaults given)

| Item | Safe default for Stage 3 |
| --- | --- |
| Municipality vs CITY classification | Import `PPLC`/`PPLA`/`PPLA2` populated places as `CITY`; do not import `MUNICIPALITY` yet. Document the gap. |
| Password breach blocklist | Enforce length + Argon2id first; local blocklist deferred. |
| Search ranking | Prefix/substring on `lower(name_en)` + alias match; trigram ranking deferred. |
| Handle rename | Not exposed in Stage 3; `handle_history` table prepared. |
| Map tile provider | OpenFreeMap configured via env; attribution visible. |
| Email template copy | Simple English text; links use `APP_BASE_URL/verify#token=…`. |

---

## 4. Sequencing and dependency graph

```mermaid
flowchart TD
  M0[M0 Decisions, ADRs, shared Problem Details] --> M1[M1 Atlas catalogue schema and import]
  M0 --> M3[M3 Identity accounts and auth]
  M1 --> M2[M2 Atlas public place API]
  M3 --> M4[M4 Cross-service JWT and internal status]
  M2 --> M5[M5 Visits and country derivation]
  M4 --> M5
  M3 --> M6[M6 Web app]
  M5 --> M6
  M6 --> M8[M8 Exit-check verification]
  M2 --> M7[M7 Contracts, CI, observability]
  M4 --> M7
  M5 --> M7
  M7 --> M8
```

Recommended order: **M0 → M1 → M2 → M3 → M4 → M5 → M6 → M7 → M8.** (M1/M2 and M3 can overlap if two workers are available; M4 depends on M3; M5 depends on M2+M4.)

---

## 5. Artifact and file map

```text
services/atlas/src/main/java/com/myatlas/services/atlas/
  config/            # Security (JWT + CSRF), Problem Details handler, internal token filter
  placecatalog/api/  # PlaceSearchController, PlaceDetailsController, DTOs
  placecatalog/application/  # PlaceSearchService, PlaceQuery
  placecatalog/domain/       # PlaceType
  placecatalog/persistence/  # CountryEntity, PlaceEntity, PlaceAliasEntity, repositories
  visits/api/        # VisitController, DTOs
  visits/application/        # VisitService, VisitedCountryService, PublicAtlasService
  visits/domain/     # VisitDates, VisitNotAllowedException
  visits/persistence/# PlaceVisitEntity, IdempotencyKeyEntity, repositories
  profile/api/       # PublicProfileController
  profile/application/       # PublicProfileService
  internal/api/      # InternalAccountController (purge by accountId)
  identity/client/   # IdentityClient + HandleStatusCache
  security/          # AccountPrincipal, JwtAuthConverter

services/atlas/src/main/resources/db/migration/
  V2__catalogue.sql
  V3__visits_and_idempotency.sql

services/account/src/main/java/com/myatlas/services/account/
  config/            # Security (JWT + CSRF), Problem Details, rate limit
  accounts/api/      # RegistrationController, MeController, PublicProfileController
  accounts/application/      # RegistrationService, AccountDeletionService, HandleService
  accounts/domain/   # Handle, PasswordPolicy, AccountStatus
  accounts/persistence/      # AccountEntity, AccountTokenEntity, RefreshSessionEntity,
                             # HandleHistoryEntity, DeletionJobEntity, repositories
  auth/api/          # AuthController, EmailVerificationController, PasswordResetController, CsrfController
  auth/application/  # AuthService, SessionService, VerificationService, PasswordResetService
  auth/security/     # JwtIssuer, Argon2Config, AccountPrincipal
  email/             # EmailSender, SmtpEmailSender, ResendEmailSender, EmailLinkBuilder
  internal/api/      # InternalAccountController (status by handle, delete completion)

services/account/src/main/resources/db/migration/
  V2__accounts_and_sessions.sql

services/account/src/main/resources/application.yml     # mail + auth config
services/account/src/main/resources/application-local.yml
services/account/src/main/resources/application-prod.yml

data/natural-earth/ne_110m_admin_0_countries.geojson     # vendored asset + ATTRIBUTION.md
data/place-import/seed-countries.txt
data/place-import/import-countries.mjs
data/place-import/import-places.mjs
data/place-import/ATTRIBUTION.md

apps/web/src/
  app/(auth)/register/page.tsx
  app/(auth)/login/page.tsx
  app/(auth)/verify/page.tsx
  app/page.tsx                         # home / map
  app/profile/[handle]/page.tsx        # anonymous public profile
  app/profile/[handle]/country/[iso2]/page.tsx
  app/profile/[handle]/place/[placeId]/page.tsx
  app/me/page.tsx                      # owner editor (search + visits)
  app/me/visited/page.tsx              # owner map
  components/map/AtlasMap.tsx          # MapLibre client component
  components/map/CountryListFallback.tsx
  components/places/PlaceSearch.tsx
  components/visits/VisitForm.tsx
  components/auth/*                    # forms
  lib/api/client.ts                    # browser fetch (same-origin, CSRF header)
  lib/api/server.ts                    # server fetch (internal URLs)
  lib/session.ts                       # optional client session helpers
  public/map-data/countries-110m.geojson
  public/map-data/ATTRIBUTION.md
  next.config.ts                       # dev API rewrites

docs/adr/ADR-0008-stage-3-auth-token-model.md
docs/adr/ADR-0009-place-catalogue-source-and-scope.md
docs/adr/ADR-0010-map-and-catalogue-assets.md
docs/planning/stage-3-evidence.md      # exit-check evidence note (M8)
```

---

## 6. Milestones and tasks

Each task lists a **Deliverable** and an **Acceptance** check. Acceptance must be demonstrated with command output, a test, or a captured artifact before the task is marked done. Tests follow the existing JUnit 5 + Testcontainers (PostGIS) pattern in `services/*/src/test/java`.

### M0 — Decisions, ADRs, and shared error foundation

- **M0.1 — Adopt ADRs for Stage 3.**
  - Deliverable: `docs/adr/ADR-0008-stage-3-auth-token-model.md` (HS256 access JWT, refresh rotation, cookie/CSRF rules, RSA revisit), `ADR-0009-place-catalogue-source-and-scope.md` (GeoNames seed, CITY-only, municipality deferred), `ADR-0010-map-and-catalogue-assets.md` (Natural Earth asset, attribution, alpha-3 join).
  - Acceptance: each ADR states context, decision, consequences, status; links from the technical design decision log are added for D-020 (email) and place/map choices.

- **M0.2 — Shared RFC 9457 error handling (Atlas + Account).**
  - Files: `services/{atlas,account}/.../config/GlobalExceptionHandler.java`, `.../config/ApiErrorCode.java`, `.../config/DomainValidationException.java`.
  - Deliverable: one `@RestControllerAdvice` per service that renders `application/problem+json` with `type`, `title`, `status`, `detail`, `instance`, and stable uppercase `code`; maps Bean Validation failures to `422` (or `400` for malformed body), missing auth to `401`, forbidden to `403`, not found to `404`, conflict to `409`. `type` uses `https://myatlas.example/problems/<kebab-code>`.
  - Acceptance: tests assert the problem shape and code for a validation failure and an unknown route; no stack trace or SQL text leaks.

  ```java
  // Sketch of the shared shape (copy per service; no shared Java module).
  record ProblemDetailResponse(String type, String title, int status, String detail,
                               String instance, String code) {}
  ```

- **M0.3 — Configuration names for Stage 3.**
  - Deliverable: add to `.env.development`/`.env.example` (never secrets): `AUTH_JWT_SECRET`, `APP_BASE_URL`, `IDENTITY_INTERNAL_URL`, `ATLAS_INTERNAL_URL`, `INTERNAL_SERVICE_TOKEN`, `MAIL_HOST`, `MAIL_SMTP_PORT`, `RESEND_API_KEY` (placeholder), `EMAIL_FROM`, `NEXT_PUBLIC_MAP_STYLE_URL`. Add matching `local`/`prod` YAML keys; keep local-only defaults in `application-local.yml`.
  - Acceptance: services boot locally with the local profile; no secret is committed; docs list which service reads which variable.

- **M0.4 — Dependency additions (documented).**
  - Account `pom.xml`: `spring-boot-starter-mail`, `spring-boot-starter-oauth2-resource-server`, `org.bouncycastle:bcprov-jdk18on` (Argon2).
  - Atlas `pom.xml`: `spring-boot-starter-oauth2-resource-server`.
  - Acceptance: `./mvnw -B -ntp -DskipTests package` succeeds in both services; ADR-0002 note records the additions.

### M1 — Atlas catalogue schema and import (data spine)

- **M1.1 — Atlas `V2__catalogue.sql`.**
  - Deliverable: `countries`, `places`, `place_aliases`, `catalog_imports` with constraints/indexes. `latitude`/`longitude` scalar columns plus PostGIS `location`/`boundary` populated by the importer.
  - Acceptance: Flyway applies from empty DB under Testcontainers; `ddl-auto=validate` accepts the entities; `places` unique `(source_name, source_id)`; GiST indexes exist.

  ```sql
  CREATE TABLE countries (
      iso2 CHAR(2) PRIMARY KEY,
      iso3 CHAR(3) NOT NULL UNIQUE,
      name_en TEXT NOT NULL,
      active BOOLEAN NOT NULL DEFAULT TRUE,
      boundary geometry(MultiPolygon, 4326),
      source_name TEXT NOT NULL DEFAULT 'natural-earth-110m',
      source_version TEXT,
      updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
  );
  CREATE INDEX countries_boundary_gix ON countries USING GIST (boundary);

  CREATE TABLE places (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      source_name TEXT NOT NULL,
      source_id TEXT NOT NULL,
      place_type TEXT NOT NULL CHECK (place_type IN ('CITY','MUNICIPALITY')),
      name_en TEXT NOT NULL,
      country_iso2 CHAR(2) NOT NULL REFERENCES countries(iso2),
      country_iso3 CHAR(3) NOT NULL,
      admin1_name TEXT,
      admin2_name TEXT,
      latitude DOUBLE PRECISION NOT NULL,
      longitude DOUBLE PRECISION NOT NULL,
      location geography(Point, 4326) NOT NULL,
      active BOOLEAN NOT NULL DEFAULT TRUE,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (source_name, source_id)
  );
  CREATE INDEX places_location_gix ON places USING GIST (location);
  CREATE INDEX places_name_en_idx ON places (lower(name_en));
  CREATE INDEX places_country_idx ON places (country_iso2);

  CREATE TABLE place_aliases (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      place_id UUID NOT NULL REFERENCES places(id) ON DELETE CASCADE,
      alias_en TEXT NOT NULL,
      normalized_alias TEXT NOT NULL,
      UNIQUE (place_id, normalized_alias)
  );
  CREATE INDEX place_aliases_normalized_idx ON place_aliases (normalized_alias);

  CREATE TABLE catalog_imports (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      source_name TEXT NOT NULL,
      source_release TEXT,
      started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      completed_at TIMESTAMPTZ,
      status TEXT NOT NULL,
      records_added INT NOT NULL DEFAULT 0,
      records_updated INT NOT NULL DEFAULT 0,
      records_retired INT NOT NULL DEFAULT 0
  );
  ```

- **M1.2 — Catalogue persistence (read-only JPA).**
  - Files: `placecatalog/domain/PlaceType.java`, `placecatalog/persistence/{CountryEntity,PlaceEntity,PlaceAliasEntity,CountryRepository,PlaceRepository}.java`.
  - Deliverable: entities map scalar columns only (`iso2`, `iso3`, `name_en`, `place_type`, `country_iso2`, `country_iso3`, coordinates, admin names, `active`); spatial columns intentionally unmapped. Repositories expose a search query and a details fetch.
  - Acceptance: a repository test inserts rows via `JdbcTemplate` (including `location`) and reads them through JPA; `ddl-auto=validate` passes.

- **M1.3 — Natural Earth country import.**
  - Files: `data/natural-earth/ne_110m_admin_0_countries.geojson`, `data/natural-earth/ATTRIBUTION.md`, `data/place-import/import-countries.mjs`.
  - Deliverable: idempotent Node script (no npm deps) that parses the GeoJSON and upserts into `countries` via `psql` using `ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON(...),4326))`; handles `ISO_A3` with `ADM0_A3` fallback and skips rows without a usable ISO pair; records a `catalog_imports` row with source release.
  - Acceptance: running it twice leaves row counts stable; joining a known country (Portugal `PRT`) yields a non-null MultiPolygon; attribution file documents Natural Earth public-domain terms.

- **M1.4 — GeoNames place seed import.**
  - Files: `data/place-import/seed-countries.txt` (`PT`, `ES`, `FR`, `GB`, `US`, `BR`, `JP`), `data/place-import/import-places.mjs`, `data/place-import/ATTRIBUTION.md`.
  - Deliverable: idempotent Node script that reads GeoNames `allCountries.txt` (documented download + required columns), filters feature class `P` and codes `PPLC/PPLA/PPLA2`, resolves `country_iso2/iso3`, English name fallback, admin1/admin2 text, lat/long, inserts `places` and English aliases, and records a `catalog_imports` row. Unknown/missing ISO rows are skipped and counted.
  - Acceptance: Lisbon (`PPLC`/`PPLA`) imports with `country_iso2=PT`, correct coordinates, and `location` populated; rerun is idempotent; retired-source behavior documented (deactivate, not delete).

- **M1.5 — Catalogue import tests and seed fixture.**
  - Files: `services/atlas/src/test/resources/catalogue-fixture.sql`, `services/atlas/src/test/java/.../placecatalog/CataloguePersistenceTests.java`.
  - Deliverable: fixture with a few countries and places (Portugal/Lisbon, Spain/Madrid, Japan/Tokyo) and tests for unique source identity, alias lookup, and country join.
  - Acceptance: tests pass under Testcontainers; fixture is reusable by later M2/M5 tests.

### M2 — Atlas public place API

- **M2.1 — Place search endpoint.**
  - Files: `placecatalog/api/PlaceSearchController.java`, `PlaceSearchResponse.java`, `PlaceSummaryDto.java`, `placecatalog/application/PlaceSearchService.java`, `PlaceQuery.java`.
  - Deliverable: `GET /api/v1/atlas/places/search?q=&country=&cursor=&limit=` — `q` length 2–100; matches English name prefix/substring or alias; optional ISO2 country filter; default limit 24, max 100; deterministic order `(name_en, id)` with opaque cursor; response includes `id`, `name`, `type`, `country {code(alpha2), code3, name}`, `administrativeContext`, `latitude`, `longitude`, `nextCursor`. Never creates places.
  - Acceptance: tests cover min-length `400/422`, result cap, country filter, alias match, and two same-name places disambiguated by admin context/country.

- **M2.2 — Place details endpoint.**
  - Files: `placecatalog/api/PlaceDetailsController.java`, `PlaceDetailsResponse.java`.
  - Deliverable: `GET /api/v1/atlas/places/{placeId}` returns canonical place + country context; `404` for unknown/inactive.
  - Acceptance: test asserts details and `404` behavior with the standard problem body.

- **M2.3 — Expose public read routes securely.**
  - Files: `config/SecurityConfiguration.java` (Atlas).
  - Deliverable: permit anonymous `GET /api/v1/atlas/info`, `/ping`, `/v3/api-docs*`, `/actuator/health/**`, `/api/v1/atlas/places/**`, `/api/v1/atlas/public/**`; deny everything else until M4 adds authenticated owner routes. Remove `httpBasic`.
  - Acceptance: anonymous search succeeds; anonymous `POST` is denied; tests assert both.

- **M2.4 — Cursor and validation helper.**
  - Files: `config/Cursor.java`, `config/PageLimit.java`.
  - Deliverable: reusable opaque cursor encode/decode (base64url of `name|id`) and limit clamping used by search (and later galleries).
  - Acceptance: unit tests for malformed cursor (`400`), clamping, and stable ordering.

### M3 — Identity: accounts, handles, verification, sessions

- **M3.1 — Account `V2__accounts_and_sessions.sql`.**
  - Deliverable: `accounts`, `account_tokens`, `refresh_sessions`, `handle_history`, `deletion_jobs` from Technical Design §8.1, with unique normalized email/handle, status check, `end_date`-free token expiry, and `deletion_jobs` unique `(account_id, target_service)`.
  - Acceptance: Flyway applies from empty; `ddl-auto=validate` accepts entities; uniqueness tests pass.

- **M3.2 — Handle and password domain rules.**
  - Files: `accounts/domain/Handle.java`, `PasswordPolicy.java`, `AccountStatus.java`.
  - Deliverable: handle normalization (trim/lowercase), regex `^(?!.*--)[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$`, length 3–30, reserved-word list (`api`, `auth`, `admin`, `me`, `profile`, `login`, `register`, `verify`, `settings`, `about`, `support`, etc.); password 15–128 with no composition rules; unique normalized handle reservation via repository.
  - Acceptance: unit tests for accepted/rejected handles (leading/trailing/consecutive hyphen, uppercase, length, reserved), normalization, and password boundaries.

- **M3.3 — Registration and email verification link.**
  - Files: `accounts/api/RegistrationController.java`, `RegistrationRequest.java`, `accounts/application/RegistrationService.java`, `auth/application/VerificationService.java`, `email/*`.
  - Deliverable: `POST /api/v1/identity/accounts` validates, normalizes, hashes with Argon2id, creates `PENDING_VERIFICATION`, stores a single-use verification token hash (24h) and asks `EmailSender` to send `APP_BASE_URL/verify#token=…`; response is generic and does not reveal registration state. `EmailSender` local uses SMTP/Mailpit; prod uses Resend HTTP API.
  - Acceptance: test registers, confirms `PENDING_VERIFICATION`, and a Mailpit-captured message (local) contains the fragment link; duplicate email/handle returns the same generic success while logging the conflict safely.

- **M3.4 — Email verification consume + resend.**
  - Files: `auth/api/EmailVerificationController.java`, `auth/application/VerificationService.java`.
  - Deliverable: `POST /auth/email-verifications/consume` consumes the token once, sets `ACTIVE` + `email_verified_at`, rejects expired/used tokens with stable codes; `POST /auth/email-verifications` resends (rate-limited, bounded prior tokens, generic response).
  - Acceptance: consume twice fails on the second; expired token fails; resend invalidates or bounds the prior token.

- **M3.5 — Sign-in, refresh rotation, sign-out, current account.**
  - Files: `auth/api/AuthController.java`, `CsrfController.java`, `auth/application/{AuthService,SessionService}.java`, `auth/security/{JwtIssuer,Argon2Config}.java`, `config/SecurityConfiguration.java`.
  - Deliverable: `POST /auth/sessions` verifies password + `ACTIVE`, issues a 10-minute HS256 access JWT cookie and a 30-day rotating refresh cookie; `POST /auth/sessions/refresh` rotates and revokes on reuse; `DELETE /auth/sessions/current` revokes and clears cookies; `GET /auth/csrf` bootstraps the CSRF cookie/token; `GET /me` returns id/handle/verified. Unverified accounts cannot sign in.
  - Acceptance: tests cover valid login, wrong password, unverified account, refresh rotation, reuse detection → `401`, sign-out, and `/me` returning no email.

- **M3.6 — Password reset (non-blocking follow-up).**
  - Files: `auth/api/PasswordResetController.java`, `auth/application/PasswordResetService.java`.
  - Deliverable: `POST /auth/password-resets` (generic, rate-limited) and `/consume` (single-use, 30 min, revokes all refresh sessions, resets password).
  - Acceptance: reset revokes sessions; reused/expired token fails; responses do not reveal account existence.

- **M3.7 — Account deletion initiation + public identity summary.**
  - Files: `accounts/api/MeController.java`, `PublicProfileController.java`, `accounts/application/AccountDeletionService.java`, `internal/api/InternalAccountController.java`.
  - Deliverable: `DELETE /api/v1/identity/me` sets `DELETION_PENDING`, sets `deletion_started_at`, revokes sessions, writes `deletion_jobs` for `ATLAS` (and placeholder rows `MEDIA`, `SOCIAL`), best-effort calls the Atlas internal purge and retries later; public `GET /public/profiles/{handle}` returns only canonical handle + availability and `404`s non-`ACTIVE` accounts; internal `GET /internal/accounts/by-handle/{handle}` returns `{accountId, status}` for Atlas.
  - Acceptance: after deletion, public profile is `404`, sessions are invalid, and an Atlas purge call is attempted; tests assert immediate hiding before cleanup completes.

- **M3.8 — Minimal auth rate limiting.**
  - Files: `config/RateLimitFilter.java`, config keys.
  - Deliverable: in-memory fixed-window limiter on register/login/resend/reset (per IP) returning `429` with the standard problem body and `Retry-After`; documented single-instance limitation and reset-on-restart.
  - Acceptance: exceeding the window returns `429`; unit test covers window rollover.

### M4 — Cross-service JWT, CSRF, and internal status

- **M4.1 — Atlas JWT resource server + shared CSRF.**
  - Files: `services/atlas/.../config/JwtSecurityConfiguration.java`, `security/AccountPrincipal.java`, `security/JwtAuthConverter.java`, `config/SecurityConfiguration.java`.
  - Deliverable: decode HS256 with `AUTH_JWT_SECRET`, validate issuer `myatlas-identity`, audience `myatlas`, expiry; map `sub`→account UUID and `verified`; protect `/api/v1/atlas/me/**` with `authenticated()` and require `verified=true` (else `403`); enable double-submit CSRF for state-changing methods using the shared cookie/header names; keep public GET routes anonymous.
  - Acceptance: tests with a locally minted token: missing token → `401`; tampered token → `401`; unverified claim → `403`; valid → owner route reachable; missing CSRF on a write → `403`.

- **M4.2 — Shared principal accessor and request-ID propagation.**
  - Files: `security/CurrentAccount.java`, `config/RequestIdFilter.java` (already present) + client helper.
  - Deliverable: controllers obtain `accountId` only from the authenticated principal; outgoing internal calls forward `X-Request-ID`.
  - Acceptance: test asserts a client-supplied `accountId` body/field is ignored/denied and ownership comes from the token.

- **M4.3 — Atlas → Identity internal status client with cache.**
  - Files: `identity/client/IdentityClient.java`, `identity/client/HandleStatusCache.java`, `identity/client/HandleStatus.java`, `config/InternalServiceTokenFilter.java` (Account side).
  - Deliverable: Atlas resolves `handle` → `{accountId, active}` through `GET {IDENTITY_INTERNAL_URL}/internal/accounts/by-handle/{handle}` with `X-Internal-Service-Token`; 60s TTL cache; timeouts; on Identity unavailability, public reads return `503` for profile-dependent routes rather than leaking stale data.
  - Acceptance: tests with a stubbed Identity client: active profile resolves; non-active → `404`; timeout → `503`; cache avoids a second call within TTL.

- **M4.4 — Account internal endpoints guarded.**
  - Files: `internal/api/InternalAccountController.java`, `config/InternalSecurityConfiguration.java`.
  - Deliverable: internal routes under `/internal/**` (not routed by Caddy) require `X-Internal-Service-Token`; expose `by-handle` status and a delete-completion marker endpoint.
  - Acceptance: missing/incorrect token → `403`; correct token → `200`; Caddy file confirms `/internal/*` is not publicly routed.

### M5 — Visits, idempotency, country derivation, public reads

- **M5.1 — Atlas `V3__visits_and_idempotency.sql`.**
  - Deliverable: `place_visits` (FK to `places`, `account_id` external UUID, date check) and `idempotency_keys` with 24h expiry index; no unique constraint on account/place/date ranges.
  - Acceptance: Flyway applies; constraint rejects `end_date < start_date`; second identical visit inserts fine.

- **M5.2 — Visit domain rules.**
  - Files: `visits/domain/VisitDates.java`, `visits/domain/VisitNotAllowedException.java`.
  - Deliverable: `endDate >= startDate`; `endDate <= today` (injected `Clock`); reject inactive place and unverified account; no automatic merging of overlapping ranges.
  - Acceptance: unit tests for invalid order, future end date, today boundary, and overlapping-but-allowed visits.

- **M5.3 — Owner visit endpoints.**
  - Files: `visits/api/VisitController.java`, `CreateVisitRequest.java`, `UpdateVisitRequest.java`, `VisitResponse.java`, `visits/application/VisitService.java`, `visits/persistence/{PlaceVisitEntity,IdempotencyKeyEntity,PlaceVisitRepository,IdempotencyKeyRepository}.java`.
  - Deliverable:
    - `GET /me/places/{placeId}/visits` — owner list.
    - `POST /me/places/{placeId}/visits` — requires `Idempotency-Key`, validates, stores; replay with same hash returns stored `201`; different hash → `409 IDEMPOTENCY_KEY_REUSED`.
    - `PATCH /me/visits/{visitId}` — owner only, revalidates dates.
    - `DELETE /me/visits/{visitId}` — owner only; idempotent.
    - Unknown foreign visit → `404` (not `403`) to avoid leaking existence.
  - Acceptance: integration tests cover create/edit/delete, idempotent replay, conflicting reuse, cross-account access denied, unverified `403`, invalid dates `422`.

- **M5.4 — Visited-country derivation + public atlas.**
  - Files: `visits/application/VisitedCountryService.java`, `profile/application/PublicProfileService.java`, `profile/api/PublicProfileController.java`.
  - Deliverable: `GET /api/v1/atlas/public/profiles/{handle}/atlas` resolves/validates the handle via M4.3, then returns `visitedCountryCodes` (alpha-3 distinct) and visited place summaries with their visits.
  - Acceptance: one Lisbon visit colors `PRT`; removing it but keeping another Portuguese place keeps `PRT`; removing the last Portuguese visit removes `PRT`; non-active handle → `404`.

- **M5.5 — Public country and city pages.**
  - Files: extend `profile/api/PublicProfileController.java`, `profile/application/PublicProfileService.java`, DTOs.
  - Deliverable: `GET /public/profiles/{handle}/countries/{iso2}` returns country identity + visited places + date ranges; `GET /public/profiles/{handle}/places/{placeId}` returns place identity + visits (memories/media fields empty/omitted until later stages).
  - Acceptance: country page aggregates multiple places without duplicate rows; city page returns only that account's visits.

- **M5.6 — Atlas purge on account deletion.**
  - Files: `internal/api/InternalAccountController.java`, `visits/application/AccountPurgeService.java`.
  - Deliverable: idempotent internal `DELETE /internal/accounts/{accountId}` deletes that account's visits and idempotency keys; returns completion; Identity retries via `deletion_jobs`.
  - Acceptance: repeat call is safe; public atlas for the account returns `404`; test asserts rows removed.

### M6 — Web application

- **M6.1 — Same-origin API plumbing.**
  - Files: `apps/web/next.config.ts`, `lib/api/client.ts`, `lib/api/server.ts`.
  - Deliverable: browser fetch wrapper targets relative `/api/v1/*`, attaches `X-CSRF-TOKEN` from the `csrf` cookie on mutations, and surfaces Problem Details to forms; server wrapper resolves `IDENTITY_INTERNAL_URL`/`ATLAS_INTERNAL_URL`; dev-only rewrites proxy `/api/v1/{identity,atlas}/*` to local service ports, disabled in production.
  - Acceptance: `npm run build` succeeds; dev login works against local services without CORS errors.

- **M6.2 — Auth pages.**
  - Files: `app/(auth)/register/page.tsx`, `login/page.tsx`, `verify/page.tsx`, `components/auth/*`.
  - Deliverable: register form with client hints mirroring server limits; verify page reads the URL **fragment** and posts consume (fragment never reaches server logs); login/logout; server validation errors preserved safely.
  - Acceptance: manual flow register → Mailpit link → verify → login; errors render; no token in `localStorage` or URL query.

- **M6.3 — Owner editor: search + visits.**
  - Files: `app/me/page.tsx`, `app/me/visited/page.tsx`, `components/places/PlaceSearch.tsx`, `components/visits/VisitForm.tsx`.
  - Deliverable: authenticated owner searches places, selects one, adds/edits/deletes visits with date validation; optimistic-free, server-confirmed updates; accessible labels and error text.
  - Acceptance: add Lisbon twice, edit one range, delete one; UI reflects server state; unauthenticated access redirects to login.

- **M6.4 — Map with accessible fallback.**
  - Files: `components/map/AtlasMap.tsx`, `components/map/CountryListFallback.tsx`, `public/map-data/countries-110m.geojson`, `public/map-data/ATTRIBUTION.md`.
  - Deliverable: MapLibre client component loads Natural Earth GeoJSON, colors visited countries from `visitedCountryCodes` (alpha-3) via feature state, distinct visited/selected/hover styles not by color alone, visible attribution, env-configured style URL; if WebGL is unavailable, render a searchable country list with visited state.
  - Acceptance: Portugal colors after the Lisbon visit; list fallback lists Portugal as visited; keyboard focus/selection works; attribution is visible.

- **M6.5 — Public profile SSR.**
  - Files: `app/profile/[handle]/page.tsx`, `app/profile/[handle]/country/[iso2]/page.tsx`, `app/profile/[handle]/place/[placeId]/page.tsx`, `lib/api/server.ts`.
  - Deliverable: server-render identity + atlas data; title/description and canonical link; `notFound()` for unavailable profiles (unverified/deleted/unknown); country and city navigation; no auth required; `noindex` for unavailable/empty placeholders; canonical URLs use `/@handle`.
  - Acceptance: anonymous `/@handle` returns 200 with map + visited countries; unknown handle 404; metadata present in HTML; no login email appears.

- **M6.6 — Home shell, responsive and mobile checks.**
  - Files: `app/page.tsx`, shared layout/styles.
  - Deliverable: responsive shell with navigation to register/login and (when signed in) editor; empty states; mobile-first layout; loading/error states for service unavailability.
  - Acceptance: builds and lints; desktop + mobile viewport smoke checks; WebGL-off path renders the fallback.

### M7 — Contracts, CI, observability, documentation

- **M7.1 — Regenerate contracts and TS types.**
  - Deliverable: with all services running, `make contracts` writes updated `contracts/openapi/{account,atlas}.yaml` and `apps/web/src/lib/api/{account,atlas}.ts`; `npm run contracts:lint` passes.
  - Acceptance: contract includes every new endpoint; regenerated output is committed and matches a second run (no drift); generated types compile into the web app.

- **M7.2 — CI updates.**
  - Files: `.github/workflows/{backend,web}.yml`.
  - Deliverable: backend matrix already runs tests; add a contract lint step for the changed specs (already present) and ensure new tests run; web workflow keeps lint/typecheck/build. Add a job step that fails on drifted committed specs if a deterministic generator is available.
  - Acceptance: a deliberately broken test or type error fails CI; green on the Stage 3 branch.

- **M7.3 — Observability for the journey.**
  - Deliverable: structured logs for registration, verification, sign-in failure (no secrets), visit create/delete, and account deletion initiation; internal calls propagate `X-Request-ID`; document the no-media-counter status.
  - Acceptance: a single request can be traced across Identity → Atlas by request ID in logs.

- **M7.4 — Docs update.**
  - Files: `CONTRIBUTING.md`, `AGENTS.md`, `docs/operations/runbook.md`, `.env.development`.
  - Deliverable: document the import scripts, new env vars, local auth flow (Mailpit), cookie/CSRF behavior, and how to regenerate contracts.
  - Acceptance: a fresh contributor can run the slice following only the docs.

### M8 — Exit-check verification

- **M8.1 — Automated slice test.**
  - Files: `scripts/ops/stage3-smoke.sh` (+ optional JUnit/e2e test).
  - Deliverable: scripted flow against a running stack: register → capture Mailpit link → verify → sign in → search Lisbon → add visit → assert `PRT` in public atlas → add/delete second visit → assert color persists/clears → anonymous public profile `200`.
  - Acceptance: script passes on a clean local stack; captures output to `docs/planning/stage-3-evidence.md`.

- **M8.2 — Manual checks and evidence.**
  - Deliverable: captured evidence for mobile viewport, WebGL-off fallback, keyboard navigation, ownership denial, CSRF denial, validation errors, and indexability (`noindex` for unverified/unavailable).
  - Acceptance: `docs/planning/stage-3-evidence.md` maps each ROADMAP §8 exit item to a passing command, screenshot, or log.

- **M8.3 — Exit-check confirmation.**
  - Deliverable: short note in `docs/planning/stage-3-evidence.md` confirming all Stage 3 "definition of a usable slice" items.
  - Acceptance: every bullet in §1 above is demonstrably satisfied.

---

## 7. Exit-check mapping (ROADMAP §8)

| Stage 3 exit check | Satisfied by |
| --- | --- |
| Verified user adds Lisbon with exact dates, adds another visit, edits a range, removes a visit | M3, M4, M5.3, M6.3, M8.1 |
| Portugal visited with ≥1 Portuguese place visit; unvisited only after the last is removed | M5.2, M5.4, M6.4, M8.1 |
| Anonymous visitors view public profile and navigate world → country → city | M4.3, M5.4, M5.5, M6.5, M8.1 |
| City/municipality cannot be free-form created; search shows context | M1.4, M2.1, M6.3 |
| Ownership, validation, CSRF, errors, and indexability work end to end | M0.2, M3.7, M4.1, M5.3, M6.5, M8.2 |
| Mobile browser path and WebGL fallback validated | M6.4, M6.6, M8.2 |

---

## 8. Definition of done (Stage 3)

- All tasks M0–M8 pass their acceptance checks and evidence is captured.
- The full slice in §1 works locally with local profile and Mailpit, and builds for production.
- `make lint`, `make test`, `make build`, and `make contracts` pass; contracts and generated types are committed and drift-free.
- Anonymous profile pages are server-rendered with metadata and correctly hide unverified/deleted profiles.
- No secrets are committed; `.env.example`/`.env.development` hold names and local-only placeholders.
- Media, Social, memories, statistics, and full SEO remain untouched.

---

## 9. Risks and open items

- **Place data quality (highest risk).** Municipality coverage and duplicate disambiguation are unresolved (Stage 0). Mitigation: CITY-only seed, context in search results, explicit deactivation rather than deletion, and a documented coverage note in ADR-0009.
- **HS256 shared secret.** A compromise of any service exposes token forgery. Mitigation: private network, secret rotation plan, and ADR-0008 flagging RSA/JWKS before wider exposure.
- **Cross-service availability.** Atlas public reads depend on Identity for handle status. Mitigation: bounded timeouts, short TTL cache, and `503` rather than stale/unsafe data.
- **Cookie behavior in local HTTP.** `__Host-` and `Secure` cannot be used locally; cookie names are profile-configured and prod values verified in Stage 8 checks.
- **CSRF double-submit across two services.** Both Identity and Atlas must agree on cookie/header names and disable XOR consistently; covered by M4.1 tests.
- **Dev vs prod API routing.** Dev uses Next rewrites; prod uses Caddy. Keep both paths documented and exercised (M6.1, M8.1).
- **Account deletion completeness.** Stage 3 initiates deletion and purges Atlas; Media/Social purge must be completed when those features exist; record the residual in the runbook.
- **Rate limiting is single-instance.** In-memory windows reset on restart; acceptable for the current single-host model, revisit if instances scale.

---

## 10. Out of scope for Stage 3

- Memories (Stage 4), media upload/processing (Stage 5), sharing/discovery/SEO completeness (Stage 6), social/comparisons (Stage 7), statistics/enrichment (Stage 8).
- Municipality imports beyond the CITY-only seed.
- Handle rename UI, password breach blocklist, distributed rate limiting, RSA/JWKS, or a service mesh/broker.
- Media/Social deletion execution (only placeholder `deletion_jobs` rows are created).

---

## 11. Execution handoff

Suggested execution: `superpowers:subagent-driven-development` (fresh worker per milestone/task, review between tasks) or `superpowers:executing-plans` (batch with checkpoints). Start with **M0.1–M0.4**, then **M1**.
