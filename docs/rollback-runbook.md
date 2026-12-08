# Rollback Runbook — Petclinic Platform

**Last Updated:** 2026-12-08

**Purpose:** How to roll a service back to its previous image after a bad deployment (PETPLAT-54). Run every command from the repository root.

## Table of Contents

- [How deployments work](#how-deployments-work)
- [Choosing a method](#choosing-a-method)
- [Procedure: GitOps rollback (git revert)](#procedure-gitops-rollback-git-revert)
- [Procedure: ArgoCD rollback (UI or CLI)](#procedure-argocd-rollback-ui-or-cli)
- [Procedure: Emergency rollback with kubectl rollout undo](#procedure-emergency-rollback-with-kubectl-rollout-undo)
- [Procedure: Test the rollback path](#procedure-test-the-rollback-path)

---

## How deployments work

```
app repo build-push.yml  -> pushes petclinic-dev/{service}:{sha} to ECR
                         -> repository_dispatch app-image-built {sha, services}
platform repo update-image-tags.yml
                         -> yq sets image.tag in helm-values/{service}.yaml
                         -> commit "ci: update image tags to {sha} ({services})"
ArgoCD {service}-{env}   -> dev: auto-sync (prune + self-heal) / prod: manual sync
```

Git is the source of truth: the image a service runs is the `image.tag` in `helm-values/{service}.yaml` on `main`. A rollback is only permanent once Git says the old tag again.

## Choosing a method

| Method | Use when | Permanent? | Dev (auto-sync) | Prod (manual sync) |
|--------|----------|------------|-----------------|--------------------|
| GitOps rollback (`git revert`) | Default for every rollback | Yes | ArgoCD syncs on its own (within ~3 min) | Revert, then sync in ArgoCD |
| ArgoCD rollback | Prod needs the old version faster than a Git round trip | No: the app shows OutOfSync until Git is reverted | Auto-sync must be turned off first | Works directly |
| `kubectl rollout undo` | ArgoCD itself is down or unreachable | No: ArgoCD overwrites it on the next sync | Self-heal reverts it within seconds unless auto-sync is off | Lasts until the next manual sync |

Always finish with the GitOps rollback, so Git and the cluster agree.

---

### Procedure: GitOps rollback (git revert)

**When:** A service is unhealthy after an image tag commit (`ci: update image tags to {sha} (...)`)
**Who:** Anyone with push access to the platform repo on `main`; for prod, also ArgoCD sync rights
**Time:** 5–10 minutes

**Steps:**
1. Find the tag commit that caused the problem:
   ```bash
   git pull origin main
   git log --oneline --grep "ci: update image tags" -- helm-values/{service}.yaml
   ```
2. Check what it changed. It should only change `image.tag` lines:
   ```bash
   git show {commit} -- helm-values/
   ```
3. Revert it and push. The revert restores the previous tag for **every** service in that commit. To roll back only one service, edit `image.tag` in `helm-values/{service}.yaml` back to the old SHA instead, and commit that file.
   ```bash
   git revert --no-edit {commit}
   git push origin main
   ```
4. Dev: ArgoCD auto-syncs. To start it now instead of waiting:
   ```bash
   argocd app sync {service}-dev
   ```
   Prod: sync by hand (this is the approval step):
   ```bash
   argocd app sync {service}-prod
   ```

**Verify:**
- `argocd app get {service}-{env}` shows `Sync Status: Synced` to the revert commit and `Health Status: Healthy`.
- The pod runs the old tag:
  ```bash
  kubectl get deployment {service} -n petclinic-{env} -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
  ```
- `kubectl rollout status deployment/{service} -n petclinic-{env}` reports `successfully rolled out`.

**Rollback:**
- Revert the revert (`git revert --no-edit {revert-commit}` and push) to go forward to the new tag again.

---

### Procedure: ArgoCD rollback (UI or CLI)

**When:** You need the previous synced version back before a Git revert can be merged (mainly prod)
**Who:** ArgoCD user with the `rollback` (and, in dev, `update`) permission
**Time:** 5 minutes

**Steps:**
1. Port-forward and log in to ArgoCD:
   ```bash
   kubectl port-forward svc/argocd-server -n argocd 8443:443
   argocd login localhost:8443 --username admin --insecure
   ```
2. Dev only: ArgoCD refuses a rollback while automated sync is on. Turn it off:
   ```bash
   argocd app set {service}-dev --sync-policy none
   ```
3. List the sync history and pick the last good ID:
   ```bash
   argocd app history {service}-{env}
   ```
4. Roll back to it (with no ID it goes to the previous version):
   ```bash
   argocd app rollback {service}-{env} {history-id}
   ```
   In the UI: open the application, click **History and rollback**, choose the last good revision, then click **Rollback**.
5. Make it permanent with the [GitOps rollback](#procedure-gitops-rollback-git-revert).
6. Dev only: turn auto-sync back on after the Git revert is pushed:
   ```bash
   argocd app set {service}-dev --sync-policy automated --auto-prune --self-heal
   ```

**Verify:**
- `argocd app get {service}-{env}` shows `Health Status: Healthy`. Until the Git revert lands it also shows `OutOfSync`, which is expected.
- The deployment image is the old tag (same `kubectl get deployment` command as above).

**Rollback:**
- `argocd app sync {service}-{env}` puts the app back to what Git says.

---

### Procedure: Emergency rollback with kubectl rollout undo

**When:** Emergency fallback only: ArgoCD is down or unreachable and the service is failing
**Who:** Cluster admin (kubectl access, see [runbook.md](runbook.md#procedure-connect-kubectl-to-a-cluster))
**Time:** 2–5 minutes

**Steps:**
1. Dev only: if ArgoCD is still running, turn off auto-sync first, or self-heal undoes your change within seconds:
   ```bash
   argocd app set {service}-dev --sync-policy none
   ```
2. See the ReplicaSet history:
   ```bash
   kubectl rollout history deployment/{service} -n petclinic-{env}
   ```
3. Go back one revision (or to a given one with `--to-revision={n}`):
   ```bash
   kubectl rollout undo deployment/{service} -n petclinic-{env}
   ```
4. As soon as possible, do the [GitOps rollback](#procedure-gitops-rollback-git-revert). Otherwise the next ArgoCD sync deploys the bad tag again. In dev, then turn auto-sync back on (step 6 of the ArgoCD rollback).

**Verify:**
- `kubectl rollout status deployment/{service} -n petclinic-{env}` reports `successfully rolled out`, and the deployment image is the old tag.

**Rollback:**
- `kubectl rollout undo deployment/{service} -n petclinic-{env}` again swaps back to the newer ReplicaSet.

---

### Procedure: Test the rollback path

**When:** After the CI pipeline and ArgoCD are first set up, and after any change to them (PETPLAT-54 acceptance test)
**Who:** Platform engineer with push access and kubectl access to dev
**Time:** 20 minutes

**Steps:**
1. Note the current good tag of a non-critical service (for example `vets-service`):
   ```bash
   yq '.image.tag' helm-values/vets-service.yaml
   ```
2. Deploy a bad image: set a tag that does not exist in ECR, then commit and push:
   ```bash
   yq -i '.image.tag = "0000000"' helm-values/vets-service.yaml
   git add helm-values/vets-service.yaml
   git commit -m "test: deploy bad image tag to vets-service (rollback test)"
   git push origin main
   ```
3. Wait for ArgoCD to sync, then confirm the failure: the new pod shows `ErrImagePull` or `ImagePullBackOff`, and the old pod keeps serving:
   ```bash
   kubectl get pods -n petclinic-dev -l app.kubernetes.io/name=vets-service
   ```
4. Run the [GitOps rollback](#procedure-gitops-rollback-git-revert) on the test commit (`git revert --no-edit HEAD`, then push).

**Verify:**
- `argocd app get vets-service-dev` shows `Synced` and `Healthy`.
- The deployment image tag equals the tag from step 1, and all `vets-service` pods are `Running` and `Ready`.

**Rollback:**
- Not needed: step 4 is the rollback.
