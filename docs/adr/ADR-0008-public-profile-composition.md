# ADR-0008: Public profile composition

- **Status:** Accepted
- **Date:** 2026-12-17

## Context

A public profile lives at `/@<handle>`. Handles belong to the Account service
(`account_db`); visits and places belong to Atlas (`atlas_db`). The earlier
technical design gave Atlas public routes keyed by handle
(`/api/v1/atlas/public/profiles/{handle}/…`). For that, Atlas would have to
know handles: either keep a copy (and keep it in sync through renames and
deletions) or call Account on every public read.

Stage 3 has no service-to-service calls for reads, and ADR-0004 forbids
sharing persistence between services.

## Decision

- **The Next.js server composes the public profile.** For `/@<handle>` it:
  1. calls Account `GET /api/v1/identity/public/profiles/{handle}`, which
     returns `{ accountId, handle, available }`, or 404;
  2. if the profile is available, calls Atlas public routes **keyed by account
     ID**.
- Atlas public routes are:
  - `GET /api/v1/atlas/public/accounts/{accountId}/atlas`
  - `GET /api/v1/atlas/public/accounts/{accountId}/countries/{iso2}`
  - `GET /api/v1/atlas/public/accounts/{accountId}/places/{placeId}`
- **Atlas never stores or receives handles.**
- **Visibility is decided by Account.** Account answers 404 for unknown,
  pending-verification, deletion-pending and deleted accounts. The web server
  shows its 404 page and never calls Atlas.
- An account with no visits gets `200` with empty lists from Atlas, because
  Atlas cannot tell whether an account exists.
- Media (Stage 5) and Social (Stage 7) public routes follow the same pattern
  when they are built: keyed by `accountId`, composed by Next.js.

## Consequences

- No handle copies to keep in sync, and handle renames (a later stage) need no
  Atlas change.
- Account deletion hides the profile at once: Account starts answering 404 as
  soon as the account is `DELETION_PENDING`, before Atlas cleanup finishes.
- **Accepted gap:** until the Atlas cleanup job (plan M4.6) runs, someone who
  already knows the `accountId` can still read that account's Atlas data
  directly. This is accepted because all Atlas content was public anyway, and
  the cleanup job removes it.
- `accountId`s appear in public API URLs. They are opaque UUIDs and reveal
  nothing beyond what the public profile already shows.
- One public page costs two backend calls. Both are cacheable (plan M8.3:
  `revalidate: 60`).
- TECHNICAL_DESIGN §7.4, §9.1 and §9.3 are updated to these routes.
