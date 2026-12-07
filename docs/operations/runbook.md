# MyAtlas production runbook

Stage 2 deployment is human-guided. The authoritative task sequence is
`docs/planning/stage-2-deployment-plan.md`; this runbook holds the operational
procedures and recovery steps. Sections are added as milestones complete.

## Section ownership

| Runbook section | Owning task |
| --- | --- |
| TLS probe and rollback | M3.3 |
| Split production deployment: first deploy, update deploy, restart, rollback image tag, cross-host firewall, verification evidence | M4.9 |
| Email outage | M5.4 |
| Restore DB, backup failure, encryption key loss, Object Storage/quota pressure | M6.7 |
| Production inspection | M7.2 in [`observability.md`](observability.md); not duplicated here |
| TLS renewal failure, disk pressure and Docker cleanup, SSH/UFW lockout recovery | M7.7 |
| UK South capacity failure, idle-instance reclamation recovery | M8.2 |
| Security model in the split deployment section | M8.7 |

Every failure and recovery section has symptoms, checks, exact commands, expected output, and escalation. Procedure sections include preconditions, exact commands, expected output, and the rollback or escalation path appropriate to the operation.

## TLS probe and rollback

### Why this procedure exists

A throwaway Caddy container proves that DNS, ports 80/443, and ACME validation
work on instance 1 before the real stack is deployed. It must use the
**Let's Encrypt staging CA**, because staging certificates are untrusted by
browsers but have much higher rate limits. A mistake here therefore cannot
consume the production certificate budget that M4 needs.

Do not issue a production certificate from a probe, and do not repeat the probe
against the production CA.

### Facts this procedure relies on

- The apex `A` and `www` `A` records point to the reserved public IP attached to
  instance 1 (`myatlas-prod-01`). Keep GoDaddy as authoritative DNS; there is no
  Cloudflare proxy and no DNS-01 challenge.
- Caddy is the only public listener: TCP 80 and 443 on instance 1. Postgres,
  web, and the backend ports are restricted by the OCI security list, UFW, and
  the `DOCKER-USER` chain.
- OCI IMDS **v2** `/opc/v2/instance/` does not expose `publicIp`/`privateIp`.
  Use `/opc/v2/vnics/` to confirm the public IP is attached to this instance.
  `curl -4 ifconfig.me` on the host is a secondary check.
- Image tag is pinned to `caddy:2.10.2-alpine`, recorded in ADR-0005. The
  `linux/amd64` digest is captured in M4.1; the probe intentionally uses the tag.
- Probe state is stored in the named volume `caddy-probe-data`. Keep it until
  M4 is healthy, then remove it. Deleting it early discards the ACME account
  and staging certificates.

### Probe procedure (on instance 1)

1. Confirm DNS and that the address is really this host.

   `dig +short A myatlas.services @1.1.1.1`

   `curl -fsS -H "Authorization: Bearer Oracle" http://169.254.169.254/opc/v2/vnics/ | jq '.[] | {nicIndex, privateIp, publicIp, subnetId}'`

   `curl -4 ifconfig.me`

2. Confirm nothing already owns the ports.

   `sudo ss -lntp | grep -E ':(80|443)\b' || true`

   `sudo docker ps -a`

3. Write the staging Caddyfile (the newlines below are file content, not command continuations).

   ```sh
   sudo mkdir -p /srv/myatlas/probe
   sudo tee /srv/myatlas/probe/Caddyfile >/dev/null <<'EOF'
   {
     email {$ACME_EMAIL}
     acme_ca https://acme-staging-v02.api.letsencrypt.org/directory
   }

   myatlas.services {
     respond "myatlas stage 2 tls probe" 200
   }

   www.myatlas.services {
     redir https://myatlas.services{uri} 301
   }
   EOF
   ```

4. Start the probe.

   `sudo docker run -d --name caddy-probe -p 80:80 -p 443:443 -e ACME_EMAIL=<OWNER_EMAIL> -v /srv/myatlas/probe/Caddyfile:/etc/caddy/Caddyfile:ro -v caddy-probe-data:/data caddy:2.10.2-alpine`

5. Watch issuance.

   `sudo docker logs -f caddy-probe`

   Success looks like `new ACME account registered` … `status":"valid"`,
   `authorization finalized`, and `certificate obtained successfully` for both
   `myatlas.services` and `www.myatlas.services`, with
   `issuer":"acme-staging-v02.api.letsencrypt.org-directory"`.

6. Verify from the owner workstation.

   `curl -kI https://myatlas.services`

   `curl -ks https://myatlas.services`

   `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' -I http://myatlas.services`

   `curl -ksS -o /dev/null -w '%{http_code} %{redirect_url}\n' -I https://www.myatlas.services`

   `echo | openssl s_client -connect myatlas.services:443 -servername myatlas.services 2>/dev/null | openssl x509 -noout -issuer`

   | Check | Expected |
   | --- | --- |
   | HTTPS | `200`, body `myatlas stage 2 tls probe` |
   | HTTP | `308 https://myatlas.services/` (Caddy automatic HTTPS redirect) |
   | www | `301 https://myatlas.services/` (explicit `redir`) |
   | Issuer | contains `(STAGING)` / `Let's Encrypt` |

   `-k` is required because staging certificates are not browser-trusted. A
   plain `curl https://...` failing on certificate verification is expected and
   is itself evidence that staging, not production, was used.

7. Stop the container but keep its data.

   `sudo docker stop caddy-probe`

   `sudo docker rm caddy-probe`

   `sudo docker volume inspect caddy-probe-data --format '{{.Name}} {{.Mountpoint}}'`

### Why `tls-alpn-01` appears in the logs

Caddy prefers the `tls-alpn-01` challenge when port 443 is reachable, and falls
back to HTTP-01 on port 80. The observed probe used `tls-alpn-01`
(`served key authentication certificate` on `:443`). This means both the public
DNS records and inbound 443 must work — checking only port 80 is not enough.
The HTTP 308 redirect still requires port 80.

The `alt-svc: h3` response header is Caddy advertising HTTP/3 on UDP 443. The
OCI security list intentionally does not open UDP 443 in Stage 2, so external
HTTP/3 is not expected; the header is harmless.

The `Caddyfile input is not formatted; run 'caddy fmt --overwrite'` warning is
cosmetic indentation only and does not affect behavior.

### Rate-limit handling

Production Let's Encrypt limits include roughly 50 certificates per registered
domain per week and only 5 duplicate certificates per week for the same set of
hostnames, plus per-account order and failed-authorization limits. Staging has
much higher limits and is the only CA this probe is allowed to use.

If an ACME limit is hit:

1. Stop probing. Do not switch the probe to the production CA to "test again".
2. Wait for the applicable window to reset.
3. Let M4 issue the real certificate once, with the final Caddyfile.

Because this probe used staging, a limit hit here should not affect the
production issuance in M4.

### Rollback

1. Stop and remove the probe container (`sudo docker stop caddy-probe`, then
   `sudo docker rm caddy-probe`). Keep `caddy-probe-data` until M4 is healthy.
2. If DNS was changed for the probe, restore the baseline A/CNAME records
   captured in M0.3 in GoDaddy.
3. Confirm propagation outside the host with
   `dig +short A myatlas.services @1.1.1.1` and the equivalent `www` query.
4. If ACME validation stalls, work through the chain in order: DNS at
   `1.1.1.1` → reserved IP attached to instance 1 → OCI security list 80/443 →
   UFW allow rules → `DOCKER-USER` chain → outbound 443 to the ACME CA.
5. If port 22 access is affected while fixing firewall rules, keep the OCI
   Cloud Shell session open and use the SSH recovery path rather than closing
   the existing session.

Record the commands and their outputs in
`docs/operations/stage-2-verification.md` as evidence for M3.2 and M3.3.

## TLS renewal failure

Caddy manages the public certificates for `myatlas.services` and
`www.myatlas.services` through ACME and stores them in the `caddy-data` volume.
The current certificates are valid through February 2027, but a renewal failure
still needs action before expiry.

### Symptoms

- Browsers or the smoke test report a certificate warning or expiry.
- `openssl s_client` shows an expired or soon-to-expire certificate.
- Caddy logs contain ACME, challenge, authorization, or certificate errors.

### Checks

1. Inspect both certificates from the owner workstation:

   ```sh
   openssl s_client -connect myatlas.services:443 -servername myatlas.services </dev/null 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName
   openssl s_client -connect myatlas.services:443 -servername www.myatlas.services </dev/null 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName
   ```

   Expected: Let's Encrypt issuer, separate apex and `www` certificates with the
   matching SAN, and `notAfter` in the future.
2. Confirm DNS still points at the reserved public IP:

   ```sh
   dig +short @1.1.1.1 myatlas.services A
   dig +short @1.1.1.1 www.myatlas.services A
   ```

   Expected: both return `145.241.233.195`.
3. Confirm the public edge is reachable from outside:

   ```sh
   ./scripts/ops/check-public-ports.sh myatlas.services --ssh-expected open
   ./scripts/ops/smoke-test.sh https://myatlas.services
   ```

4. Inspect recent Caddy ACME activity on instance 1:

   ```sh
   cd /srv/myatlas/app
   docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production logs --since 24h caddy | grep -Ei 'acme|challenge|certificate|tls|error'
   ```

5. Check Let's Encrypt rate-limit status before retrying repeatedly. Do not loop
   certificate requests while troubleshooting.

### Recovery

1. Fix DNS, security-list, UFW, or `DOCKER-USER` problems using the chain in
   "TLS probe and rollback". Do not remove the Caddy data volume or existing
   certificates.
2. If production ACME retries are rate-limited, validate the challenge flow
   with the staging ACME endpoint in a temporary probe as described in
   "TLS probe and rollback". Do not point production Caddy at staging, and do
   not repeatedly request production certificates while troubleshooting.
3. If Caddy is running but has not retried, restart only Caddy:

   ```sh
   cd /srv/myatlas/app
   docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production restart caddy
   ```

4. Re-run both `openssl` checks and the smoke test. Record the certificate dates
   and Caddy log excerpt in `docs/operations/stage-2-verification.md`.

### Escalation

If the certificate is within 7 days of expiry and renewal still fails, escalate
to the owner with the DNS answer, public-port result, Caddy error excerpt, and
Let's Encrypt rate-limit status. Do not disable TLS, serve HTTP-only, or delete
`caddy-data` as a workaround.

## Split production deployment (M4)

Instance 1 owns Postgres, account, web, and the public Caddy edge. Instance 2
owns atlas, media, and social; those ports are private and reachable only from
instance 1's Caddy over the OCI private network. The authoritative task order is
`docs/planning/stage-2-deployment-plan.md`; this section holds the repeatable
operational path and the fixes found during the first deploy.

#### Security model

`deploy` is in the `docker` group on both hosts. Docker group membership is
root-equivalent: a member can run containers with host mounts, privileged
options, or host networking and can therefore become root. The `deploy` SSH
private key is therefore highly privileged and must stay mode `600` in offline
or protected custody, never be pasted into tickets or chat, and never be copied
to a host. Use the key only from the owner workstation, keep `sudo` commands
explicit in the runbook, and treat any exposure as a host-compromise incident.

All five service images are pinned by `IMAGE_TAG` in `.env.production`. Caddy and
PostGIS are pinned by digest in the Compose files. Pulling those dependencies by
tag does not make a platform digest addressable locally, so pull the digest
explicitly after loading the service images:

`docker pull caddy@sha256:<CADDY_AMD64_DIGEST>`

`docker pull postgis/postgis@sha256:<POSTGIS_AMD64_DIGEST>`

#### First deploy

Build for `linux/amd64` on the workstation, then save and load the backend
bundle on both hosts. If instance 1 has no SSH key for instance 2, copy directly
from the workstation to instance 2's public IP instead of hopping through
instance 1.

`docker buildx build --platform linux/amd64 -t myatlas/account:$IMAGE_TAG ./services/account`

`docker buildx build --platform linux/amd64 -t myatlas/atlas:$IMAGE_TAG ./services/atlas`

`docker buildx build --platform linux/amd64 -t myatlas/media:$IMAGE_TAG ./services/media`

`docker buildx build --platform linux/amd64 -t myatlas/social:$IMAGE_TAG ./services/social`

`docker buildx build --platform linux/amd64 -t myatlas/web:$IMAGE_TAG ./apps/web`

`docker save myatlas/account:$IMAGE_TAG myatlas/atlas:$IMAGE_TAG myatlas/media:$IMAGE_TAG myatlas/social:$IMAGE_TAG | gzip > /tmp/myatlas-backend-$IMAGE_TAG.tar.gz`

`scp -i ~/.ssh/myatlas_prod /tmp/myatlas-backend-$IMAGE_TAG.tar.gz deploy@<INSTANCE1_PUBLIC_IP>:/srv/myatlas/app/`

`scp -i ~/.ssh/myatlas_prod /tmp/myatlas-backend-$IMAGE_TAG.tar.gz deploy@<INSTANCE2_PUBLIC_IP>:/srv/myatlas/app/`

On each host:

`cd /srv/myatlas/app`

`docker load -i myatlas-backend-$IMAGE_TAG.tar.gz`

Use `docker image inspect --format '{{.Architecture}}' myatlas/account:$IMAGE_TAG`
to confirm `amd64`.

##### Start order

Instance 1, with Caddy last so ACME sees a complete backend:

`cd /srv/myatlas/app`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production up -d --wait postgres`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production up -d --wait account`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production up -d --wait web`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production up -d --wait caddy`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production ps`

Instance 2:

`cd /srv/myatlas/app`

`docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production up -d --wait --wait-timeout 600`

`docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production ps`

Do not publish instance 2's ports publicly. Instance 1's Caddy reaches them at
`<INSTANCE2_PRIVATE_IP>:8082` through `:8084`.

#### Auto deploy (merge to `main`)

`.github/workflows/publish-images.yml` builds and pushes linux/amd64 images to GHCR on every push to `main` (and on manual `workflow_dispatch`):
`ghcr.io/ricardoliveira5ro/myatlas/{account,atlas,media,social,web}` tagged `main` and immutable `sha-<commit>`.

Each host runs a pull-based rollout timer (no inbound SSH from GitHub, no instance1->instance2 SSH key):
`myatlas-rollout@instance1.timer` on instance 1 and `myatlas-rollout@instance2.timer` on instance 2. The timer runs `/usr/local/bin/myatlas-rollout <role> main`, which pulls only that host's app images, updates `IMAGE_REGISTRY`/`IMAGE_TAG` in the env file, runs `docker compose up -d --wait --wait-timeout 600`, and runs a host-scoped smoke test (`SMOKE_SCOPE=instance1` checks identity/web/redirects; `SMOKE_SCOPE=instance2` checks atlas/media/social). Instance 2's Java services can take several minutes to start together, so its healthchecks use a 5-minute grace period.

One-time host setup (after merging this change):

`sudo install -m 0755 /srv/myatlas/app/scripts/deploy/rollout.sh /usr/local/bin/myatlas-rollout`

`sudo install -m 0644 /srv/myatlas/app/infra/systemd/myatlas-rollout.service /etc/systemd/system/myatlas-rollout@.service`

`sudo install -m 0644 /srv/myatlas/app/infra/systemd/myatlas-rollout.timer /etc/systemd/system/myatlas-rollout@.timer`

`sudo install -D -m 0755 <PATH_TO_REPO>/scripts/ops/smoke-test.sh /srv/myatlas/bin/smoke-test.sh`

`sudo systemctl daemon-reload`

Instance 1: `sudo systemctl enable --now myatlas-rollout@instance1.timer`

Instance 2: `sudo systemctl enable --now myatlas-rollout@instance2.timer`

Check status/logs:

`systemctl list-timers --all | grep myatlas-rollout`

`sudo journalctl -u myatlas-rollout@instance1.service -n 100 --no-pager`

Manual rollout / redeploy:

`sudo /usr/local/bin/myatlas-rollout instance1 main`  (or a specific `sha-<commit>`)

`sudo /usr/local/bin/myatlas-rollout instance2 main`

Pause auto deploy: `sudo systemctl disable --now myatlas-rollout@instance1.timer` (and instance2).

#### Manual image deploy (fallback)

Use this only when auto-deploy is paused or GHCR is unavailable. Prefer immutable `sha-<commit>` tags.

`export IMAGE_TAG=<TAG>`

`export IMAGE_REGISTRY=ghcr.io/ricardoliveira5ro/myatlas`

On each host, after the image exists in GHCR:

`cd /srv/myatlas/app && sudo /usr/local/bin/myatlas-rollout instance1 <TAG>`

`cd /srv/myatlas/app && sudo /usr/local/bin/myatlas-rollout instance2 <TAG>`

#### Restart

Restart one service without disturbing its neighbours:

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production restart account`

`docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production restart atlas`

#### Rollback image tag

Roll back by deploying a previous immutable tag (preferred) or the prior known-good `sha-<commit>`:

`sudo /usr/local/bin/myatlas-rollout instance1 <PREVIOUS_TAG>`

`sudo /usr/local/bin/myatlas-rollout instance2 <PREVIOUS_TAG>`

If GHCR is unavailable, load a previously saved local bundle and set `IMAGE_TAG`/`IMAGE_REGISTRY` in both `.env.production` files, then recreate affected services:

`docker load -i /srv/myatlas/app/myatlas-backend-<PREVIOUS_TAG>.tar.gz`

`docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production up -d --force-recreate --no-deps account web`

`docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production up -d --force-recreate --no-deps atlas media social`

Caddy and Postgres remain pinned by digest unless their Compose digests are
changed deliberately. Never source `.env.production` wholesale; read individual
values with `sed` when a script needs one.

#### Cross-host firewall

`DOCKER-USER` is evaluated for forwarded container traffic. Generic destination
port drops therefore also block legitimate traffic between the two hosts. The
host-side firewall script is
`/usr/local/sbin/myatlas-docker-firewall.sh`, run by
`myatlas-docker-firewall.service`.

On instance 1, allow outbound Caddy → instance 2 before the `8081:8084` DROP:

`iptables -A DOCKER-USER -p tcp -d <INSTANCE2_PRIVATE_IP> --dport 8082:8084 -j ACCEPT`

On instance 2, allow outbound backend → instance 1 Postgres before the `5432`
DROP:

`iptables -A DOCKER-USER -p tcp -d <INSTANCE1_PRIVATE_IP> --dport 5432 -j ACCEPT`

After editing the script:

`sudo systemctl daemon-reload`

`sudo systemctl restart myatlas-docker-firewall`

`sudo iptables -S DOCKER-USER`

Keep an OCI Cloud Shell session open while changing firewall rules in case SSH
is interrupted.

#### First-deploy findings

- Spring Boot 4 jars no longer contain `org.springframework.boot.loader.launch.JarLauncher`. The four Java Dockerfiles must use `java -jar /app/<service>-0.0.1-SNAPSHOT.jar`; the Spring Boot 3 entrypoint fails with `ClassNotFoundException`.
- The generic `DOCKER-USER` drops above caused `502` through Caddy and Flyway `Connect timed out` on instance 2 until the destination-scoped ACCEPT rules were added.
- The first identity ping after an idle period timed out once; the next three rounds passed in `0.15s`–`1.75s` with `X-Request-ID`. Investigate if it recurs rather than treating it as a routing fault.

#### Verification evidence (M4.6–M4.8)

- Public: HTTPS root `200`, HTTP root `308 https://myatlas.services/`, `www` `301 https://myatlas.services/`.
- Pings: all four `/api/v1/{identity,atlas,media,social}/ping` returned `200` with `X-Request-ID`.
- Negative cases: unknown API `404` with `application/problem+json`; `/actuator/health` `404`.
- Flyway: `V1` / `baseline` / `success = t` present in `account_db`, `atlas_db`, `media_db`, and `social_db`.
- Certificates: real issuer `acme-v02.api.letsencrypt.org-directory` for apex and `www`.
- Limits: caddy `64m`, web `224m`, account `352m`, postgres `352m` on instance 1; atlas `352m`, media `288m`, social `224m` on instance 2.
- Heap: account/atlas `-Xmx176m`, media `-Xmx144m`, social `-Xmx112m`, all with `-XX:MaxMetaspaceSize=96m`.
- Database: `max_connections = 40`, five idle JDBC connections per database.
- Hosts: about `492Mi` / `415Mi` available memory and `1.5Gi` / `1.3Gi` swap free on instances 1 and 2 respectively.
- Secrets: `.env.production` is mode `600`, owned by `deploy`, ignored by git, untracked, and identical on both hosts.

## Email outage

Resend is an external dependency. Stage 2 uses it only for the M5.3 test email through HTTPS/443; OCI Email Delivery is not a fallback because Always Free shows 0/day.

### Symptoms

- `send-test-email.sh` returns a non-2xx response: `401` (bad key), `400` (invalid request), `429` (rate limit), or `5xx` (Resend-side failure).
- The expected test email does not arrive. In Stage 3 this means verification emails are degraded.

### Checks

1. Check the Resend status page linked from the dashboard. Confirm the domain status is `verified`, not `partially_verified` or `temporary_failure`.
2. Confirm public DNS from instance 1:

   ```sh
   dig +short @1.1.1.1 send.myatlas.services CNAME
   dig +short @1.1.1.1 send.myatlas.services MX
   dig +short @1.1.1.1 resend._domainkey.myatlas.services TXT
   dig +short @1.1.1.1 _dmarc.myatlas.services TXT
   ```

   Expected: CNAME `send.forge.rmta.net.`, MX `10 feedback.forge.rmta.net.`, the DKIM TXT shown in Resend, and DMARC at `p=none` with the owner's `rua`.
3. Confirm the key line exists without printing it:

   ```sh
   cd /srv/myatlas/app
   grep -q '^RESEND_API_KEY=' infra/compose/.env.production && printf 'key line present\n'
   ```

4. Retest without exposing the key in arguments, traces, or logs:

   ```sh
   RESEND_API_KEY="$(sed -n "s/^RESEND_API_KEY=//p" infra/compose/.env.production)" ./scripts/ops/send-test-email.sh <OWNER_EMAIL>
   unset RESEND_API_KEY
   ```

5. For Stage 3 services, inspect application logs for safe error codes only. Never log `RESEND_API_KEY` or Authorization headers.

### Key rotation

If the key is exposed, revoke it in Resend, generate a replacement, update only the `RESEND_API_KEY=` line in `/srv/myatlas/app/infra/compose/.env.production` (mode `600`, owned by `deploy`, git-ignored), then rerun the test. Do not paste keys into tickets or chat.

### Escalation

If DNS and the key are correct but delivery still fails, check Resend status and the Free quota (100/day, 3,000/month), then report degraded verification to the owner. Do not fall back to SMTP/25 or OCI Email Delivery.

## Restore DB

### Symptoms

- A production database needs point-in-time recovery, a marker/Flyway check fails, or a deploy must be verified from a known-good dump.
- The latest backup upload succeeded but the restore rehearsal has not been run for the selected object.

### Checks

1. On instance 1 as `deploy`, list daily objects and verify the selected age header:

   ```sh
   cd /srv/myatlas/app
   env BACKUP_BUCKET=myatlas-backups OCI_CLI_AUTH=instance_principal OCI_CLI_REGION=uk-london-1 OCI_CLI_NAMESPACE=lrfpukhbmbpq ./scripts/backup/verify-backup.sh
   oci os object list --auth instance_principal --bucket-name myatlas-backups --prefix daily/ --output json | jq -r '.data[] | [.name, (.size // ."size-in-bytes")] | @tsv'
   ```

   Expected: non-empty `daily/<database>-<timestamp>.dump.age` objects and `age header ok`.
2. On instance 1, download the chosen object without reading the private key:

   ```sh
   mkdir -p /srv/myatlas/backups
   oci os object get --auth instance_principal --bucket-name myatlas-backups --name daily/<object> --file /srv/myatlas/backups/<file> --output json >/dev/null
   head -c 21 /srv/myatlas/backups/<file>
   ```

   Expected: `age-encryption.org/v1`.
3. On the owner workstation, confirm Docker, the pinned image, and `age`, then copy the dump:

   ```sh
   docker version
   docker info
   age --version
   docker run --rm postgis/postgis:18-3.6 postgres --version
   scp -i <SSH_PRIVATE_KEY_PATH> deploy@myatlas.services:/srv/myatlas/backups/<file> .
   ```

   Expected: Docker server is available, `age` is installed, PostGIS reports PostgreSQL 18, and the copy completes.
4. Restore into a clean local container using the offline private key:

   ```sh
   ./scripts/backup/restore-database.sh --dump "./<file>" --database <database> --private-key <AGE_PRIVATE_KEY_PATH>
   ```

   Expected for `account_db`: `restore verification ok`, `account_service_marker count: 1`, and a successful `flyway_schema_history` row such as `1|1|baseline|t`. No `role ... does not exist` error should appear. The script removes its temporary container and files on exit.

### Escalation

If the header check, download, or restore fails, preserve the object name and journal output, do not modify production, and report the failure with the restore timestamp. The RTO target is 1 day; escalate immediately if the selected dump cannot be restored within that window.

## Backup failure

### Symptoms

- `myatlas-backup.timer` is inactive or has no next run.
- `journalctl -u myatlas-backup.service` shows a failed run or missing daily objects.
- `verify-backup.sh` reports no objects, an empty object, or an age header failure.

### Checks

1. Check timer state:

   ```sh
   systemctl is-enabled myatlas-backup.timer
   systemctl is-active myatlas-backup.timer
   systemctl list-timers myatlas-backup.timer --no-pager
   ```

   Expected: `enabled`, `active`, and a future `myatlas-backup.timer` line.
2. Inspect the last run:

   ```sh
   sudo journalctl -u myatlas-backup.service -n 50 --no-pager
   ```

   Expected: one line per database (`account_db -> daily/...`, etc.), four OCI uploads, and `Finished myatlas-backup.service`.
3. Verify the current backup and configuration without printing secrets:

   ```sh
   cd /srv/myatlas/app
   env BACKUP_BUCKET=myatlas-backups OCI_CLI_AUTH=instance_principal OCI_CLI_REGION=uk-london-1 OCI_CLI_NAMESPACE=lrfpukhbmbpq ./scripts/backup/verify-backup.sh
   stat -c '%a %U:%G %n' /etc/myatlas/backup.env /etc/myatlas/age.pub
   grep -q '^AGE_PUBLIC_KEY=' /etc/myatlas/backup.env && printf 'age public key line present\n'
   ```

   Expected: `backup.env` is `600 deploy:deploy`, `age.pub` is `644 root:root`, and verification prints `age header ok`.
4. If the unit files were changed, verify them before reinstalling:

   ```sh
   systemd-analyze verify /etc/systemd/system/myatlas-backup.service /etc/systemd/system/myatlas-backup.timer
   sudo systemctl daemon-reload
   sudo systemctl restart myatlas-backup.timer
   sudo systemctl start myatlas-backup.service
   ```

### Escalation

If `pg_dump` reports a missing role, confirm `POSTGRES_ADMIN_USER` in `backup.env` matches the compose database user. If OCI returns authorization errors, recheck dynamic-group membership and `myatlas-backup-policy`; do not add broader statements without owner approval. Never paste keys, etags, or full object payloads into tickets; object names and exit codes are sufficient.

## Encryption key loss

### Symptoms

- The offline `age` private key is lost, unreadable, or exposed.
- Existing `.dump.age` objects cannot be decrypted.

### Checks

1. Confirm only the public key exists on the instance:

   ```sh
   stat -c '%a %U:%G %n' /etc/myatlas/age.pub
   test ! -e /etc/myatlas/age.key && printf 'no private key on instance\n'
   grep -q '^AGE_PUBLIC_KEY=' /etc/myatlas/backup.env && printf 'age public key line present\n'
   ```

   Expected: `644 root:root`, `no private key on instance`, and `age public key line present`.
2. Confirm the offline private key path on the owner workstation without printing its contents:

   ```sh
   stat -c '%a %U:%G %n' <AGE_PRIVATE_KEY_PATH>
   ```

   Expected: a mode `600` file in offline custody.

### Recovery

Losing the offline private key makes all existing backups unrecoverable. Do not attempt to decrypt them with a newly generated key. If the key is lost or exposed, generate a new pair in offline custody, install only the new public key, update `AGE_PUBLIC_KEY` in `/etc/myatlas/backup.env`, and take a fresh backup:

```sh
age-keygen -o <NEW_PRIVATE_KEY_PATH> 2> <NEW_PUBLIC_KEY_PATH>
sudo install -o root -g root -m 644 <NEW_PUBLIC_KEY_PATH> /etc/myatlas/age.pub
sudo systemctl start myatlas-backup.service
sudo journalctl -u myatlas-backup.service -n 50 --no-pager
```

Then run "Backup failure" checks and a fresh "Restore DB" rehearsal against the new object. Destroy or securely archive the exposed old key pair only after the owner confirms custody.

### Escalation

Report key loss immediately as a loss-of-backups incident. The RPO/RTO values in ADR-0007 do not apply until a new verified backup exists.

## Object Storage/quota pressure

### Symptoms

- OCI uploads fail with quota or object-limit errors.
- Bucket usage grows without older objects disappearing.
- `verify-backup.sh` returns an unexpectedly old object.

### Checks

1. List daily and weekly object counts and sizes:

   ```sh
   oci os object list --auth instance_principal --bucket-name myatlas-backups --prefix daily/ --output json | jq -r '.data[] | [.name, (.size // ."size-in-bytes")] | @tsv'
   oci os object list --auth instance_principal --bucket-name myatlas-backups --prefix weekly/ --output json | jq -r '.data[] | [.name, (.size // ."size-in-bytes")] | @tsv'
   ```

   Expected: up to 7 daily objects and up to 4 weekly objects in a 28-day window.
2. Check lifecycle rules:

   ```sh
   oci os object-lifecycle-policy get --bucket-name myatlas-backups --output json | jq -r '.data.items[] | [.name,.target,."time-amount",."time-unit"] | @tsv'
   oci os object-lifecycle-policy get --bucket-name myatlas-backups --output json | jq -r '.data.items[]."object-name-filter"."inclusion-prefixes"[]'
   ```

   Expected: `delete-daily-after-7-days` (`7`, `DAYS`, `daily/`) and `delete-weekly-after-28-days` (`28`, `DAYS`, `weekly/`).
3. Check bucket size and object count:

   ```sh
   oci os bucket get --bucket-name myatlas-backups --fields approximateSize,approximateCount --output json | jq -r '.data | [."approximate-size", ."approximate-count"] | @tsv'
   ```

   If the instance principal cannot read bucket metadata, run the same command
   from OCI Cloud Shell with a profile that can read the bucket. Expected:
   `approximate-size` in bytes is below `20 * 1024^3` (21,474,836,480 bytes).
4. Check instance staging disk:

   ```sh
   df -h /srv/myatlas/backups /var/tmp
   ```

   Expected: adequate free space; staging cleanup removes files older than 2 days after successful uploads.

### Escalation

Stop non-essential uploads. In Stage 2 the nightly backups are essential; in Stage 5, pause media uploads. Do not delete recent backups or broaden lifecycle rules without owner approval. If quota is exhausted, confirm the newest verified restore point first, then escalate to the owner for a temporary retention change or quota increase.

## Disk pressure and Docker cleanup

Instance 1 runs the OS and Docker images on the boot volume (`/dev/sda1`) and
`/srv/myatlas` on a separate block volume (`/dev/sdb`). `/srv/myatlas/backups`
is on the `/srv/myatlas` volume, not a separate mount. Docker log rotation is
configured at `max-size=10m` and `max-file=3`; do not treat log growth as the
first explanation without checking.

### Symptoms

- `df` reports high use on `/` or `/srv/myatlas`.
- Container starts, image pulls, builds, or deploys fail with "no space left on
  device".
- `/srv/myatlas/backups` fills during staging.
- Docker reports large reclaimable image or build-cache size.

### Checks

1. Check free space and the filesystem layout:

   ```sh
   df -h / /srv/myatlas /var/lib/docker /srv/myatlas/backups
   findmnt /srv/myatlas
   ```

   Expected: the boot-time mount check shows `/srv/myatlas` on the separate
   block volume (`/dev/sdb`, `ext4`), and the mount has adequate free space for
   images, deployment artifacts, and backup staging.
2. Check Docker's own accounting:

   ```sh
   docker system df -v
   docker image ls
   docker volume ls
   ```

3. Confirm log rotation is still applied to every running container:

   ```sh
   cd /srv/myatlas/app
   for id in $(docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production ps -q); do docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}} {{json .HostConfig.LogConfig}}' "$id"; done
   ```

   Expected: `json-file` with `max-size=10m` and `max-file=3`.
4. Check journal and staging usage:

   ```sh
   sudo journalctl --disk-usage
   du -sh /srv/myatlas/backups /srv/myatlas/app 2>/dev/null
   ```

### Cleanup

1. Remove dangling images and unused build cache only after confirming no deploy
   or backup is running:

   ```sh
   docker image prune
   docker builder prune
   ```

2. If broader `docker system prune` guidance is needed, run it only without
   `--volumes` and only after confirming no stopped container, image, or network
   is needed for rollback. Do **not** run `docker system prune --volumes`,
   `docker volume prune`, or `docker system prune -a` as routine cleanup. The
   Caddy, Postgres, and application volumes hold live or recovery-critical data.
3. If journald is large, retain at least 7 days and vacuum only older entries:

   ```sh
   sudo journalctl --vacuum-time=7d
   ```

4. Recheck `df -h` and `docker system df` after cleanup.

### Escalation

If `/srv/myatlas` is above 85% or the boot volume is above 85% after safe
cleanup, stop deploying and escalate to the owner. Do not delete volumes,
databases, recent backups, or the latest verified restore point to make space.

## SSH/UFW lockout recovery

A workstation IP change or firewall edit can lock out SSH while the service
stays up. Never close the last working SSH session until a second session has
been tested successfully.

### Symptoms

- SSH times out or is refused from the owner workstation.
- UFW or OCI security lists no longer include the current owner IP.
- Instance 2 is unreachable through instance 1's private network path.

### Checks

1. From the owner workstation, confirm the current public egress IP and TCP
   reachability:

   ```sh
   curl -4 ifconfig.me
   nc -vz -w 5 145.241.233.195 22
   ```

   Expected: the IP differs from the UFW/security-list allow rule, or TCP `22`
   times out or is refused.
2. In the OCI Console, confirm `myatlas-prod-01` and `myatlas-prod-02` are
   `RUNNING`. A stopped or terminated instance is an instance-recovery problem,
   not an SSH lockout.
3. Keep an existing session open if one is still available, and inspect the
   active rules without flushing them:

   ```sh
   sudo ufw status numbered
   sudo iptables -S DOCKER-USER
   ```

   Expected: the missing current owner IP or a stale rule is visible. Do not
   run `ufw reset`, flush `DOCKER-USER`, or delete the last working SSH rule.

### Recovery

#### Context 1 — Discover the owner IP on the owner workstation

Run this on the owner workstation, not on either host and not in OCI Cloud
Shell. The hosts and Cloud Shell return their own egress IPs:

```sh
curl -4 ifconfig.me
```

Record the output as `<OWNER_IP>`. Never use the OCI Cloud Shell egress IP for
the SSH allow rule.

#### Context 2 — Restore access from the OCI Console and OCI Cloud Shell

1. Open the OCI Console and use the instance console connection:
   `Compute` → `Instances` → `myatlas-prod-01` → `Console connection` →
   `Create local connection`. This path does not depend on SSH, UFW, or
   `DOCKER-USER`.
2. In the console session, allow SSH from the workstation-discovered
   `<OWNER_IP>` and inspect the rule numbers:

   ```sh
   sudo ufw allow from <OWNER_IP> to any port 22 proto tcp
   sudo ufw status numbered
   ```

3. Keep the console session open. From the owner workstation, test a new SSH
   session before any other change:

   ```sh
   ssh -i <SSH_PRIVATE_KEY_PATH> deploy@<RESERVED_PUBLIC_IP> 'hostname'
   ```

   Record that this second-terminal login succeeds after the rule change. Only
   then delete a stale owner-IP rule. Preserve the existing HTTP/HTTPS rules and
   the VCN-internal PostgreSQL and `8082:8084` rules.
4. If the OCI security list also needs correction, run the CLI update in OCI
   Cloud Shell. Use the workstation result as `<OWNER_IP>/32` and preserve the
   existing `80`/`443` and VCN-internal `5432` rules; dropping the `5432` rule
   breaks instance 2. Capture the current rules first:

   ```sh
   oci network security-list get --security-list-id <PUBLIC_SECURITY_LIST_OCID> --output json > security-list-before.json
   ```

5. Write the replacement ingress rules. Replace `<OWNER_IP>`,
   `<INST1_PRIVATE_IP>`, and `<INST2_PRIVATE_IP>` with the existing values:

   ```sh
   cat > /tmp/myatlas-ingress.json <<'EOF'
   [
     {"source":"<OWNER_IP>/32","protocol":"6","tcpOptions":{"destinationPortRange":{"min":22,"max":22}}},
     {"source":"0.0.0.0/0","protocol":"6","tcpOptions":{"destinationPortRange":{"min":80,"max":80}}},
     {"source":"0.0.0.0/0","protocol":"6","tcpOptions":{"destinationPortRange":{"min":443,"max":443}}},
     {"source":"<INST2_PRIVATE_IP>/32","protocol":"6","tcpOptions":{"destinationPortRange":{"min":5432,"max":5432}}},
     {"source":"<INST1_PRIVATE_IP>/32","protocol":"6","tcpOptions":{"destinationPortRange":{"min":22,"max":22}}},
     {"source":"<INST1_PRIVATE_IP>/32","protocol":"6","tcpOptions":{"destinationPortRange":{"min":8082,"max":8084}}}
   ]
   EOF
   oci network security-list update --security-list-id <PUBLIC_SECURITY_LIST_OCID> --ingress-security-rules file:///tmp/myatlas-ingress.json
   ```

6. From the owner workstation, re-test SSH and record the successful
   second-terminal login before making any other change:

   ```sh
   ssh -i <SSH_PRIVATE_KEY_PATH> deploy@<RESERVED_PUBLIC_IP> 'hostname'
   ```

7. If instance 2 is affected, repeat the console recovery on instance 2 and
   preserve SSH from instance 1 `10.0.0.237`, plus `8082:8084` only from
   `10.0.0.237`.
8. After SSH works from the second terminal, verify the public surface and
   internal path:

   ```sh
   ./scripts/ops/check-public-ports.sh myatlas.services --ssh-expected open
   ./scripts/ops/smoke-test.sh https://myatlas.services
   ```

### Escalation

If the OCI console connection also fails, escalate to the owner with the
instance OCID, current owner IP, last working SSH command, and the exact UFW or
security-list change. Do not disable UFW permanently or open unrestricted
SSH/database/application ports to restore access.

## UK South capacity failure

The tenancy is home-region UK South with three availability domains. The A1
shape was unavailable, so the plan deliberately uses two
`VM.Standard.E2.1.Micro` hosts. If an E2.1.Micro launch fails in one AD, retry
the other two ADs. Never upgrade to a paid shape.

### Symptoms

- `oci compute instance launch` returns `Out of host capacity`,
  `InternalError`, or a capacity message for an E2.1.Micro shape.
- An instance stays in `PROVISIONING` or fails before `RUNNING`.
- A1 capacity is retried even though the plan does not use A1.

### Checks

1. List the three availability domains and the current instances:

   ```sh
   oci iam availability-domain list --compartment-id <TENANCY_OCID> --query 'data[].name' --output table
   oci compute instance list --compartment-id <COMPARTMENT_OCID> --query 'data[].{name:"display-name",state:"lifecycle-state",ad:"availability-domain",shape:shape}' --output table
   ```

   Expected: three AD names and the existing `myatlas-prod-01` and
   `myatlas-prod-02` instances, or only the missing host if a launch failed.
2. Read the launch error before retrying. `Out of host capacity` is an AD
   capacity failure. `LimitExceeded` or a quota message means the limits
   baseline changed; stop and compare the Limits/Usage page with the M0.2
   baseline.
3. Retry the failed host in each remaining AD with the same M1.3 launch
   command:

   ```sh
   oci compute instance launch \
     --compartment-id <COMPARTMENT_OCID> \
     --availability-domain <AD_NAME_TO_TRY> \
     --shape VM.Standard.E2.1.Micro \
     --image-id <UBUNTU_24_04_AMD64_IMAGE_OCID> \
     --display-name myatlas-prod-<01-or-02> \
     --subnet-id <PUBLIC_SUBNET_OCID> \
     --assign-public-ip true \
     --ssh-authorized-keys-file <SSH_PUBLIC_KEY_PATH>
   ```

   Expected: `lifecycle-state` reaches `RUNNING`. Record the AD that succeeded
   and the exact error text from the ADs that failed.
4. Confirm the result is still within Always Free limits from OCI Cloud Shell:

   ```sh
   ./scripts/ops/check-limits.sh \
     --compartment-id <COMPARTMENT_OCID> \
     --availability-domain <AD_NAME_INST1>
   ```

   Expected: the checker reports two E2.1.Micro instances, two boot volumes,
   one 50 GB block volume, one reserved public IP, one ephemeral public IP,
   no orphaned boot volume, and bucket usage below 20 GiB.

### Recovery

1. Keep the two-host E2.1.Micro design. Do not provision an A1 host and do not
   upgrade to a paid shape to bypass capacity.
2. If one AD fails, try each of the other two ADs once. Do not delete a
   working host, its boot volume, its block volume, or the reserved IP to
   "reset" capacity.
3. If all three ADs fail, wait and retry later while keeping the existing
   host(s), backups, and reserved IP in place.
4. After any successful launch, rerun the host bootstrap and deployment steps
   for that host, then verify:

   ```sh
   ./scripts/ops/check-limits.sh \
     --compartment-id <COMPARTMENT_OCID> \
     --availability-domain <AD_NAME_INST1>
   ./scripts/ops/smoke-test.sh https://myatlas.services
   ```

### Escalation

If no AD accepts an E2.1.Micro launch, escalate to the owner with the three AD
names, the exact launch command, the error text from each AD, the current
instance inventory, and the Limits/Usage baseline. Do not create a paid
resource or a third instance while waiting for capacity.

## Idle-instance reclamation recovery

OCI may reclaim Always Free instances based on 7-day low CPU, network, or memory
activity. This deployment is low-traffic, so monitor Compute → Instances →
Metrics and keep the nightly backup and restore evidence current. Reclamation
does not change the Always Free rules and does not by itself delete a preserved
boot volume.

### Symptoms

- One or both hosts disappear, or show `TERMINATED`/`STOPPED` in the OCI
  Console, while the reserved IP or boot volume still exists.
- HTTPS or SSH fails; the smoke test fails and DNS resolves to an address with
  no listener.
- The reserved public IP is `AVAILABLE` or unattached instead of attached to
  instance 1.

### Checks

1. Inventory instances, boot volumes, block volumes, and public IPs:

   ```sh
   oci compute instance list --compartment-id <COMPARTMENT_OCID> --query 'data[].{name:"display-name",state:"lifecycle-state",id:id,ad:"availability-domain",shape:shape}' --output table
   oci bv boot-volume list --compartment-id <COMPARTMENT_OCID> --availability-domain <AD_NAME_INST1> --query 'data[].{name:"display-name",id:id,size:"size-in-gbs",state:"lifecycle-state"}' --output table
   oci bv boot-volume list --compartment-id <COMPARTMENT_OCID> --availability-domain <AD_NAME_INST2> --query 'data[].{name:"display-name",id:id,size:"size-in-gbs",state:"lifecycle-state"}' --output table
   oci compute boot-volume-attachment list --compartment-id <COMPARTMENT_OCID> --availability-domain <AD_NAME_INST1>
   oci bv volume list --compartment-id <COMPARTMENT_OCID> --query 'data[].{name:"display-name",id:id,size:"size-in-gbs",state:"lifecycle-state"}' --output table
   oci network public-ip list --compartment-id <COMPARTMENT_OCID> --scope REGION --query 'data[].{ip:"ip-address",lifetime:lifetime,assigned:"assigned-entity-id"}' --output table
   ```

   Expected: the preserved boot volume for each host, the 50 GB
   `myatlas-data-01` block volume, and the reserved public IP. The reserved IP
   may be unattached. Do not launch a replacement until the old instance is
   confirmed `TERMINATED`, or the replacement can exceed the two-instance or
   boot-volume allowance.
2. Confirm backups and the last verified restore point before changing
   anything. The backup bucket and `/srv/myatlas/backups` staging evidence
   remain the recovery source if a boot volume is also lost.
3. Confirm DNS and the public address:

   ```sh
   dig +short A myatlas.services @1.1.1.1
   dig +short A www.myatlas.services @1.1.1.1
   ```

   Expected: both names return the reserved IP while it is attached, or the
   replacement address after a documented DNS update.

### Recovery

1. Recreate instance 1 from its preserved boot volume. Do not pass an image:

   ```sh
   oci compute instance launch \
     --compartment-id <COMPARTMENT_OCID> \
     --availability-domain <AD_NAME_INST1> \
     --shape VM.Standard.E2.1.Micro \
     --display-name myatlas-prod-01 \
     --subnet-id <PUBLIC_SUBNET_OCID> \
     --assign-public-ip false \
     --ssh-authorized-keys-file <SSH_PUBLIC_KEY_PATH> \
     --source-boot-volume-id <INST1_BOOT_VOLUME_OCID>
   ```

   Expected: the instance reaches `RUNNING` and boots the preserved OS,
   Docker state, `/etc/fstab`, and `/srv/myatlas` configuration.
2. Reattach the 50 GB block volume to the new instance 1:

   ```sh
   oci compute volume-attachment attach \
     --instance-id <NEW_INSTANCE1_OCID> \
     --volume-id <MYATLAS_DATA_01_OCID> \
     --type paravirtualized \
     --device /dev/oracleoci/oraclevdb
   ```

3. Find the new primary VNIC and private IP, then reassociate the reserved
   public IP:

   ```sh
   oci compute instance list-vnics --instance-id <NEW_INSTANCE1_OCID>
   oci network private-ip list --vnic-id <NEW_VNIC_OCID> --subnet-id <PUBLIC_SUBNET_OCID>
   oci network public-ip update \
     --public-ip-id <RESERVED_PUBLIC_IP_OCID> \
     --private-ip-id <NEW_PRIVATE_IP_OCID>
   ```

   Expected: the reserved IP is attached to instance 1 and
   `dig +short A myatlas.services @1.1.1.1` still returns it. If the reserved
   IP cannot be recovered and the address changes, update the GoDaddy apex and
   `www` A records to the new address and record the change.
4. Recreate instance 2 from its preserved boot volume with an ephemeral public
   IP:

   ```sh
   oci compute instance launch \
     --compartment-id <COMPARTMENT_OCID> \
     --availability-domain <AD_NAME_INST2> \
     --shape VM.Standard.E2.1.Micro \
     --display-name myatlas-prod-02 \
     --subnet-id <PUBLIC_SUBNET_OCID> \
     --assign-public-ip true \
     --ssh-authorized-keys-file <SSH_PUBLIC_KEY_PATH> \
     --source-boot-volume-id <INST2_BOOT_VOLUME_OCID>
   ```

   Expected: instance 2 reaches `RUNNING` and keeps its internal service
   identity. Restore its SSH and UFW rules from the M2 bootstrap if the
   preserved boot volume cannot supply them.
5. After boot, verify the mount, Compose state, and public surface:

   ```sh
   ssh -i <SSH_PRIVATE_KEY_PATH> deploy@<RESERVED_PUBLIC_IP> 'findmnt /srv/myatlas'
   ssh -i <SSH_PRIVATE_KEY_PATH> deploy@<RESERVED_PUBLIC_IP> 'cd /srv/myatlas/app && docker compose -f infra/compose/production-instance1.yml --env-file infra/compose/.env.production ps'
   ssh -i <SSH_PRIVATE_KEY_PATH> -J deploy@<RESERVED_PUBLIC_IP> deploy@10.0.0.133 'cd /srv/myatlas/app && docker compose -f infra/compose/production-instance2.yml --env-file infra/compose/.env.production ps'
   ./scripts/ops/smoke-test.sh https://myatlas.services
   ./scripts/ops/check-public-ports.sh myatlas.services --ssh-expected open
   ```

   Expected: `findmnt` shows the ext4 block-volume mount, Compose services are
   `running`/`healthy` on both hosts, the smoke test exits `0`, and only
   `22`/`80`/`443` are open publicly.
6. Re-run the nightly backup verification after recovery and confirm the next
   scheduled backup uploads.

### Escalation

If the boot volume was also lost, restore from the newest verified backup into
a clean database before recreating services, and treat the restore as the
authoritative recovery point. If OCI repeats idle reclamation or DNS cannot be
restored without breaking the apex, escalate to the owner with the instance,
boot-volume, block-volume, and public-IP OCIDs, the last smoke output, and the
backup bucket usage. Do not disable backups or create paid capacity while
waiting.
