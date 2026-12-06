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

## M7 — Observability, operational runbooks, and security checks

### M7.1 — Verify Docker log rotation and Caddy access logs

**Result:** Accepted. Every running container on both hosts uses `json-file` with `max-size=10m` and `max-file=3`. Caddy access logs are JSON and include request fields such as `remote_ip`, `method`, `uri`, `status`, `duration`, `resp_headers`, and `tls`.

- Instance 1 containers: `account`, `caddy`, `postgres`, and `web` all reported `{"Type":"json-file","Config":{"max-file":"3","max-size":"10m"}}`.
- Instance 2 containers: `atlas`, `media`, and `social` all reported the same log configuration.
- Instance 1 Caddy logs showed JSON access entries, including an HTTP-to-HTTPS `308` and a successful HTTPS `200` for `myatlas.services`.
- Instance 2 was reached from the owner workstation by ProxyJump through instance 1 using the private address `10.0.0.133`; its host key was accepted once with `StrictHostKeyChecking=accept-new`.

**Commands used:**

```sh
ssh -i ~/.ssh/myatlas_prod -o ConnectTimeout=10 deploy@145.241.233.195 'cd /srv/myatlas/app && for id in $(docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production ps -q); do docker inspect --format "{{index .Config.Labels \"com.docker.compose.service\"}} {{json .HostConfig.LogConfig}}" "$id"; done && docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production logs --tail=5 caddy'
ssh -i ~/.ssh/myatlas_prod -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -J deploy@145.241.233.195 deploy@10.0.0.133 'cd /srv/myatlas/app && for id in $(docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production ps -q); do docker inspect --format "{{index .Config.Labels \"com.docker.compose.service\"}} {{json .HostConfig.LogConfig}}" "$id"; done'
```

### M7.2 — Update production inspection commands

**Result:** Accepted. [`observability.md`](observability.md) now has a "Production inspection" section covering container state, logs, disk/resource checks, public request IDs, internal health checks, Caddy JSON logs, and backup timer logs. It states that Actuator is internal-only and blocked by Caddy, and it contains no secret values.

- Public ping checks returned `200` with `X-Request-ID` UUIDs for identity, atlas, media, and social.
- Public `/actuator/health` was checked as a blocked route; the smoke test in M7.3 records the expected `404`.
- Instance 1 account health was verified from the Caddy container with `wget -q -O - http://account:8081/actuator/health`, returning `{"groups":["liveness","readiness"],"status":"UP"}`. The account port is intentionally not published to the host.
- Instance 2 atlas/media/social health checks using `http://10.0.0.133:<port>/actuator/health` returned `200` for ports 8082, 8083, and 8084.

### M7.3 — Smoke test

**Result:** Accepted. Created executable `scripts/ops/smoke-test.sh`; `bash -n` and remote shellcheck passed. Against `https://myatlas.services`, all checks passed with exit `0`.

- `https_root` returned `200`.
- `http_to_https` returned `308` with `Location: https://myatlas.services/`.
- `www_to_apex` returned `301` with `Location: https://myatlas.services/`.
- All four ping endpoints returned `200` with a UUID `X-Request-ID`.
- `/api/v1/unknown` returned `404` with `Content-Type: application/problem+json`.
- `/actuator/health` returned `404`.
- Web root returned `200`.
- Negative tests returned exit `1`: `https://example.invalid` failed 10 checks and `https://myatlas.services/wrong` failed 7 checks.
- The first passing production smoke test occurred at `2026-12-02T14:37:44Z`, but that stable period was invalidated when `/tmp/opencode` was cleared and the hourly evidence log disappeared. A restart at `2026-12-03T14:00:22Z` was also invalidated because the cron `printf` format contained unescaped `%` characters, so no hourly runs executed. A third window starting `2026-12-03T16:32:15Z` reached its final smoke test at `2026-12-04T16:35:03Z`, but hourly checks were missing from `22:17Z` to `09:17Z` because the workstation slept. That window cannot prove continuous checks. The current stable-period start is the instance-side passing smoke test at `2026-12-05T14:19:29Z`.

**Commands used:**

```sh
./scripts/ops/smoke-test.sh https://myatlas.services
./scripts/ops/smoke-test.sh https://example.invalid
./scripts/ops/smoke-test.sh https://myatlas.services/wrong
```

### M7.4 — Public port checker

**Result:** Accepted. Created executable `scripts/ops/check-public-ports.sh`; `bash -n` and remote shellcheck passed. Run from the owner workstation with SSH expected open from the current network, all checks passed with exit `0`.

- Ports `443`, `80`, and `22` were `open` as expected.
- Ports `3000`, `5432`, `8080`, `8081`, `8082`, `8083`, and `8084` were `closed` from the public network.
- The script exits non-zero when any expected-open port is closed or any forbidden port is open.

**Commands used:**

```sh
./scripts/ops/check-public-ports.sh myatlas.services --ssh-expected open
```

### M7.5 — Security checks and HSTS stable period

**Result:** Accepted. The restarted stable period ran from `2026-12-05T15:05:06Z` to the final instance-side smoke run at `2026-12-06T15:30:01Z`–`15:30:03Z`, which exited `0`. HSTS is enabled and verified.

- SSH on both hosts: `permitrootlogin no` and `passwordauthentication no`.
- UFW on instance 1 is active with default incoming deny; allowed inbound rules are SSH only from `85.246.98.74`, HTTP/HTTPS from anywhere, and PostgreSQL `5432` only from instance 2 `10.0.0.133`.
- UFW on instance 2 is active with default incoming deny; allowed inbound rules are SSH from `85.246.98.74` and instance 1 `10.0.0.237`, plus `8082:8084` only from instance 1.
- `DOCKER-USER` on instance 1 accepts `5432` only from `10.0.0.133`, accepts outbound `8082:8084` only to `10.0.0.133`, and drops `5432`, `3000`, `8080`, and `8081:8084`.
- `DOCKER-USER` on instance 2 accepts `8082:8084` only from `10.0.0.237`, accepts outbound `5432` only to `10.0.0.237`, and drops the same forbidden port ranges.
- Public checks: `/actuator/health` returned `404`; `/api/v1/unknown` returned `404 application/problem+json`; TLS issuer is `C=US, O=Let's Encrypt, CN=YE1`, valid `Nov 25 13:48:23 2026 GMT` through `Feb 23 13:48:22 2027 GMT`.
- Pre-HSTS check: `curl -sI https://myatlas.services | grep -i strict-transport-security` printed nothing and exited `1`.
- Stable-period evidence: the minute-17 instance cron ran through the window, and the one-shot final run at `2026-12-06T15:30Z` logged to `/srv/myatlas/smoke-final-instance.log` and passed. The instance cron entries were removed after the final run. The new-window baseline at `2026-12-05T15:05:06Z` passed with exit `0`; prior logs were rotated to `smoke-24h-instance.log.pre-reset-<timestamp>` and `smoke-final-instance.log.pre-reset-<timestamp>`.
- HSTS: added `Strict-Transport-Security "max-age=31536000; includeSubDomains"` to `infra/compose/Caddyfile`, copied it to instance 1, and restarted Caddy. `curl -sSI https://myatlas.services` returned the header. The first attempt used the Caddy v1-style `always` suffix, which Caddy v2 parsed as a search/replace argument; removing `always` fixed it.
- Secrets: `/srv/myatlas/app/infra/compose/.env.production` and `/etc/myatlas/backup.env` are mode `600 deploy:deploy`; `/etc/myatlas/age.pub` is mode `644 root:root`; `.env.production` is git-ignored; no private age key exists on instance 1.
- M7.6 external uptime monitor is **not configured**. The owner chose the instance-side hourly cron instead, as recorded above.

**Commands used:**

```sh
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'sudo sshd -T | grep -E "passwordauthentication|permitrootlogin"; sudo ufw status verbose; sudo iptables -S DOCKER-USER'
ssh -i ~/.ssh/myatlas_prod -J deploy@145.241.233.195 deploy@10.0.0.133 'sudo sshd -T | grep -E "passwordauthentication|permitrootlogin"; sudo ufw status verbose; sudo iptables -S DOCKER-USER'
curl -sS -o /dev/null -w "actuator=%{http_code}\n" https://myatlas.services/actuator/health
curl -sS -D /tmp/opencode/security-unknown-headers -o /tmp/opencode/security-unknown-body -w "unknown_api=%{http_code}\n" https://myatlas.services/api/v1/unknown
openssl s_client -connect myatlas.services:443 -servername myatlas.services </dev/null 2>/dev/null | openssl x509 -noout -issuer -dates
curl -sI https://myatlas.services | grep -i strict-transport-security
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'stat -c "%a %U:%G %n" /srv/myatlas/app/infra/compose/.env.production /etc/myatlas/backup.env /etc/myatlas/age.pub && git -C /srv/myatlas/app check-ignore -v infra/compose/.env.production && test ! -e /etc/myatlas/age.key && printf "no_private_key_on_instance\n"'
```

### M7.6 — Optional uptime monitor

**Result:** Not configured. The owner chose a local hourly cron cadence for the M7.5 stable period instead of an external uptime monitor. The cron entries and log paths are recorded under M7.5.

### M7.7 — Runbook coverage

**Result:** Accepted. The runbook now has the three new M7 failure sections and the existing sections through M7. The "Currently covered" list identifies the owning milestone for each section and explicitly leaves capacity/idle-instance work to M8.2.

- `TLS renewal failure` covers symptoms, certificate/DNS/port/smoke checks, Caddy ACME logs, safe recovery, rate-limit caution, and escalation without deleting `caddy-data`.
- `Disk pressure and Docker cleanup` covers boot versus `/srv/myatlas` volume checks, Docker accounting, log-rotation verification, safe pruning, explicit warnings against removing live volumes, and escalation thresholds.
- `SSH/UFW lockout recovery` covers current owner IP discovery, OCI console connection, preserving HTTP/HTTPS and private VPC rules, testing a second SSH session before removing old rules, OCI security-list placeholders, and post-recovery smoke/port checks.
- Existing owned sections: TLS probe and rollback (M3.3), split deployment (M4.9), Email outage (M5.4), Restore DB/Backup failure/Encryption key loss/Object Storage quota (M6.7).
- M7.2 "Production inspection" is in [`observability.md`](observability.md), as required by M7.2, and is not duplicated in the runbook.
- `git diff --check` passed for the documentation changes.

## M8 — Cost/capacity guardrails and exit checks

### M8.1 — Limits checker

**Result:** Accepted. `scripts/ops/check-limits.sh` ran successfully from OCI Cloud Shell against the real tenancy on `2026-12-05`.

- Validated with `bash -n`, remote `shellcheck`, and fake-OCI fixtures for the passing case plus orphan, paid-shape, storage-cap, and bucket-cap failures.
- The real tenancy run found and fixed two script bugs:
  - `oci os bucket get` rejects comma-separated `--fields`; the working form is repeated flags: `--fields approximateSize --fields approximateCount`.
  - `oci network public-ip list --scope REGION` omits instance 2's ephemeral IP because it is `AVAILABILITY_DOMAIN` scoped and the list is paginated. The script now queries both scopes with `--all` and deduplicates the merged result.

**Command used:**

```sh
~/check-limits.sh --compartment-id "ocid1.compartment.oc1..aaaaaaaan66r2izq4jkjemeopqzja5on2y2gx675pikzx4ptv3sg3ckz7k6a" --availability-domain 'REMC:UK-LONDON-1-AD-1' --namespace-name lrfpukhbmbpq
```

**Output:**

```text
Compartment: ocid1.compartment.oc1..aaaaaaaan66r2izq4jkjemeopqzja5on2y2gx675pikzx4ptv3sg3ckz7k6a
Availability domain: REMC:UK-LONDON-1-AD-1

Instances:
  myatlas-prod-01 shape=VM.Standard.E2.1.Micro state=RUNNING ocpus=1.0 memory_gb=1.0
  myatlas-prod-02 shape=VM.Standard.E2.1.Micro state=RUNNING ocpus=1.0 memory_gb=1.0

Boot volumes:
  myatlas-prod-01 (Boot Volume) size_gb=47 state=AVAILABLE
  myatlas-prod-02 (Boot Volume) size_gb=47 state=AVAILABLE

Block volumes:
  myatlas-data size_gb=50 state=AVAILABLE

Public IPs:
  140.238.94.72 lifetime=EPHEMERAL assigned_entity=ocid1.privateip.oc1.uk-london-1.abwgiljtgzhtgburmoyuqo2p3x7wdrttulyqjsdghqibyikes467sc7ifxvq
  145.241.233.195 lifetime=RESERVED assigned_entity=ocid1.privateip.oc1.uk-london-1.abwgiljtpdnxdga772jovvip6ugsuudramzilfjqo7nlp2rcnvgd4yodye2q
PASS instances: 2/2
PASS instance shapes and state: E2.1.Micro at 1 OCPU / 1 GB, RUNNING
PASS boot volumes: 2/2
PASS block volumes: 1/1
PASS block storage: 144 GB/200 GB
PASS boot volumes: no orphans
PASS reserved public IPs: 1/1
PASS ephemeral public IPs: 1/1
PASS reserved public IPs: attached

Backup bucket: myatlas-backups
Bucket approximate-size bytes: 82030
Bucket approximate-count: 20
PASS bucket usage: 82030/21474836480 bytes

All limit checks passed.
```

### M8.2 — Capacity and idle-reclamation monitoring

**Result:** Accepted. The runbook now has `UK South capacity failure` and `Idle-instance reclamation recovery` sections with symptoms, checks, exact commands, expected output, and escalation.

- Capacity: the A1 shape was unavailable; the plan deliberately uses two `VM.Standard.E2.1.Micro` hosts. If an E2.1.Micro launch fails in one AD, retry the remaining ADs and record the failures. Never upgrade to a paid shape.
- Monitoring: use OCI Console → Compute → Instances → Metrics for CPU, network, and memory. OCI may reclaim Always Free instances based on 7-day low activity; keep the nightly backup, restore evidence, and reserve-IP state current.
- Recovery: recreate instance 1 from its preserved boot volume, reattach `myatlas-data-01`, reassociate the reserved IP, update GoDaddy A records only if the address changed, then rerun the smoke test. Recreate instance 2 from its preserved boot volume and rerun the same verification.
- The runbook sections own the exact recovery commands; this entry records the monitoring decision and links the capacity baseline to the M0.2 Limits/Usage evidence.

### M8.3 — Reserved public IP billing

**Result:** Accepted. The owner confirmed on `2026-12-06` that OCI Billing & Cost Management and the Limits/Usage page show no charge for the reserved public IP. Reserved IP `145.241.233.195` remains attached to instance 1; the ephemeral-IP fallback and GoDaddy DNS update were not needed.

### M8.5 — Roadmap and cross-references

**Result:** Accepted. [`ROADMAP.md`](../ROADMAP.md) §7 now matches the deployed two-host `VM.Standard.E2.1.Micro` AMD64 topology, points to the private backup bucket instead of the Stage 5 media ledger, and explicitly defers the media storage/request-budget exhaustion check to Stage 5. [`observability.md`](observability.md) already contains the production inspection commands from M7.2. [`CONTRIBUTING.md`](../../CONTRIBUTING.md) and [`AGENTS.md`](../../AGENTS.md) now point to [`runbook.md`](runbook.md) for production deployment, recovery, and inspection.

### M8.6 — Reboot recovery

**Result:** Accepted with a timing deviation. Both hosts rebooted, recovered without manual intervention, and passed the smoke test. Instance 2 exceeded the 5-minute expected startup target on two consecutive cold boots.

- Instance 1: system boot `2026-12-05 14:38 UTC`; `findmnt /srv/myatlas` showed `/dev/sdb ext4`; all Compose services reached `healthy`; smoke test passed after about 130 seconds of retrying after SSH returned.
- Instance 2 first reboot: boot `14:43 UTC`; atlas healthy `14:50:05 UTC`; smoke passed after recovery. Second reboot: command issued `14:52:12 UTC`, SSH returned `14:53:30 UTC`, atlas healthy `14:59:59 UTC`, smoke passed `15:00:26 UTC` (494 seconds from reboot). The first run took 467 seconds.
- Deviation: the plan expected the smoke test within 5 minutes; instance 2 took 7–8 minutes on both runs. The acceptance condition still held: the stack recovered without manual intervention and the smoke test passed.
- Cause evidence: the 1 GB host cold-starts three JVMs concurrently. During startup the load average was 10.82, swap in use was 529 MiB, and `AtlasApplication` took 331.6 seconds to start. `dmesg` showed no OOM kill and the containers reported healthy, so this is resource contention rather than a crash loop.
- Caddy reused its persisted certificate and served HTTPS after both reboots; no certificate reissue or manual Compose action was needed.

**Commands used:**

```sh
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'sudo systemctl reboot'
ssh -i ~/.ssh/myatlas_prod -J deploy@145.241.233.195 deploy@10.0.0.133 'sudo systemctl reboot'
ssh -i ~/.ssh/myatlas_prod deploy@145.241.233.195 'findmnt /srv/myatlas; cd /srv/myatlas/app && docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production ps'
ssh -i ~/.ssh/myatlas_prod -J deploy@145.241.233.195 deploy@10.0.0.133 'cd /srv/myatlas/app && docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production ps'
./scripts/ops/smoke-test.sh https://myatlas.services
```

### M8.7 — Operational runbook consolidation

**Result:** Accepted. [`runbook.md`](runbook.md) now starts with a section-ownership table that maps each required procedure to exactly one owning task. Production inspection is explicitly located in [`observability.md`](observability.md) and is not duplicated.

- TLS probe and rollback (M3.3), split deployment and verification (M4.9), email outage (M5.4), restore/backup/encryption/Object Storage (M6.7), TLS renewal/disk pressure/SSH lockout (M7.7), and capacity/idle reclamation (M8.2) each have one owner.
- Added a `Security model` entry stating that `deploy` in the `docker` group is root-equivalent and the `deploy` SSH key is highly privileged.
- Added explicit SSH/UFW check steps before recovery, including current owner-IP discovery, reachability, instance-state confirmation, and non-destructive rule inspection.
- Verified the disk-pressure section includes the boot-time `findmnt /srv/myatlas` check and the SSH/UFW section includes OCI Console console-connection and OCI Cloud Shell recovery commands.

### M8.8 — Final Stage 2 exit-check suite

**Result:** Accepted. HSTS, the post-HSTS smoke test, public port checks, and backup verification passed. The owner approved reusing the last successful M8.1 `check-limits.sh` run and M6.6 restore rehearsal as the final M8.8 evidence because no compute, storage, IP, backup-format, or restore-path change followed those runs; the only production change was the Caddy HSTS header. No claim is made that a new limits or restore run occurred during M8.8.

**HSTS and smoke:**

```text
strict-transport-security: max-age=31536000; includeSubDomains

PASS https_root (200)
PASS http_to_https (308 -> https://myatlas.services/)
PASS www_to_apex (301 -> https://myatlas.services/)
PASS ping_identity (200, X-Request-ID 48eb8ece-f9d3-4fbf-8260-12d406ef4b2b)
PASS ping_atlas (200, X-Request-ID fc30899f-1681-4362-97f9-41132ed9e488)
PASS ping_media (200, X-Request-ID eb491c3c-7ada-4496-ad7a-4ade814b29bb)
PASS ping_social (200, X-Request-ID 3d4af7f0-37fb-4ca4-a7e6-b4bff67cda8a)
PASS unknown_api (404, application/problem+json)
PASS actuator (404)
PASS web_root (200)
All smoke checks passed.
```

**Public ports:**

```text
PASS https port 443 open (expected open)
PASS http port 80 open (expected open)
PASS ssh port 22 open (expected open)
PASS forbidden port 3000 closed (expected closed)
PASS forbidden port 5432 closed (expected closed)
PASS forbidden port 8080 closed (expected closed)
PASS forbidden port 8081 closed (expected closed)
PASS forbidden port 8082 closed (expected closed)
PASS forbidden port 8083 closed (expected closed)
PASS forbidden port 8084 closed (expected closed)
All public port checks passed.
```

**Backup verification:**

```text
object: daily/social_db-20261206T024247Z.dump.age
bytes: 3933
age header ok
```

- `check-limits.sh`: the latest successful run remains the M8.1 output above, which passed all limits checks. A rerun from instance 1 returned `NotAuthorizedOrNotFound` on `list_instances` because the instance-principal dynamic group does not grant compute read access. The owner approved reusing the M8.1 result instead of rerunning from OCI Cloud Shell.
- Restore rehearsal: M6.6 is the last successful restore (`account_db`, `account_service_marker = 1`, Flyway row present). The latest backup object above was downloaded and verified; it was not decrypted for a new rehearsal because the offline `age` private key is not present on the workstation or instance 1. The owner approved reusing the M6.6 rehearsal.

### M8.4 — Stage 2 verification note

**Result:** Accepted. The note records the tenancy/quota baseline, DNS, inventory, first deploy, runtime limits, email, backup/restore evidence, security checks, cost/capacity checks, and the exit-check mapping through M8.8. It also records the reset stable period, HSTS activation, the final M8.8 output, and the owner-approved reuse of the M8.1 limits result and M6.6 restore rehearsal.
