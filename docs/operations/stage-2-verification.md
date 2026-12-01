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

## M6 — Backups, encryption, upload, and restore rehearsal

### M6.1 — Create the private backup bucket and IAM access

**Result:** Accepted for the checks performed. The cross-bucket negative test was deliberately not run because `myatlas-backups` is the only bucket in `myatlas-prod`; the owner declined creating a temporary second bucket. This is recorded as the sole residual gap.

- Bucket `myatlas-backups` exists in `myatlas-prod` with namespace `lrfpukhbmbpq` and `public-access-type` `NoPublicAccess`.
- Dynamic group `myatlas-instance` (`ocid1.dynamicgroup.oc1..aaaaaaaazmwdfglyeikmqlp4e7jh5zbeqyrzeb3scvp3uygh3wl67ehcfi7a`) has `matching-rule` `instance.id = 'ocid1.instance.oc1.uk-london-1.anwgiljtwwj3aaqc2rvoan2ban6e77ybzeyyogbcg3dnwaqjpw4pnjidhlra'`. The broader existing group `myatlas-instances` was not reused.
- Policy `myatlas-backup-policy` is attached to the tenancy root with 2 statements and uses the unqualified dynamic-group form; `oci iam domain list` returned `null`, so no domain-qualified principal was needed.
  - `Allow dynamic-group myatlas-instance to read buckets in compartment myatlas-prod`
  - `Allow dynamic-group myatlas-instance to manage objects in compartment myatlas-prod where target.bucket.name = 'myatlas-backups'`
- The lifecycle policy was created in the Console wizard after adding the Object Storage service permission. The CLI `oci os object-lifecycle-policy put` attempt had failed with `parse error: Invalid numeric literal at line 1, column 8`; the Console wizard then failed with `InsufficientServicePermissions` until the service policy was added.
- Lifecycle rules verified: `delete-daily-after-7-days` (`objects`, `DELETE`, `7`, `DAYS`, prefix `daily/`) and `delete-weekly-after-28-days` (`objects`, `DELETE`, `28`, `DAYS`, prefix `weekly/`), both enabled.
- Object Storage service policy: Oracle requires `Allow service objectstorage-uk-london-1 to manage object-family in compartment myatlas-prod` in the tenancy root. `myatlas-lifecycle-service-policy-root` (`ocid1.policy.oc1..aaaaaaaagwc7pvgzaqe4nf5m6zjb4wq2tix7625xt6u4c6zzvc4xrtjl3sda`) was created at root with that statement. The Console also created `myatlas-lifecycle-service-policy` in `myatlas-prod`; it is redundant but harmless. Source: <https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/usinglifecyclepolicies.htm> → **Required IAM Policies → Service Permissions**.
- Instance 1 has OCI CLI at `/usr/local/bin/oci`. Instance-principal `put`, `list`, and `delete` of `iam-test.txt` in `myatlas-backups` succeeded; the `put` response had a `null` `etag`, but the subsequent `list` showed `iam-test.txt`, and the final `list` was empty after deletion. An anonymous `curl` to the object URL returned `404`, which satisfies the plan's `403`/`404` requirement for a private bucket.
- Cross-bucket negative test (`put`/`list`/`delete` against any other bucket must fail) was **not run**; only `myatlas-backups` exists and the owner chose to skip creating a temporary bucket.

**Commands used:**

```sh
oci os bucket list --compartment-id ocid1.compartment.oc1..aaaaaaaan66r2izq4jkjemeopqzja5on2y2gx675pikzx4ptv3sg3ckz7k6a --output json | jq -r '.data[] | [.name,."public-access-type"] | @tsv'
oci iam dynamic-group list --compartment-id ocid1.tenancy.oc1..aaaaaaaao6bvwetnxdvajsmkferlu3og3mltt7fdjeky423xtzfxnfwuidlq --output json | jq -r '.data[] | [.name,.id,."matching-rule"] | @tsv'
oci iam policy list --compartment-id ocid1.tenancy.oc1..aaaaaaaao6bvwetnxdvajsmkferlu3og3mltt7fdjeky423xtzfxnfwuidlq --output json | jq -r '.data[] | [.name,(.statements|length)] | @tsv'
oci os object-lifecycle-policy get --bucket-name myatlas-backups --output json | jq -r '.data.items[] | [.name,.target,."time-amount",."time-unit"] | @tsv'
oci os object-lifecycle-policy get --bucket-name myatlas-backups --output json | jq -r '.data.items[]."object-name-filter"."inclusion-prefixes"[]'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'which oci || echo OCI_CLI_MISSING'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'echo backup-policy-ok > /tmp/iam-test.txt && oci os object put --auth instance_principal --bucket-name myatlas-backups --name iam-test.txt --file /tmp/iam-test.txt --output json | jq -r ".data.etag"'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'oci os object list --auth instance_principal --bucket-name myatlas-backups --output json | jq -r ".data[] | .name"'
curl -sS -o /dev/null -w "%{http_code}\n" https://objectstorage.uk-london-1.oraclecloud.com/n/lrfpukhbmbpq/b/myatlas-backups/o/iam-test.txt
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'oci os object delete --auth instance_principal --bucket-name myatlas-backups --name iam-test.txt --force --output json | jq -r ".data"'
```

**Open checks:** cross-bucket negative test not run; redundant compartment-scoped `myatlas-lifecycle-service-policy` may be removed later if the owner approves.

### M6.2 — Record the backup ADR

**Result:** [`ADR-0007-backup-encryption-and-retention.md`](../adr/ADR-0007-backup-encryption-and-retention.md) created with status `Accepted`. It records nightly ownerless `pg_dump` per database, `age` encryption with the offline private key, instance-principal preference with the Identity Domains qualification risk, the API-key fallback config ownership, 7 daily plus up to 4 weekly copies in a 28-day window, monthly restore rehearsal, and RPO 24 hours / RTO 1 day. Its Notes subsection captures the unqualified dynamic-group form used, the positive policy-test outcome, the skipped cross-bucket negative test, and the redundant lifecycle service policy.

### M6.3 — Write the backup, restore, and verification scripts

**Result:** Accepted. Created executable `scripts/backup/backup-databases.sh`, `scripts/backup/restore-database.sh`, and `scripts/backup/verify-backup.sh`, plus a dependency-stubbed shell test harness at `scripts/backup/tests/run-tests.sh`.

- `backup-databases.sh --dry-run` lists all four databases and their `daily/` object names without creating staging directories or invoking Docker, age, or OCI. On Sunday it also lists the `weekly/` names; on other days it does not.
- Real-run behavior is covered with command stubs: `pg_dump -Fc --no-owner --no-privileges` is piped to `age -r "$AGE_PUBLIC_KEY"`, uploads use `--auth "${OCI_CLI_AUTH:-instance_principal}"` (verified with `api_key` so no hardcoded instance principal), Sunday uploads both `daily/` and `weekly/`, and staging files older than 2 days are deleted after successful uploads.
- `verify-backup.sh` selects the latest object under a prefix, requires a non-empty object, and checks the first bytes equal `age-encryption.org/v1`; a non-age object fails.
- `restore-database.sh` downloads with parameterized auth, decrypts with the offline private key, starts a clean `postgis/postgis:18-3.6` container, creates the target database, runs `pg_restore --no-owner --no-privileges`, and for `account_db` checks `account_service_marker = 1` plus at least one successful Flyway row. During test-first debugging the Flyway regex was corrected to accept `psql -At`'s `|` column separator.
- Test-first evidence: the harness first failed with exit `127` because the scripts did not exist; then exposed two test-stub issues (short database names and an `age` stub not consuming stdin) and one implementation issue (Flyway `|` delimiter). Final harness run: `M6.3 tests passed`, exit `0`.
- Validation: `bash -n scripts/backup/*.sh scripts/backup/tests/run-tests.sh` passed. `shellcheck` is absent on the workstation, so each script was piped to `shellcheck -s bash -` on instance 1; all four reported clean.

**Open checks:** no live backup has run yet; live execution is introduced by M6.5/M6.6 after keys, env, systemd, and restore rehearsal are in place.
