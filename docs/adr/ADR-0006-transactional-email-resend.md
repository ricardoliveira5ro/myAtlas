# ADR-0006: Transactional email with Resend

- **Status:** Accepted
- **Date:** 2026-11-28

## Context

Stage 2 must prove outbound transactional email from the deployed stack without implementing application email features (Stage 3). The tenancy is OCI Always Free-only: OCI Email Delivery shows **0/day** under Always Free, so it cannot carry even a verification email. GoDaddy remains authoritative for `myatlas.services`; there is no Cloudflare proxy, so CNAME records can be used directly.

The domain was added in Resend and verified automatically. Resend's current DNS pattern for domains created after August 2026 uses Forge CNAME records rather than the older apex TXT + MX pattern, so the exact records displayed in Resend's **Records** tab are authoritative.

## Decision

- Use **Resend Free** (3,000 emails/month, 100/day) with sending domain `myatlas.services` and sender `no-reply@myatlas.services`.
- Keep DNS authoritative at GoDaddy and publish the exact records Resend generated:
  - `send.myatlas.services` CNAME → `send.forge.rmta.net.` (SPF TXT and MX `10 feedback.forge.rmta.net.` reached through that CNAME).
  - `resend._domainkey.myatlas.services` TXT containing the Resend DKIM public key.
  - `_dmarc.myatlas.services` TXT with `v=DMARC1; p=none; adkim=r; aspf=r; rua=mailto:<OWNER_EMAIL>`; start at `p=none` and tighten only after delivery is proven.
- Stage 2 verifies delivery by calling `https://api.resend.com/emails` (TCP 443) from instance 1 with a test script. OCI outbound SMTP on port 25 is not used.
- The API key lives only in `/srv/myatlas/app/infra/compose/.env.production` (mode `600`, owned by `deploy`, git-ignored). `RESEND_API_KEY` is never echoed, sourced wholesale, or logged; the test script reads only that one line and passes the Authorization header to `curl` via stdin.
- The application email adapter is a **Stage 3** dependency. Stage 2 only reserves the configuration contract: `MAIL_PROVIDER`, `MAIL_FROM`, `RESEND_API_KEY`.

## Consequences

- Email delivery depends on an external service and its status; DNS changes, key rotation, and quota exhaustion are operational concerns documented in the runbook's "Email outage" section.
- Resend verification relies on SPF/DKIM records; DMARC is a separate post-verification control. Changing DMARC does not change Resend's verified status.
- `p=none` is deliberately permissive for Stage 2: it monitors alignment without quarantining legitimate mail. Tightening to `quarantine`/`reject` is a later decision.
- Free-tier limits (100/day, 3,000/month) bound any future Stage 3 sending volume; higher volume requires a paid plan, which is outside the zero-cost Stage 2 constraint.
- No application code sends email in Stage 2; M5.3 proves only delivery through Resend's HTTPS API.

## Evidence and sources

- Public DNS observations and the final DMARC value are recorded in [`stage-2-verification.md`](../operations/stage-2-verification.md) §M5.1.
- Resend documentation: <https://resend.com/docs/dashboard/domains/manage-domains>, <https://resend.com/docs/add-a-domain>, <https://resend.com/docs/dashboard/domains/dmarc>.
