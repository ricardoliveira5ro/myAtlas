# ADR-0009: Access-token signing and verification

- **Status:** Accepted
- **Date:** 2026-12-17

## Context

Account signs users in. Atlas, and later Media and Social, must check on every
request who the caller is, without calling Account each time and without
sharing a database. With a shared secret (HMAC), every service holding the
secret could also mint tokens. We want only Account to mint tokens and every
other service to verify them.

## Decision

### Algorithm and keys

- Access tokens are JWTs signed with **ES256** (ECDSA P-256 + SHA-256).
- Only Account holds the **private key**. It is loaded from a PEM file whose
  path is in `ACCOUNT_JWT_PRIVATE_KEY_FILE`. In production it is a file
  mounted read-only into the container. It never goes in the image, in Git or
  in logs.
- Account publishes the **public keys** as a JWK Set at
  `GET /api/v1/identity/.well-known/jwks.json` with
  `Cache-Control: public, max-age=300`.
- Other services verify tokens locally against that JWKS (Spring Security
  resource server, `platform-security` module from plan M2.1). They cache the
  keys and fetch them again when they see an unknown `kid`.
- The production profile **fails to start** without a key file. The local dev
  profile may generate a throw-away key at start-up.

### Token contents

| Field | Value |
| --- | --- |
| header `alg` | `ES256` |
| header `kid` | ID of the signing key |
| `iss` | the public app origin, e.g. `https://myatlas.services` |
| `aud` | `myatlas-api` for user access tokens |
| `sub` | account UUID |
| `iat`, `exp` | issued-at and expiry |
| `jti` | random token ID |

No email, handle, roles or other personal data go in the token. Only `ACTIVE`
(verified) accounts receive a session, so no separate "verified" claim is
needed.

### Lifetimes and sessions

- Access token: **10 minutes**, in the `__Host-access` cookie (`Secure`,
  `HttpOnly`, `SameSite=Lax`, `Path=/`).
- Refresh token: **30 days**, opaque random value in `__Host-refresh`. Only its
  hash is stored (`refresh_sessions`). It **rotates** on every use. Reusing an
  old refresh token revokes the whole session family.
- Sign-out and password reset revoke refresh sessions. An access token already
  issued stays valid until it expires (at most 10 minutes). That is the
  accepted revocation delay.
- Local HTTP development uses cookie names without the `__Host-` prefix, set
  through a profile setting, because browsers only accept `__Host-` cookies
  over HTTPS.

### Service-to-service tokens

- Internal calls (for example Account → Atlas account cleanup) use short-lived
  JWTs signed by the same key, with their own audience (for example
  `aud=atlas-internal`) and a 1-minute lifetime.
- `/internal/**` routes accept only their internal audience. A user access
  token is rejected there, and an internal token is rejected on user routes.

### Key rotation

1. Generate a new key pair and publish **both** public keys in the JWKS (new
   `kid`).
2. Wait at least the JWKS cache time (5 minutes) so every service has the new
   key.
3. Switch Account to sign with the new key.
4. After the longest access-token lifetime plus the cache time (15 minutes),
   remove the old key from the JWKS.

The runbook gets this procedure in plan M9.4.

## Consequences

- Only Account can create tokens. A leak from Atlas, Media or Social exposes
  public keys only, which are not secret.
- Services keep working while Account is down, until access tokens expire;
  refreshing needs Account.
- The JWKS must be reachable from every service. Instance 2 reaches it through
  the public origin via Caddy (plan M9.1). Public keys are safe to expose.
- Revocation is delayed by up to the access-token lifetime. This is the
  standard trade-off for local verification.
- TECHNICAL_DESIGN §11 is updated to match.
