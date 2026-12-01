# Stage 2 verification evidence

**Source:** [`stage-2-deployment-plan.md`](../planning/stage-2-deployment-plan.md) §5.
**Status:** In progress. Evidence is appended per task as acceptance checks pass.
**Note:** This note starts at M5 because the owner entered Stage 2 at M5. Evidence for M0–M4 has not yet been transcribed here.

## M5 — Resend email verification and test delivery

### M5.1 — Verify the domain in Resend and add DNS records

**Result:** Accepted.

- Resend: `myatlas.services` was added and verified automatically; owner confirmed the dashboard status reads `verified` after the DMARC change.
- Sender address for Stage 2: `no-reply@myatlas.services`.
- Resend uses the post-August-2026 Forge DNS pattern, so the records live under `send.myatlas.services` rather than at the apex. The plan's example dig commands at lines 849–853 check root TXT/MX; the adapted commands below are the ones actually used.
- The DMARC record initially found was `v=DMARC1; p=quarantine; adkim=r; aspf=r; rua=mailto:dmarc_rua@onsecureserver.net;`. Its origin was not established (possibly a pre-existing M0.3 baseline record). It was replaced with the plan's value, keeping `adkim=r; aspf=r` (relaxed alignment defaults).

**Public DNS observations (`dig @1.1.1.1`):**

| Name | Type | Value |
| --- | --- | --- |
| `myatlas.services` | A | `145.241.233.195` |
| `www.myatlas.services` | A | `145.241.233.195` |
| `myatlas.services` | NS | `ns51.domaincontrol.com.` (GoDaddy authoritative) |
| `myatlas.services` | TXT | none |
| `myatlas.services` | MX | none |
| `send.myatlas.services` | CNAME | `send.forge.rmta.net.` |
| `send.myatlas.services` (via CNAME) | TXT | `v=spf1 ip4:52.3.252.119 ip4:44.222.39.36 ip4:199.249.231.0/24 ~all` |
| `send.myatlas.services` (via CNAME) | MX | `10 feedback.forge.rmta.net.` |
| `resend._domainkey.myatlas.services` | TXT | `p=MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDk1iaF6MmoLiivpDSNsFueQ8BKD1L0MYR8Hsc+UjBA2us7ZtwFghx1xQBQgRKwAwM4icbzQSBEnJZgFVo64g3LTYKwQ9fioBl/r6Lkm43/WSI6SXQEcjevt2v2F83hCLQMXpyD1wzZayuQ+Y3n66TKG9SB0Ft8nZFXIUGUu35EkQIDAQAB` |
| `_dmarc.myatlas.services` | TXT (final) | `v=DMARC1; p=none; adkim=r; aspf=r; rua=mailto:ricardoliveira5ro@gmail.com` |

**Commands used:**
```sh
dig +short @1.1.1.1 myatlas.services A
dig +short @1.1.1.1 www.myatlas.services A
dig +short @1.1.1.1 myatlas.services TXT
dig +short @1.1.1.1 myatlas.services MX
dig +short @1.1.1.1 send.myatlas.services CNAME
dig +short @1.1.1.1 send.myatlas.services TXT
dig +short @1.1.1.1 send.myatlas.services MX
dig +short @1.1.1.1 resend._domainkey.myatlas.services TXT
dig +short @1.1.1.1 _dmarc.myatlas.services TXT
```

**Sources consulted:** <https://resend.com/docs/dashboard/domains/manage-domains>, <https://resend.com/docs/add-a-domain>, <https://resend.com/docs/dashboard/domains/dmarc>.

**DMARC reporting:** a Google aggregate DMARC report (`Report-ID: 7885460526300852182`) was delivered to the owner mailbox on 2026-11-29, confirming the configured `rua` address receives reports.

**Open checks:** none blocking. Informational: origin of the replaced DMARC record; optional inspection of the report XML for SPF/DKIM pass results.

### M5.2 — Record the email ADR

**Result:** [`ADR-0006-transactional-email-resend.md`](../adr/ADR-0006-transactional-email-resend.md) created with status `Accepted`. It records Resend Free (3,000/month, 100/day), GoDaddy DNS verification, the Forge SPF/DKIM records, DMARC at `p=none`, sender `no-reply@myatlas.services`, exclusion of OCI Email Delivery (Always Free 0/day), and the Stage 3 application adapter dependency.

### M5.3 — Send a test email from instance 1

**Result:** `scripts/ops/send-test-email.sh` created (executable). It reads `RESEND_API_KEY` only from the process environment, sends one POST to `https://api.resend.com/emails`, treats non-2xx as failure, and passes the Authorization header through `curl --config -` so the key never appears in arguments, shell traces, or logs. It does not source `.env.production`; the caller extracts only the `RESEND_API_KEY` line.

Local checks: `bash -n` passes; argument, recipient-format, and missing-key guards return non-zero. `shellcheck` is not installed on the workstation, but the host run of `shellcheck /srv/myatlas/app/scripts/ops/send-test-email.sh` was clean.

First run on instance 1 returned HTTP 400 `{"message":"Request body must be valid JSON."}`. Root cause: `curl --config -` does not treat single quotes as quoting, so the body was sent with literal leading/trailing `'`. Reproduced locally with a capture listener. Fixed by using a double-quoted config value with escaped JSON quotes; a local capture now shows a valid JSON body with the Authorization header arriving via stdin.

Rerun from instance 1 returned `HTTP 200` with Resend message `id` `01a2227c-9beb-78bb-a6ad-fe8170c28075`. No key was printed, and the request used HTTPS/443 only (no SMTP/25).

Owner confirmed the email arrived from `no-reply@myatlas.services`. M5.3 accepted.

### M5.4 — Document the email outage runbook and app integration contract

**Result:** [`runbook.md`](runbook.md) now has an "Email outage" section covering symptoms, Resend status/domain checks, DNS checks, a key-presence check that does not print the key, a safe retest command, key rotation, and escalation without logging secrets.

**Email configuration contract for Stage 3:** `MAIL_PROVIDER=resend`, `MAIL_FROM=no-reply@myatlas.services`, and `RESEND_API_KEY` owned only by `infra/compose/.env.production` on each host (mode `600`, git-ignored). Stage 2 does not wire these into application code.

M5 accepted (dashboard status confirmed `verified`). The only remaining note is informational: the origin of the DMARC record that was replaced.
