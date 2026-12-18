# Disaster Recovery Plan — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** Recovery targets, what is backed up, and how to recover each part of the petclinic platform after a disaster; a living document, updated after every DR test (PETPLAT-99). Run every command from the repository root in a bash shell; `{env}` is `dev` or `prod`.

## Table of Contents

1. [Recovery targets (RTO / RPO)](#1-recovery-targets-rto--rpo)
2. [Backup strategy](#2-backup-strategy)
3. [Disaster scenarios and which procedure to use](#3-disaster-scenarios-and-which-procedure-to-use)
4. [Full-stack rebuild](#4-full-stack-rebuild)
5. [RDS point-in-time recovery (PITR)](#5-rds-point-in-time-recovery-pitr)
6. [Terraform state recovery](#6-terraform-state-recovery)
7. [Single region and future multi-region](#7-single-region-and-future-multi-region)
8. [Communication plan during an outage](#8-communication-plan-during-an-outage)
9. [DR test schedule](#9-dr-test-schedule)
10. [Lessons learned (PETPLAT-90)](#10-lessons-learned-petplat-90)

---

## 1. Recovery targets (RTO / RPO)

**RTO** (Recovery Time Objective): the longest the platform may be down. **RPO** (Recovery Point Objective): the most data that may be lost, measured in time.

| Target | Value | Status |
|--------|-------|--------|
| RTO, full-stack rebuild | **60 minutes** (PETPLAT-90 target) | **Not proven.** Official timed result: **pending: next DR test**. The runbook's own estimate (about 15 minutes of Terraform plus about 1 hour of installs) is above the target; the timed test decides. |
| RTO, RDS point-in-time recovery | **60 minutes** | Not measured. Restore time grows with the amount of transaction log to replay. |
| RPO, RDS (instance running) | **1 hour** | **Met with margin:** RDS uploads transaction logs to S3 every 5 minutes, so PITR can restore to about 5 minutes before the failure, anywhere inside the retention window (dev 7 days, prod 30 days). |

**Where the RPO does not hold** (from the real Terraform settings, see [§2](#2-backup-strategy)):

| Event | Dev | Prod |
|-------|-----|------|
| RDS instance deleted by `terraform destroy` | **All data lost.** `skip_final_snapshot = true` and the automated backups are deleted with the instance. On the next start the services recreate the tables and the demo data ([ADR-0012](./adr/0012-database-schema-initialization.md)); everything users entered is gone. | Data up to the deletion is kept in the final snapshot `petclinic-prod-mysql-final`. The automated backups (PITR) are deleted with the instance. |
| Region `eu-central-1` lost | Not recoverable until the region returns (no cross-region copy). | Same. |

---

## 2. Backup strategy

### RDS automated backups

Source: `terraform/modules/rds/main.tf`, values from `terraform/environments/{env}/variables.tf` (no override in the local `terraform.tfvars` files).

| Setting | Dev | Prod |
|---------|-----|------|
| `backup_retention_period` (days of PITR) | 7 | 30 |
| Backup window (daily snapshot, UTC) | 02:00–03:00 | 02:00–03:00 |
| Transaction log upload to S3 | every 5 minutes | every 5 minutes |
| `skip_final_snapshot` | `true` (no snapshot on delete) | `false` (final snapshot `petclinic-prod-mysql-final`) |
| `deletion_protection` | `false` | `false` |
| `delete_automated_backups` | not set = Terraform default `true`: automated backups are removed when the instance is deleted | same |
| Encryption | `storage_encrypted = true` (aws/rds key); backups and snapshots are encrypted too | same |
| `copy_tags_to_snapshot` | `true` | `true` |

Note: the prod Terraform values (30 days, final snapshot) follow the PETPLAT-27 acceptance criteria; the RDS table in `docs/technical-spec.md` still shows 7 days and `true` for prod.

Note: the final snapshot name is fixed. A second prod destroy fails while `petclinic-prod-mysql-final` still exists; rename or delete the old snapshot first (after deciding it is no longer needed).

Check the live settings and the latest restorable time:

```bash
aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].{Retention:BackupRetentionPeriod,Window:PreferredBackupWindow,LatestRestorable:LatestRestorableTime,Encrypted:StorageEncrypted}' --output table
```

### Terraform state (S3 versioning)

Source: `scripts/bootstrap-state.sh`.

| Setting | Value |
|---------|-------|
| Bucket | `petclinic-terraform-state-{account-id}`, key `petclinic/{env}/terraform.tfstate` |
| Versioning | **Enabled**: every state write keeps the previous version; no lifecycle rule, so old versions are kept |
| Encryption | SSE-S3 (AES256) |
| Public access | Blocked |
| Lock table | DynamoDB; holds only locks and state checksums, so losing it loses no infrastructure data |

### Container images (ECR lifecycle policies)

Source: `terraform/modules/ecr/main.tf`, values from `terraform/environments/{env}/variables.tf`.

| Setting | Dev | Prod |
|---------|-----|------|
| Repositories | `petclinic-dev/{service}` | `petclinic-prod/{service}` |
| Tagged images kept | last 10 per repository | last 10 per repository |
| Untagged images | expire 7 days after push | expire 7 days after push |
| Tag mutability | `MUTABLE` | `IMMUTABLE` |

Images are not the source of truth: every image can be rebuilt from the application repository commit it is tagged with ([runbook.md § Build and push the initial images](./runbook.md#procedure-build-and-push-the-initial-images)). A rollback target older than the last 10 tags must be rebuilt first.

Everything else (VPC, EKS, IAM, Kubernetes manifests, Helm values, ArgoCD Applications) is code in this repository and is recreated from Git, not from backups.

---

## 3. Disaster scenarios and which procedure to use

| Scenario | Data at risk | Procedure |
|----------|-------------|-----------|
| One service or pod failing | None | Not DR: [incident-playbook.md](./incident-playbook.md) |
| EKS cluster lost or broken | None (data is in RDS) | [§4 Full-stack rebuild](#4-full-stack-rebuild), leaving `module.rds` out of the destroy |
| Bad data written, rows deleted by mistake, schema damaged | RDS since the bad change | [§5 RDS PITR](#5-rds-point-in-time-recovery-pitr) |
| RDS instance lost (AZ outage, instance failure) | Up to ~5 minutes | [§5 RDS PITR](#5-rds-point-in-time-recovery-pitr) (the restored copy can land in another AZ of the subnet group) |
| Terraform state corrupted or wrong | None in AWS | [§6 Terraform state recovery](#6-terraform-state-recovery) |
| Region `eu-central-1` down | Everything until the region returns | [§7](#7-single-region-and-future-multi-region) |

---

## 4. Full-stack rebuild

Follow the runbook procedure **[Destroy and recreate the stack](./runbook.md#procedure-destroy-and-recreate-the-stack)** (Day-2 Operations). It covers the controller-owned cleanup before destroy (PVCs, Ingress/ALB, Karpenter nodes), the targeted destroy of `module.eks`, `module.karpenter` and `module.rds`, and the recreate in bring-up order through to the observability stack and the smoke test.

Before you start:
- **Do not destroy `module.rds` unless the database itself is the problem.** In dev it deletes all data; in prod it deletes the PITR backups ([§1](#1-recovery-targets-rto--rpo)). If the database is healthy, leave `-target=module.rds` out of the destroy plan.
- Prod: read the runbook's note on the 30-day secret recovery window before destroying `module.rds`.
- `terraform destroy` and applying a destroy plan need approval (CLAUDE.md security rule 7).
- Record start and end times for the RTO ([§9](#9-dr-test-schedule)).

---

## 5. RDS point-in-time recovery (PITR)

### Procedure: Restore RDS to a point in time

**When:** Data was damaged or deleted, or the instance failed, and the automated backups still exist (instance not deleted by Terraform)
**Who:** Senior engineer (L2) with RDS permissions and cluster admin access; approval from the team lead for prod
**Time:** Not measured yet; restore takes longer the more transaction log must be replayed

> **Untested:** the commands in this procedure have not been run yet. Run them first on dev in a DR test ([§9](#9-dr-test-schedule)) and fix this section with what you find. A test run creates a second db.t4g.micro until step 9 deletes it.
>
> **Tag exception:** the temporary instance is created by hand, not by Terraform, so it is tagged `ManagedBy=manual` instead of `ManagedBy=terraform` (approved exception).

PITR always creates a **new** instance. The services connect to the fixed endpoint of `petclinic-{env}-mysql` (`database.jdbcUrl` in `helm-values/{env}.yaml`), and Terraform manages that instance. So restore to a temporary instance `petclinic-{env}-mysql-pitr`, copy the data back into the original, then delete the temporary one. Terraform state and Git stay unchanged.

**Steps:**
1. Find the restorable window (times are UTC):
   ```bash
   aws rds describe-db-instance-automated-backups --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstanceAutomatedBackups[0].RestoreWindow' --output table
   ```
   Pick a restore time just **before** the damage, inside the window.
2. Read the network settings of the original, so the copy gets the same subnet group, security group and parameter group:
   ```bash
   SUBNET_GROUP="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].DBSubnetGroup.DBSubnetGroupName' --output text)"
   SG_ID="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId' --output text)"
   PARAM_GROUP="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].DBParameterGroups[0].DBParameterGroupName' --output text)"
   echo "$SUBNET_GROUP $SG_ID $PARAM_GROUP"
   ```
   Expected: `petclinic-{env}-db-subnets sg-... petclinic-{env}-mysql-...`
3. Start the restore (replace the time; it is encrypted automatically because the source is):
   ```bash
   aws rds restore-db-instance-to-point-in-time --region eu-central-1 --source-db-instance-identifier petclinic-{env}-mysql --target-db-instance-identifier petclinic-{env}-mysql-pitr --restore-time 2026-12-18T09:00:00Z --db-instance-class db.t4g.micro --db-subnet-group-name "$SUBNET_GROUP" --vpc-security-group-ids "$SG_ID" --db-parameter-group-name "$PARAM_GROUP" --no-publicly-accessible --no-multi-az --tags Key=Project,Value=petclinic Key=Environment,Value={env} Key=ManagedBy,Value=manual
   ```
   For the newest possible point (instance failure), replace `--restore-time ...` with `--use-latest-restorable-time`.
4. Wait until it is available (this command returns when it is):
   ```bash
   aws rds wait db-instance-available --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql-pitr
   ```
5. Inspect the restored data: run the runbook procedure [Connect to RDS via a debug pod](./runbook.md#procedure-connect-to-rds-via-a-debug-pod) with `petclinic-{env}-mysql-pitr` as the identifier in its step 1. It logs in with the master credentials from the `rds-credentials` Secret (the copy has the password that was valid at the restore time).
6. Announce a maintenance window ([§8](#8-communication-plan-during-an-outage)). The copy **replaces** the chosen tables in the original; rows written there after the restore time are lost.
7. Copy the data back. Set `TABLES` to a space-separated list (e.g. `"owners pets"`) or leave it empty for the whole `petclinic` database:
   ```bash
   PITR_HOST="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql-pitr --query 'DBInstances[0].Endpoint.Address' --output text)"
   RDS_HOST="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].Endpoint.Address' --output text)"
   TABLES=""
   OVERRIDES="$(jq -n --arg pitr "$PITR_HOST" --arg rds "$RDS_HOST" --arg tables "$TABLES" '{spec:{containers:[{name:"pitr-copy",image:"mysql:8",stdin:true,
     command:["sh","-c","printf \"[client]\\nuser=%s\\npassword=%s\\n\" \"$DB_USER\" \"$DB_PASS\" > /tmp/my.cnf && mysqldump --defaults-extra-file=/tmp/my.cnf -h \"$PITR_HOST\" --single-transaction --no-tablespaces petclinic $TABLES | mysql --defaults-extra-file=/tmp/my.cnf -h \"$RDS_HOST\" petclinic && echo COPY-OK"],
     env:[{name:"PITR_HOST",value:$pitr},{name:"RDS_HOST",value:$rds},{name:"TABLES",value:$tables},
          {name:"DB_USER",valueFrom:{secretKeyRef:{name:"rds-credentials",key:"username"}}},
          {name:"DB_PASS",valueFrom:{secretKeyRef:{name:"rds-credentials",key:"password"}}}]}]}}')"
   kubectl run -i --rm pitr-copy -n petclinic-{env} --image=mysql:8 --restart=Never --overrides="$OVERRIDES"
   ```
   Expected: a PodSecurity warning line, then `COPY-OK`, then `pod "pitr-copy" deleted`.
8. Restart the database services so no stale cache or connection is kept (vets-service caches with Caffeine): [runbook.md § Restart a service](./runbook.md#procedure-restart-a-service) for `customers-service`, `visits-service` and `vets-service`.
9. After verification, delete the temporary instance (needs approval; it is not in Terraform):
   ```bash
   aws rds delete-db-instance --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql-pitr --skip-final-snapshot --delete-automated-backups
   ```

**Verify:**
- In the debug pod on the original (`petclinic-{env}-mysql`), the restored rows are back (e.g. `SELECT COUNT(*) FROM owners;` matches the PITR copy).
- The app works: `https://petclinic-{env}.{domain}` lists the owners; `./scripts/smoke-test.sh petclinic-{env}` passes.
- `aws rds describe-db-instances --region eu-central-1 --query 'DBInstances[].DBInstanceIdentifier' --output text` no longer lists `petclinic-{env}-mysql-pitr` (after step 9).

**Rollback:**
- If the copy made things worse, run this procedure again with a restore time just before step 7: the original's own backups cover the copy too.

---

## 6. Terraform state recovery

Not repeated here. Use [terraform-ops.md §7 Roll back the state to an earlier S3 version](./terraform-ops.md#7-how-to-recover-from-state-corruption-s3-versioning-rollback). Related: [§8 stuck state lock](./terraform-ops.md#8-how-to-handle-a-stuck-state-lock-force-unlock) and the [2026-12-16 incidents](./terraform-ops.md#10-worked-examples-incidents-of-2026-12-16) (pushing `errored.tfstate` after a network drop).

If the DynamoDB lock table is lost, re-run `scripts/bootstrap-state.sh`; it recreates what is missing and skips what exists.

---

## 7. Single region and future multi-region

**Acknowledged:** the platform runs in **one region, `eu-central-1`**, with RDS in a single AZ ([ADR-0006](./adr/0006-single-az-rds.md)). This is a cost decision for a learning project. Nothing is copied to another region: not the RDS backups, not the ECR images, not the Terraform state bucket. A full regional outage means downtime until AWS restores the region, and RDS data is recoverable only when the region returns.

**Future enhancement: multi-region failover** (not built, not scheduled):

| Part | What would be needed |
|------|----------------------|
| RDS | Cross-region automated backup replication or a cross-region read replica, promoted on failover |
| ECR | Cross-region replication of the image repositories |
| Terraform state | S3 cross-region replication of the state bucket, and a backend that can be switched to the replica |
| EKS and add-ons | A second environment root module per region, rebuilt with the [§4](#4-full-stack-rebuild) procedure |
| DNS | Route 53 health checks with failover routing between the two ALBs |
| Secrets | Secrets Manager replica secrets in the second region |

---

## 8. Communication plan during an outage

| Who | When | How |
|-----|------|-----|
| L1 on-call engineer | Declares the incident and severity, sends every update | [incident-playbook.md §1–2](./incident-playbook.md#2-escalation-tiers) |
| L2 senior engineer | Notified at once for any DR event (SEV1); runs or approves the recovery | Contacts in [incident-playbook.md §3](./incident-playbook.md#3-contact-information) |
| L3 architect / AWS Support | Region or AWS service failure, or a recovery that fails | Same contacts table |
| Stakeholders | At the start, at every status change, at the end | [Status-update template, incident-playbook.md §10](./incident-playbook.md#10-communication-template-stakeholder-status-update) |

**Status page:** none exists. Updates go out with the template above, through the channel the team uses for stakeholder updates. After recovery, write the [post-incident review](./incident-playbook.md#11-post-incident-review-rca-template).

---

## 9. DR test schedule

**Cadence:** a DR test **every quarter**, on **dev**, never on prod.

| Each quarter | What to run |
|--------------|-------------|
| Full-stack rebuild | [§4](#4-full-stack-rebuild), timed from the destroy approval to a passing `./scripts/smoke-test.sh petclinic-dev` |
| RDS PITR | [§5](#5-rds-point-in-time-recovery-pitr) to a temporary instance, data checked, instance deleted |
| State recovery | [terraform-ops.md §7](./terraform-ops.md#7-how-to-recover-from-state-corruption-s3-versioning-rollback) steps 2–6 (list and inspect a version, no push) |

**For every test:**
- Record start and end times for each phase and compare them with the RTO in [§1](#1-recovery-targets-rto--rpo).
- Take screenshots **after** the clock stops (see [§10](#10-lessons-learned-petplat-90)).
- Add the result and the new lessons to [§10](#10-lessons-learned-petplat-90), and fix the runbook where a step was missing or wrong.

**Next test:** the official timed PETPLAT-90 run; its result is **pending: next DR test**.

---

## 10. Lessons learned (PETPLAT-90)

### Official timed result

**Pending: next DR test.** The 2026-12-16 run below was the first bring-up, not a timed run, so it gives no RTO figure.

### Observations from the first bring-up (dev, 2026-12-16)

| Observation | What happened | What changed / what to do |
|-------------|---------------|---------------------------|
| Manual steps found | The rebuild needed steps that Terraform and ArgoCD do not do: the LB controller, Metrics Server and Karpenter installs; namespaces applied **before** the ExternalSecrets; the hand-made Secrets `grafana-admin` and `alertmanager-slack`; checking the certificate ARN in `ingress.yaml` and the Karpenter values; copying the new ALB hostname into `dns_alb_dns_name` in the gitignored `terraform.tfvars` and applying `-target=module.dns`; and before destroy, deleting PVCs, the Ingress and the NodePools so no AWS resources are left behind. | All are now steps in [runbook.md § Destroy and recreate the stack](./runbook.md#procedure-destroy-and-recreate-the-stack). |
| `TF_VAR_openai_api_key` lost after a new terminal | The variable lives only in the shell where it was exported. In a new terminal Terraform asked for it at the prompt. | Set it again in every new terminal before any Terraform command: [terraform-ops.md §2](./terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key). |
| Stuck state lock | Cancelling at that variable prompt left the DynamoDB lock behind. | Released with `force-unlock` after confirming it was our own lock: [terraform-ops.md §10, Incident 1](./terraform-ops.md#incident-1-stuck-lock-after-cancelling-at-the-variable-prompt). |
| Network drop during destroy | Terraform could not write the state and saved `errored.tfstate`. | Pushed with `terraform state push` (no `-force`), then the file was deleted: [terraform-ops.md §10, Incident 2](./terraform-ops.md#incident-2-network-drop-during-destroy-erroredtfstate). |
| Screenshots slow down a timed run | Port-forwards and screenshots for evidence took time between steps. | In a timed run, take screenshots only after the clock stops ([§9](#9-dr-test-schedule)). |
