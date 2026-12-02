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

**Open checks:** live backup execution is recorded in M6.5; restore rehearsal is recorded in M6.6.

### M6.4 — Generate and install the encryption key pair

**Result:** VM-side configuration accepted. Owner action is still pending: store the private key in offline custody and run `shred -u /tmp/opencode/myatlas-age.key`.

- The `age` key pair was generated locally with the extracted `/tmp/opencode/age-pkg/usr/bin/age-keygen` because the workstation package was unavailable. The public key is `age1phyjhr7my9kk9waw97fdkekfvzar5ev34xxpyn2qz23v382txyes3epud5`; the private key was never printed or sent to the instance.
- Instance 1 has `/etc/myatlas/age.pub` with mode `644 root:root`.
- Instance 1 has `/etc/myatlas/backup.env` with mode `600 deploy:deploy`, containing `AGE_PUBLIC_KEY`, `BACKUP_BUCKET=myatlas-backups`, `OCI_CLI_AUTH=instance_principal`, `OCI_CLI_REGION=uk-london-1`, `OCI_CLI_NAMESPACE=lrfpukhbmbpq`, and, after the M6.5 failure fix, `POSTGRES_ADMIN_USER=postgres`.
- Public key match verified; `/etc/myatlas/age.key` does not exist on instance 1.

### M6.5 — Install the systemd service and timer

**Result:** Accepted. The timer is enabled and active, with next run `Wed 2026-12-02 02:44:43 UTC`. The first manual run completed successfully with four dumps, four uploads, and no secret values in the journal.

- Created `infra/systemd/myatlas-backup.service` and `infra/systemd/myatlas-backup.timer` exactly as planned: `oneshot` as `deploy:deploy`, `EnvironmentFile=/etc/myatlas/backup.env`, `WorkingDirectory=/srv/myatlas/app`, `After=docker.service`, `Requires=docker.service`, and daily `02:30:00 UTC` with `Persistent=true` and `RandomizedDelaySec=15m`.
- Backup scripts and unit files were staged on instance 1 without sudo. Remote `bash -n` and `systemd-analyze verify /tmp/myatlas-backup.service /tmp/myatlas-backup.timer` passed before installation.
- The owner installed the units with sudo, ran `systemctl daemon-reload`, and enabled the timer. `systemctl is-enabled` returned `enabled`; `systemctl is-active` returned `active`.
- The first run at `16:35:41 UTC` failed with `pg_dump ... FATAL: role "root" does not exist`. Root cause: `docker exec ... pg_dump` used the container's default OS role. Added `-U "${POSTGRES_ADMIN_USER:-postgres}"` to `backup-databases.sh` and `POSTGRES_ADMIN_USER=postgres` to `backup.env`.
- Test-first evidence for that fix: a stub assertion for `pg_dump -U postgres ...` failed first, then passed after the script change. `bash -n`, the shell harness, and remote shellcheck all passed.
- The successful run at `16:37:36 UTC` produced `daily/account_db-20261201T163736Z.dump.age` (3957 bytes), `daily/atlas_db-20261201T163736Z.dump.age` (4607 bytes), `daily/media_db-20261201T163736Z.dump.age` (3909 bytes), and `daily/social_db-20261201T163736Z.dump.age` (3933 bytes). Journal output showed only object names, etags, MD5 values, and timestamps.
- `verify-backup.sh` initially failed against the instance CLI with `Invalid value for '--output': 'text'`. It now uses `--output json` parsed with `python3`; a failing test for that contract was added before the fix. Remote verification returned `object: daily/social_db-20261201T163736Z.dump.age`, `bytes: 3933`, `age header ok`.

**Commands used:**

```sh
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'systemd-analyze verify /tmp/myatlas-backup.service /tmp/myatlas-backup.timer && printf "remote unit verify ok\n"'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'systemctl is-enabled myatlas-backup.timer && systemctl is-active myatlas-backup.timer && systemctl list-timers myatlas-backup.timer --no-pager'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'oci os object list --auth instance_principal --bucket-name myatlas-backups --prefix daily/ --output json' | jq -r '.data[] | [.name, (.size // ."size-in-bytes")] | @tsv'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'cd /srv/myatlas/app && env BACKUP_BUCKET=myatlas-backups OCI_CLI_AUTH=instance_principal OCI_CLI_REGION=uk-london-1 OCI_CLI_NAMESPACE=lrfpukhbmbpq ./scripts/backup/verify-backup.sh'
```

### M6.6 — Prove backup upload and restore into a clean local database

**Result:** Accepted. On `2026-12-01 UTC`, `daily/account_db-20261201T163736Z.dump.age` (3957 bytes) was downloaded on instance 1 to `/srv/myatlas/backups/account_db-20261201T163736Z.dump.age`, copied to the workstation, and restored into a clean local `postgis/postgis:18-3.6` container. RPO/RTO assumptions remain 24 hours / 1 day per ADR-0007; the restored object is from the same-day successful systemd run, well inside the RPO.

- Instance 1 as `deploy`: `oci os object get --auth instance_principal --bucket-name myatlas-backups --name daily/account_db-20261201T163736Z.dump.age --file /srv/myatlas/backups/account_db-20261201T163736Z.dump.age` succeeded; the staged file mode was `664 deploy:deploy`, size `3957`, and first bytes were `age-encryption.org/v1`.
- Workstation: `scp -i ~/.ssh/myatlas_prod deploy@145.241.233.195:/srv/myatlas/backups/account_db-20261201T163736Z.dump.age /tmp/opencode/account_db-20261201T163736Z.dump.age` succeeded.
- Workstation prerequisites: Docker client/server `29.9.2`; `docker info` server version `29.9.2`; `age --version` returned `1.2.1` using the extracted `/tmp/opencode/age-pkg/usr/bin` because system `age` is unavailable; `docker run --rm postgis/postgis:18-3.6 postgres --version` returned `postgres (PostgreSQL) 18.6 (Debian 18.6-1.pgdg13+2)`.
- Workstation restore command used the local-file interface required by the plan: `PATH="/tmp/opencode/age-pkg/usr/bin:$PATH" STAGING_DIR=/tmp/opencode/myatlas-restore RESTORE_CONTAINER=myatlas-restore-m6-evidence ./scripts/backup/restore-database.sh --dump /tmp/opencode/account_db-20261201T163736Z.dump.age --database account_db --private-key /tmp/opencode/myatlas-age.key`.
- The local-file mode was added test-first: the harness first failed with exit `2` because `--dump/--database/--private-key` was unsupported, then passed after adding the interface and preserving the original source dump. Live restore output: `restore verification ok`, `account_service_marker count: 1`, `flyway_schema_history:` followed by `1|1|baseline|t`. No `role ... does not exist` error occurred; the dump was restored with `--no-owner --no-privileges`.
- Private key material was never printed. The local key at `/tmp/opencode/myatlas-age.key` still needs offline custody and `shred -u` by the owner.

**Commands used:**

```sh
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'mkdir -p /srv/myatlas/backups && oci os object get --auth instance_principal --bucket-name myatlas-backups --name daily/account_db-20261201T163736Z.dump.age --file /srv/myatlas/backups/account_db-20261201T163736Z.dump.age --output json >/dev/null && stat -c "%a %U:%G %s %n" /srv/myatlas/backups/account_db-20261201T163736Z.dump.age && head -c 21 /srv/myatlas/backups/account_db-20261201T163736Z.dump.age && printf "\n"'
scp -i ~/.ssh/myatlas_prod deploy@145.241.233.195:/srv/myatlas/backups/account_db-20261201T163736Z.dump.age /tmp/opencode/account_db-20261201T163736Z.dump.age
docker version --format '{{.Client.Version}} {{.Server.Version}}'
docker info --format '{{.ServerVersion}}'
PATH="/tmp/opencode/age-pkg/usr/bin:$PATH" age --version
docker run --rm postgis/postgis:18-3.6 postgres --version
PATH="/tmp/opencode/age-pkg/usr/bin:$PATH" STAGING_DIR=/tmp/opencode/myatlas-restore RESTORE_CONTAINER=myatlas-restore-m6-evidence ./scripts/backup/restore-database.sh --dump /tmp/opencode/account_db-20261201T163736Z.dump.age --database account_db --private-key /tmp/opencode/myatlas-age.key
```
