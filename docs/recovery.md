# ZooGet recovery drill

The recovery owner keeps checkout paused until the restored project has passed payment, inventory, access and deletion checks. Record approval on the recovered data and references before connecting customer or delivery apps.

## Rehearse locally

Use a disposable PostgreSQL 17 cluster with a private Unix socket and no TCP listener. Prepare an empty `zooget_recovery_seed` database with the local Supabase roles, Auth and Storage schemas, `auth.uid()` and `auth.jwt()`, installed extensions and the tracked ZooGet migrations. Use a synthetic fixture cluster without customer records, payments, objects, payment keys or outbound-job extensions. Keep the stage and pilot fixtures in separate databases.

```sh
python3 scripts/recovery/rehearse-local.py \
  --pg-bin /path/to/postgresql-17/bin \
  --socket-dir /path/to/private/socket \
  --port 54998 \
  --output /path/to/new/private/evidence-directory

node --test scripts/verify-storage-recovery.test.mjs
```

The driver creates three source and target pairs and leaves them available for inspection. It rejects an existing rehearsal database or a nonempty seed. Each archive uses one whole-database snapshot. The staging archive includes the active queue, archive and sequence. The driver restores into an empty target and compares table contents and access metadata before reconciling post-backup captures, refunds and deletions. For an application-schema-only backup, follow the same-snapshot capture queue procedure. [Capture queue recovery](../README.md#logical-recovery-for-the-capture-queue) · [PostgreSQL backup snapshots](https://www.postgresql.org/docs/17/app-pgdump.html)

The refund drill includes a dispatched order stopped after its lot-date cutoff. Another verified admin reconciles the original pending attempt after restore. The check verifies that the PIN stays revoked, the traced units stay withheld, and settlement includes the processed refund once.

Keep the archives and synthetic refund and deletion evidence in the private workspace. The aggregate `recovery-proof.json` reports the local PostgreSQL results. The Storage test uses a local HTTP fixture and an independent object copy.

## Prepare a managed recovery target

1. Obtain the approved source and restricted target project references, region, backup retention, recovery time objective (RTO) and recovery point objective (RPO). The production runbook specifies Mumbai and a protected copy of Storage objects in India. Record the source release and the approved restore point in UTC. [Architecture and Production Runbook](https://docs.google.com/document/d/1YLqnfrvsdYAuvgzcGRAB7TZS_ahAAufbSB6jGUo6vLg/edit)
2. Inspect scheduled jobs, outbound HTTP triggers, wrappers and Vault access at the selected restore point. A Supabase binary clone can carry the encryption root key and start restored jobs immediately. Use a clean approved rehearsal source or a logical restore that lets the operator inspect and exclude external jobs before they start. Keep production integrations and client traffic away from the recovery target. [Supabase restore to a new project](https://supabase.com/docs/guides/platform/clone-project)
3. Record when recovery starts, the restored point and the first and last verified writes around that point. Record when reconciliation finishes and when service can safely resume. Compare elapsed recovery time and confirmed data loss against the approved objectives. Capture the database clone or restore receipt and the object backup manifest reference. [Supabase database backups](https://supabase.com/docs/guides/platform/backups)

## Verify the restored project

| Evidence | Check before reopening |
| --- | --- |
| Database and access | Compare schema, inventory, paid orders, open fulfillment, support, refunds and access rules at the approved snapshot. Test authorized owners, admins and assigned riders. Test denial for an unrelated customer, unassigned rider and anonymous caller. Verify the public storefront stays closed during checks. |
| Payment reconciliation | Compare provider records after the recovery cutoff with original order bindings and accepted totals. Reuse original provider IDs and existing reconciliation paths. Verify pending captures apply once and a late capture goes to refund review without using stock. Reconcile processed cancellation, partial item and late-capture refunds without submitting a second refund. Preserve unresolved conflicts for finance review. |
| Order references | Retain existing pre-backup order references. A post-backup capture can create a new internal reference on replay. Reconcile any old reference in support, dispatch and customer records with the restored order before resuming service. |
| Account deletion | Use the approved, restricted deletion journal to reconcile requests completed after the restore point. A staging receipt alone carries no account identifier. Verify removed identity, sessions, refresh tokens, eligible addresses and objects. Verify previously issued tokens cannot access restored services. Supabase access tokens can remain valid until expiry, so a deleted Auth row alone is insufficient evidence. [Supabase Auth user management](https://supabase.com/docs/guides/auth/managing-user-data) |
| Private Storage | Restore object bytes and private bucket configuration from the independent copy. Compare sample byte lengths, SHA-256 and expected media types. Verify owner read, denial to an unrelated signed-in user, and denial to anonymous callers. Database backups contain Storage metadata. [Supabase database backups](https://supabase.com/docs/guides/platform/backups) · [Supabase Storage access control](https://supabase.com/docs/guides/storage/security/access-control) |
| Final approval | Link the reconciliation evidence, measured objectives, key rotation and provider outage checks. Record approval from engineering, operations and finance before switching traffic. Record any unresolved issue and owner. |

### Reconcile refunds after restoring the database

Keep the live refund handlers disabled on the restored target during reconciliation. Match each processed cancellation, item or late-capture refund to its durable ZooGet attempt using the original verified payment ID, refund ID, receipt, amount and currency. Read the attempt status and record the verified outcome against that attempt. Repeat the readback and check that the refund binding and stock effect occur once.

When the restore point is earlier than the refund attempt, keep the payment under finance review with the original provider evidence. The normal refund workflow can create a new receipt when its previous attempt is absent. Resolve the original refund and its order and inventory effects before reopening checkout.

### Review paid deletion state after a restore

Keep customer traffic paused while reconciling deletion requests with the approved restricted evidence outside the restored database. Exercise a restore point before a request and another before a review decision. A snapshot can omit requests and evidence recorded later. Reconcile those records before opening checkout so a restored account with a pending request cannot create a new reservation or payment binding.

Recheck current fulfillment, support, payment, refund and provider-dispute evidence before using any restored readiness decision. Verify the policy and two current reviewer grants against their approved records. A restored ready state is evidence of an earlier decision. The current erasure procedure still needs to verify the live blockers and the completion evidence before it touches identity or data.

For any account completed after the recovery point, use the approved erasure journal to verify removal in Auth and in every relevant PostgreSQL, Storage and downstream system. Check an old session or access token, an unrelated customer, and the integrity of finance records approved for retention. Keep the target private if the journal, retained fields, or completeness of the reconciliation cannot be verified. [Supabase Auth user management](https://supabase.com/docs/guides/auth/managing-user-data) · [Supabase database backups](https://supabase.com/docs/guides/platform/backups)

### Verify private object readback

After an authorized operator restores the independent Storage copy, prepare its restricted manifest with `sourceOrigin`, `recoveryOrigin` and the `objects` array. Each row has `bucket`, `path`, `bytes`, `sha256` and optional `contentType`. Populate the expected values from the independent backup. Use separate authenticated recovery sessions for the entitled user and an unrelated user.

Set `ZOOGET_STORAGE_RECOVERY_ORIGIN`, `ZOOGET_STORAGE_RECOVERY_PUBLISHABLE_KEY`, `ZOOGET_STORAGE_RECOVERY_OWNER_TOKEN` and `ZOOGET_STORAGE_RECOVERY_OTHER_TOKEN` using the recovery credential store. Run `node scripts/recovery/verify-storage.mjs /path/to/private-manifest.json`. Store the count report with the recovery evidence. Keep the manifest and tokens in their restricted locations.
