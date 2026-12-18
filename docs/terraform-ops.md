# Terraform State Operations Guide

**Last Updated:** 2026-12-18

**Purpose:** How to inspect, repair and recover the Terraform state of the dev and prod environments safely (PETPLAT-92). Read [When NOT to use these commands](#9-when-not-to-use-these-commands) before running anything that writes state.

## Table of Contents

1. [Background: where the state lives](#1-background-where-the-state-lives)
2. [Before any Terraform command: set TF_VAR_openai_api_key](#2-before-any-terraform-command-set-tf_var_openai_api_key)
3. [How to: view the current state](#3-how-to-view-the-current-state)
4. [How to: import an existing resource](#4-how-to-import-an-existing-resource)
5. [How to: remove a resource from state without destroying it](#5-how-to-remove-a-resource-from-state-without-destroying-it)
6. [How to: move a resource between modules](#6-how-to-move-a-resource-between-modules)
7. [How to: recover from state corruption (S3 versioning rollback)](#7-how-to-recover-from-state-corruption-s3-versioning-rollback)
8. [How to: handle a stuck state lock (force-unlock)](#8-how-to-handle-a-stuck-state-lock-force-unlock)
9. [When NOT to use these commands](#9-when-not-to-use-these-commands)
10. [Worked examples: incidents of 2026-12-16](#10-worked-examples-incidents-of-2026-12-16)

---

## 1. Background: where the state lives

Spec: [Terraform State Backend](./technical-spec.md#terraform-state-backend). Created by `scripts/bootstrap-state.sh` (PETPLAT-2).

| Item | Value |
|------|-------|
| S3 bucket | `petclinic-terraform-state-{account-id}` (versioning on, SSE-S3, public access blocked) |
| State key | `petclinic/{env}/terraform.tfstate` |
| Lock table | `petclinic-terraform-locks` (DynamoDB, partition key `LockID`) |
| Lock item `LockID` | `petclinic-terraform-state-{account-id}/petclinic/{env}/terraform.tfstate` |
| Checksum item `LockID` | `petclinic-terraform-state-{account-id}/petclinic/{env}/terraform.tfstate-md5` |
| Root modules | `terraform/environments/{env}/` |

Conventions used in every command below:

- Run from the **repository root**, with `cd` + `terraform` inside brackets on one line: `(cd terraform/environments/{env} && terraform ...)`. Do not use `-chdir`: the safety hooks in `.claude/hooks/` only match the bracket form.
- `{env}` is `dev` or `prod`. `{account-id}` is the 12-digit AWS account ID: get it with `aws sts get-caller-identity --query Account --output text`.
- Commands are bash (Git Bash on Windows).
- State files contain secrets in plain text (for example the RDS master password and the OpenAI key). Any `.tfstate` file you create locally must be deleted when you are done. `*.tfstate` is in `.gitignore`, but ignored is not the same as safe.

---

## 2. Before any Terraform command: set TF_VAR_openai_api_key

`openai_api_key` (`terraform/environments/{env}/variables.tf`) has no default. If it is not set, Terraform stops at an interactive prompt **while it already holds the state lock**. Cancelling at that prompt leaves a stuck lock ([incident 1](#incident-1-stuck-lock-after-cancelling-at-the-variable-prompt)).

Rules:

- Always set the environment variable first. Never type a value at the prompt.
- For `plan` and `apply`, use the **real** key. The `secrets` module writes this value to `petclinic/{env}/openai-api-key` in Secrets Manager, so a placeholder applied there overwrites the real secret.
- A placeholder is acceptable only when nothing is written to Secrets Manager, for example a destroy plan or `terraform import`.

**Usual method:** load the real key from Secrets Manager, where the previous apply stored it. The value never appears on screen or in shell history:

```bash
export TF_VAR_openai_api_key="$(aws secretsmanager get-secret-value --secret-id petclinic/{env}/openai-api-key --region eu-central-1 --query SecretString --output text)"
```

**Fallback** (the secret does not exist yet, for example the first apply of an environment): type the key at a hidden `read` prompt. This is a shell prompt, not Terraform's, so no lock is held:

```bash
read -rs -p "OpenAI API key: " TF_VAR_openai_api_key && export TF_VAR_openai_api_key && echo
```

Check that it is set by printing only its first 3 characters, never the whole value:

```bash
echo "${TF_VAR_openai_api_key:0:3}"
```

An empty line means it is not set. If the `aws` command failed (expired credentials, wrong `{env}`), the variable is empty too, so always run this check.

---

## 3. How to: view the current state

### Procedure: View current state

**When:** Before any state change; to check what Terraform manages; after a recovery.
**Who:** Anyone with read access to the state bucket.
**Time:** 1 minute.

**Steps:**
1. List every resource address in the state:
   ```bash
   (cd terraform/environments/{env} && terraform state list)
   ```
2. Filter to one module:
   ```bash
   (cd terraform/environments/{env} && terraform state list module.rds)
   ```
3. Show the attributes of one resource (sensitive values are shown as `(sensitive value)`):
   ```bash
   (cd terraform/environments/{env} && terraform state show module.rds.aws_db_instance.main)
   ```
4. Addresses with `for_each` keys need single quotes:
   ```bash
   (cd terraform/environments/{env} && terraform state show 'module.ecr.aws_ecr_repository.service["api-gateway"]')
   ```

**Verify:**
- The command returns without a lock or access error. These commands are read-only.

**Rollback:**
- None needed.

---

## 4. How to: import an existing resource

### Procedure: Import an existing resource

**When:** A resource exists in AWS but not in the state, for example it was created by hand, or a failed apply created it but did not record it.
**Who:** Platform engineer with write access to the state bucket and lock table.
**Time:** 10–15 minutes.

**Steps:**
1. Make sure the resource block exists in the Terraform code (module or root). `import` only fills the state; it does not write code.
2. Confirm the resource is not already in state:
   ```bash
   (cd terraform/environments/{env} && terraform state list | grep 'aws_ecr_repository')
   ```
3. Set `TF_VAR_openai_api_key` ([section 2](#2-before-any-terraform-command-set-tf_var_openai_api_key)). Import evaluates the configuration.
4. Look up the import ID format on the resource's page in the AWS provider docs (section "Import"). Example for an ECR repository, whose ID is the repository name:
   ```bash
   (cd terraform/environments/{env} && terraform import 'module.ecr.aws_ecr_repository.service["api-gateway"]' 'petclinic-{env}/api-gateway')
   ```
5. Run a plan and read it:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```

**Verify:**
- `terraform state list` shows the new address.
- The plan shows **no change** or only small in-place updates (for example tags) for the imported resource. A "must be replaced" line means the code does not match the real resource: fix the code, do not apply.

**Rollback:**
- Undo the import without touching AWS: `(cd terraform/environments/{env} && terraform state rm 'module.ecr.aws_ecr_repository.service["api-gateway"]')`.

---

## 5. How to: remove a resource from state without destroying it

### Procedure: Remove a resource from state

**When:** Terraform should stop managing a resource but the resource must stay in AWS, for example it is handed over to another state or managed by hand.
**Who:** Platform engineer with write access to the state bucket and lock table.
**Time:** 10 minutes.

**Steps:**
1. Back up the current state (contains secrets: delete it at the end):
   ```bash
   (cd terraform/environments/{env} && terraform state pull > backup-{env}.tfstate)
   ```
2. Preview what would be removed:
   ```bash
   (cd terraform/environments/{env} && terraform state rm -dry-run 'module.ecr.aws_ecr_repository.service["api-gateway"]')
   ```
3. Remove it:
   ```bash
   (cd terraform/environments/{env} && terraform state rm 'module.ecr.aws_ecr_repository.service["api-gateway"]')
   ```
4. In the same change, remove or exclude the resource from the code. If the code still declares it, the next `apply` creates a duplicate (or fails because the name already exists).
5. Run `terraform plan -out plan.out` and check it does not create or destroy the resource.
6. Delete the backup: `rm terraform/environments/{env}/backup-{env}.tfstate`.

**Verify:**
- `terraform state list` no longer shows the address.
- The resource still exists in AWS, for example `aws ecr describe-repositories --repository-names petclinic-{env}/api-gateway --region eu-central-1`.

**Rollback:**
- Import it back ([section 4](#4-how-to-import-an-existing-resource)), or push the backup if nothing else changed since: `(cd terraform/environments/{env} && terraform state push backup-{env}.tfstate)`.

---

## 6. How to: move a resource between modules

### Procedure: Move a resource between modules

**When:** Code is refactored and a resource's address changes (moved into or out of a module, renamed, or a `count` changed to `for_each`). Without a move, Terraform plans a destroy of the old address and a create of the new one.
**Who:** Platform engineer with write access to the state bucket and lock table.
**Time:** 15 minutes.

**Steps:**
1. Make the code change first (resource block now lives at its new address).
2. Run a plan and note every `destroy` + `create` pair caused by the refactor:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```
3. Back up the state:
   ```bash
   (cd terraform/environments/{env} && terraform state pull > backup-{env}.tfstate)
   ```
4. Preview, then move each pair (old address first, new address second). Example: a security group moved from the `vpc` module into a new `{new-module}` module:
   ```bash
   (cd terraform/environments/{env} && terraform state mv -dry-run module.vpc.aws_security_group.rds 'module.{new-module}.aws_security_group.rds')
   ```
   ```bash
   (cd terraform/environments/{env} && terraform state mv module.vpc.aws_security_group.rds 'module.{new-module}.aws_security_group.rds')
   ```
5. Plan again.
6. Delete the backup: `rm terraform/environments/{env}/backup-{env}.tfstate`.

**Verify:**
- The plan in step 5 shows **no** destroy/create for the moved resources.

**Rollback:**
- Move it back with the reverse `terraform state mv`, or push the backup: `(cd terraform/environments/{env} && terraform state push backup-{env}.tfstate)`.

---

## 7. How to: recover from state corruption (S3 versioning rollback)

Versioning is what makes rollback possible. `scripts/bootstrap-state.sh` enables it on the state bucket (section "1. S3 bucket", `aws s3api put-bucket-versioning ... Status=Enabled`, lines 95–97), and every state write creates a new object version.

### Procedure: Roll back the state to an earlier S3 version

**When:** The state is broken (unreadable, resources missing after a bad `state rm`/`mv`, or a wrong state was pushed).
**Who:** Platform engineer with S3 read access to the bucket, plus write access to the state bucket and lock table. Tell the team before you start.
**Time:** 20–30 minutes.

**Steps:**
1. Make sure nobody else is running Terraform on this environment (see [section 8, step 1](#8-how-to-handle-a-stuck-state-lock-force-unlock)).
2. Check that versioning is on (expected output: `Enabled`):
   ```bash
   aws s3api get-bucket-versioning --bucket petclinic-terraform-state-{account-id} --query Status --output text
   ```
3. Keep a copy of the current (bad) state in case you need it later:
   ```bash
   aws s3 cp s3://petclinic-terraform-state-{account-id}/petclinic/{env}/terraform.tfstate terraform/environments/{env}/broken-{env}.tfstate
   ```
4. List the versions, newest first:
   ```bash
   aws s3api list-object-versions --bucket petclinic-terraform-state-{account-id} --prefix petclinic/{env}/terraform.tfstate --query 'Versions[].{VersionId:VersionId,LastModified:LastModified,Size:Size,Latest:IsLatest}' --output table
   ```
5. Pick the last good version (just before the problem) and download it:
   ```bash
   aws s3api get-object --bucket petclinic-terraform-state-{account-id} --key petclinic/{env}/terraform.tfstate --version-id {version-id} terraform/environments/{env}/restore-{env}.tfstate
   ```
6. Inspect it: check `serial`, `lineage` and the resource count look right:
   ```bash
   head -5 terraform/environments/{env}/restore-{env}.tfstate
   ```
   ```bash
   grep -c '"mode": "managed"' terraform/environments/{env}/restore-{env}.tfstate
   ```
7. Push it. Its serial is older than the remote one, so `-force` is needed here (this is the only procedure in this guide where `-force` is correct):
   ```bash
   (cd terraform/environments/{env} && terraform state push -force restore-{env}.tfstate)
   ```
8. Plan and read it carefully:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```
   Changes made in AWS after the restored version show up here as differences. Fix them with `import` or `state rm`, not by applying blindly.
9. Delete the local state files (they contain secrets):
   ```bash
   rm terraform/environments/{env}/restore-{env}.tfstate terraform/environments/{env}/broken-{env}.tfstate
   ```

**Verify:**
- `terraform state list` shows the expected resources.
- The plan shows only differences you can explain.

**Rollback:**
- The bad version is still in S3 (versioning keeps it). Download it by its version ID (step 4) and push it with `-force` the same way.

**Note:** use `terraform state push` rather than copying an old version over the object in the S3 console. With DynamoDB locking, Terraform stores an MD5 checksum of the state in the `...terraform.tfstate-md5` item. A direct S3 copy leaves that checksum stale, and the next command fails with a checksum mismatch error that prints the expected value. If that happens, update the `Digest` attribute of the `-md5` item to the value from the error message. `state push` updates the checksum for you.

---

## 8. How to: handle a stuck state lock (force-unlock)

### Procedure: Release a stuck DynamoDB state lock

**When:** A command fails with `Error acquiring the state lock` and the run that took the lock is no longer running (cancelled command, closed terminal, network drop, crash).
**Who:** Platform engineer with `dynamodb:GetItem` and `dynamodb:DeleteItem` on the lock table.
**Time:** 5–10 minutes.

**Steps:**
1. **Make sure nobody else is running.** A lock held by a live run is protecting the state. Check all of the following:
   - Read the lock from the error message, or from DynamoDB:
     ```bash
     aws dynamodb get-item --table-name petclinic-terraform-locks --region eu-central-1 --key '{"LockID":{"S":"petclinic-terraform-state-{account-id}/petclinic/{env}/terraform.tfstate"}}' --query 'Item.Info.S' --output text
     ```
     The `Info` JSON has `ID` (lock ID), `Operation` (plan, apply...), `Who` (`{user}@{host}`), `Created` (UTC time) and `Version`.
   - `Who` is **you** on **this machine**: check that no Terraform process of yours is still running in another terminal (`tasklist | grep -i terraform` on Windows, `pgrep -a terraform` on Linux/macOS).
   - `Who` is **someone else**: ask them in the team channel. Do not unlock until they confirm their run is dead.
   - CI does not run Terraform in this repo (no workflow in `.github/workflows/` calls it), so a lock always belongs to a person.
   - A lock created a few minutes ago from an `apply` or `destroy` is most likely still running. Wait.
2. Release it with the lock ID (`ID` field, a UUID):
   ```bash
   (cd terraform/environments/{env} && terraform force-unlock {lock-id})
   ```
   Answer `yes` at the confirmation.
3. If the stuck run was an `apply` or `destroy`, check for an `errored.tfstate` file in `terraform/environments/{env}/` (see [incident 2](#incident-2-network-drop-during-destroy-erroredtfstate)) before you do anything else.

**Verify:**
- The `get-item` command in step 1 prints `None` (no lock item).
- `(cd terraform/environments/{env} && terraform plan -out plan.out)` takes the lock and runs.

**Rollback:**
- Nothing to undo. If you released a lock that was still in use, stop all runs on that environment, then run `terraform plan` and compare it with what the other run was doing.

Never delete the lock item by hand in the DynamoDB console. `force-unlock` only removes a lock whose ID matches, so it cannot remove a newer lock by mistake. Never delete the `-md5` checksum item.

---

## 9. When NOT to use these commands

- **Never to "make a plan look clean".** If a plan wants to replace or destroy something, find out why. `state rm` / `state mv` hide the symptom; the drift stays.
- **Never `force-unlock` a lock you have not confirmed is dead** ([section 8, step 1](#8-how-to-handle-a-stuck-state-lock-force-unlock)). Two runs writing the same state corrupts it.
- **Never `terraform state push -force` to get past a serial or lineage error** except in a planned rollback ([section 7](#7-how-to-recover-from-state-corruption-s3-versioning-rollback)). The error means the remote state is newer or is a different state; forcing overwrites it ([incident 2](#incident-2-network-drop-during-destroy-erroredtfstate)).
- **Never edit a `.tfstate` file by hand.** Use `state rm`, `state mv`, `import` or a version rollback.
- **Never use `state rm` to delete a resource.** It only makes Terraform forget it; the resource keeps running and costing money. Delete resources by removing them from code and applying a reviewed plan.
- **Never run state-changing commands on prod first.** Do the same operation on dev, verify, then prod. Prod applies need approval like any other prod change.
- **Never run them while someone else is working on the same environment.** Announce state work in the team channel.
- **Never leave state files on disk** (`backup-*.tfstate`, `restore-*.tfstate`, `errored.tfstate`). They contain secrets in plain text. Never commit them.
- **Not for `terraform destroy`.** Destroy needs separate approval and is blocked by `block-destroy.sh`.

---

## 10. Worked examples: incidents of 2026-12-16

Both happened on dev during the PETPLAT-90 DR test.

### Incident 1: stuck lock after cancelling at the variable prompt

**What happened:** `terraform plan` was started without `TF_VAR_openai_api_key` set. Terraform asked for `var.openai_api_key` at the prompt. The run was cancelled (Ctrl+C) at that prompt. The lock taken at the start of the run was not released, and the next command failed with `Error acquiring the state lock`.

**Fix:**
1. Took the lock ID from the error message and confirmed the lock belonged to the cancelled plan ([section 8, step 1](#8-how-to-handle-a-stuck-state-lock-force-unlock)).
2. Released it:
   ```bash
   (cd terraform/environments/dev && terraform force-unlock {lock-id})
   ```
3. Set the variable first ([section 2](#2-before-any-terraform-command-set-tf_var_openai_api_key)) and re-ran the plan, which took the lock normally.

**Lesson:** always set `TF_VAR_openai_api_key` before any Terraform command. Never type a value at the prompt and never cancel there.

### Incident 2: network drop during destroy (errored.tfstate)

**What happened:** the network dropped during a destroy. Terraform could not write the final state to S3, so it saved the state to `terraform/environments/dev/errored.tfstate` and asked for it to be pushed.

**Fix:**
1. Pushed the saved state:
   ```bash
   (cd terraform/environments/dev && terraform state push errored.tfstate)
   ```
2. A second push of the same file failed: it would not write the file's state (serial 122) over a newer remote state (serial 123). That failure **proved the first push worked**: the remote state was now newer than the file, which only happens if the first push wrote it. `-force` was **not** used: it would have overwritten the good remote state.
3. Deleted the file, because it contains secrets in plain text (for example the RDS master password):
   ```bash
   rm terraform/environments/dev/errored.tfstate
   ```

**Lessons:**
- After a failed state write, push `errored.tfstate` **before** running any other Terraform command. Running `apply` again first creates a second, diverged state.
- After the push, run `(cd terraform/environments/dev && terraform state list)` and check the destroyed resources are gone from the state.
- A serial error on push means the remote is newer. Read it as information, not as an obstacle to `-force` past.
- Delete `errored.tfstate` as soon as the push is confirmed.
