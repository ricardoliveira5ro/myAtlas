# ADR-0007: Encrypted database backups and restore rehearsal

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

Stage 2 runs all four services and one PostgreSQL/PostGIS host on a single OCI Always Free Ampere VM. There is no managed database and no host-level high availability, so backups are the operator's responsibility. The technical design recommends nightly `pg_dump`, encryption before upload, a private backup bucket, and restore rehearsal into a clean PostGIS container before launch. It also records RPO 24 hours and RTO 1 day as objectives of this single-host architecture, not guarantees.

Decision D-019 confirms that users can delete their Atlas and its content, but leaves exact deletion and backup-retention semantics open. This ADR records the Stage 2 backup mechanics and retention schedule; it does not resolve that product-level deletion question. Hard-deleted user records may remain in encrypted backups until the backups expire.

`myatlas-backups` was created as a private bucket in `myatlas-prod`. The dynamic group `myatlas-instance` matches only instance 1 (`myatlas-prod-01`), and instance-principal `put`, `list`, and `delete` in that bucket were verified. The Object Storage service principal was also authorized so lifecycle rules can delete expired objects.

## Decision

- Dump each database (`account_db`, `atlas_db`, `media_db`, `social_db`) nightly with `pg_dump -Fc --no-owner --no-privileges` inside the PostgreSQL container. The ownerless dump restores into a clean PostGIS container without first creating the `account`, `atlas`, `media`, or `social` roles.
- Encrypt each dump with `age -r "$AGE_PUBLIC_KEY"` on instance 1 before it leaves the host. The public key lives at `/etc/myatlas/age.pub` (mode `644`); the private key stays offline and is never stored on the VM.
- Upload objects named `<database>-<UTC timestamp>.dump.age` under `daily/`; on Sundays also upload a copy under `weekly/`. Delete local staging files older than 2 days only after successful upload.
- Use the private bucket `myatlas-backups` with `NoPublicAccess`. No public URL or pre-authenticated request is created for backups.
- Prefer instance-principal auth with the least-privilege policy already verified. Scripts use `--auth "${OCI_CLI_AUTH:-instance_principal}"`, so the API-key fallback is selected when `OCI_CLI_AUTH=api_key` is set.
- If the fallback API key is needed, store the CLI config at `/etc/myatlas/oci/config` with the private key beside it, owned by `deploy:deploy` mode `600` (or `root:deploy` mode `640` with `deploy` read access), and set `OCI_CLI_AUTH=api_key` plus `OCI_CLI_CONFIG_FILE=/etc/myatlas/oci/config` in `/etc/myatlas/backup.env`. Keep the private key out of Git and off shared media.
- Retention is 7 daily copies plus up to 4 weekly copies within a 28-day window, enforced by lifecycle rules: `delete-daily-after-7-days` on prefix `daily/` and `delete-weekly-after-28-days` on prefix `weekly/`. This is the Stage 2 plan's implementation of the technical design's 28-day recommendation.
- Rehearse restore monthly on the owner workstation: decrypt with the offline private key, start a clean `postgis/postgis:18-3.6` container, create the target database, and run `pg_restore --no-owner --no-privileges` as a defensive guard. Verify the `account_service_marker` count is `1` and at least one Flyway migration row has `success = t`.
- Record **RPO 24 hours** and **RTO 1 day**. These are service objectives under the free single-host architecture, not guarantees.

## Consequences

- Encrypted backups can live in Object Storage without exposing database contents to anyone who gains bucket access. Losing the offline `age` private key makes those backups unrecoverable, so offline key custody is part of the backup procedure.
- Restores are manual and bounded by the daily schedule. A VM failure close to the next run can lose up to one day of writes; rebuilding services and restoring all four databases can take up to a day.
- Deleted user data may remain in encrypted backups until daily/weekly expiry. This is an accepted operational consequence while D-019's exact backup-retention semantics remain open.
- Backup writes count toward the tenancy's Object Storage request allowance and the application's 500-call monthly backup sub-budget. Usage must be monitored; the app must never silently upgrade to a paid resource.
- The API-key fallback adds a second credential to manage. It is used only if instance principals become unavailable, and its config/key ownership must be re-verified whenever enabled.
- `pg_dump` runs inside the database container and encrypts on instance 1 before upload, so temporary plaintext dump files exist only on the VM's local filesystem and are removed after successful upload.

## Notes

- **Identity Domains dynamic-group risk:** `oci iam domain list` returned `null`, so the policy uses the unqualified `dynamic-group myatlas-instance` and the instance-principal policy test passed. New tenancies using Identity Domains may require `dynamic-group <DOMAIN_NAME>/myatlas-instance`; if that becomes necessary, update `myatlas-backup-policy`, re-run the policy test, and record the qualified form and residual risk here.
- **Policy-test outcome:** instance 1 successfully put, listed, and deleted `iam-test.txt` in `myatlas-backups`; an anonymous object URL returned `404`; the final list was empty after cleanup. The cross-bucket negative test was not run because `myatlas-backups` is the only bucket in the compartment and the owner declined creating a temporary second bucket. This is a residual validation gap, not a policy broadening.
- **Lifecycle service policy:** the Console wizard initially failed with `InsufficientServicePermissions`; `myatlas-lifecycle-service-policy-root` at tenancy root now grants `Allow service objectstorage-uk-london-1 to manage object-family in compartment myatlas-prod`. A redundant compartment-scoped copy also exists and may be removed later with owner approval.
- **Fallback config ownership:** when active, `OCI_CLI_AUTH=api_key` and `OCI_CLI_CONFIG_FILE=/etc/myatlas/oci/config` are set in `/etc/myatlas/backup.env` (mode `600`); the config and private key are readable by `deploy` and never committed.

## Evidence and sources

- [`stage-2-verification.md`](../operations/stage-2-verification.md) §M6.1 records the bucket, IAM, lifecycle, and instance-principal test evidence.
- [`stage-2-deployment-plan.md`](../planning/stage-2-deployment-plan.md) §M6 defines the Stage 2 backup milestones and acceptance checks.
- [`TECHNICAL_DESIGN.md`](../TECHNICAL_DESIGN.md) §10 records the zero-cost topology, backup recommendation, RPO/RTO objectives, and decision D-019 on deletion semantics.
- Oracle lifecycle IAM requirements: <https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/usinglifecyclepolicies.htm> → **Required IAM Policies → Service Permissions**.
