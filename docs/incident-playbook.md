# Incident Playbook — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** How to classify, escalate, diagnose and fix incidents on the petclinic EKS platform, and how to report on them afterwards (PETPLAT-79, PETPLAT-104). Run every command from the repository root; `{env}` is `dev` or `prod`.

## Table of Contents

1. [Severity classification and response times](#1-severity-classification-and-response-times)
2. [Escalation tiers](#2-escalation-tiers)
3. [Contact information](#3-contact-information)
4. [Scenario: Pod in CrashLoopBackOff](#4-scenario-pod-in-crashloopbackoff)
5. [Scenario: Service not registering with Eureka](#5-scenario-service-not-registering-with-eureka)
6. [Scenario: Database connection failures](#6-scenario-database-connection-failures)
7. [Scenario: Image pull errors from ECR](#7-scenario-image-pull-errors-from-ecr)
8. [Scenario: Node not ready](#8-scenario-node-not-ready)
9. [Scenario: High latency / timeouts](#9-scenario-high-latency--timeouts)
10. [Communication template: stakeholder status update](#10-communication-template-stakeholder-status-update)
11. [Post-incident review (RCA) template](#11-post-incident-review-rca-template)

---

## 1. Severity classification and response times

| Severity | Meaning | Response time target |
|----------|---------|----------------------|
| **SEV1** | Service down | **15 minutes** |
| **SEV2** | Degraded | **1 hour** |
| **SEV3** | Minor issue | **Next business day** |

The response time is the time from alert or report until an engineer acknowledges the incident and starts working on it.

---

## 2. Escalation tiers

| Tier | Role | Responsibility | Escalates to |
|------|------|----------------|--------------|
| **L1** | On-call engineer | Acknowledges, classifies the severity, follows the scenarios below, sends status updates | L2, when the scenario steps do not resolve it, or immediately for a SEV1 |
| **L2** | Senior engineer | Deeper diagnosis, Terraform / ArgoCD / Kubernetes changes, rollbacks, prod approvals | L3, when the cause is in the architecture or in a vendor service |
| **L3** | Architect / vendor | Architecture decisions; vendor cases (AWS Support for EKS, RDS, ECR; OpenAI for `genai-service`) | — |

---

## 3. Contact information

Fill in and keep up to date. Placeholders only in this file; store real contact details where the team keeps them.

| Tier | Role | Name | Phone | Email |
|------|------|------|-------|-------|
| L1 | On-call engineer | `{name}` | `{phone}` | `{email}` |
| L2 | Senior engineer | `{name}` | `{phone}` | `{email}` |
| L3 | Architect | `{name}` | `{phone}` | `{email}` |
| L3 | Vendor: AWS Support | `{name / support plan}` | `{phone}` | `{email}` |
| L3 | Vendor: OpenAI | `{name / support contact}` | `{phone}` | `{email}` |

---

## 4. Scenario: Pod in CrashLoopBackOff

**Symptoms:**
- `kubectl get pods` shows `CrashLoopBackOff` and a rising `RESTARTS` count.
- Alert `PodRestartLoop` (more than 3 restarts in 15 minutes) fires; ArgoCD shows the app `Degraded`.

**Diagnosis commands:**
1. Find the pod and its restart count:
   ```bash
   kubectl get pods -n petclinic-{env} -l app.kubernetes.io/name={service}
   ```
2. See why the last container exited (`Last State: Terminated`, `Reason` such as `Error` or `OOMKilled`, `Exit Code`) and the recent events (failed probes):
   ```bash
   kubectl describe pod -n petclinic-{env} {pod}
   ```
3. Read the log of the crashed container (the current one may have just restarted):
   ```bash
   kubectl logs -n petclinic-{env} {pod} --previous --tail=200
   ```
4. Check the configuration the pod starts with (the ConfigMap has the service's name):
   ```bash
   kubectl get configmap {service} -n petclinic-{env} -o yaml
   ```

**Resolution:**
- **Application error at startup** (stack trace in step 3): fix the setting in `helm-values/{service}.yaml` or `helm-values/{env}.yaml`, commit and push; ArgoCD syncs it (prod: manual sync). If the last deploy caused it, roll back with [rollback-runbook.md](rollback-runbook.md).
- **ConfigMap changed but pods did not pick it up:** the chart has no ConfigMap checksum, so pods do not restart by themselves:
  ```bash
  kubectl rollout restart deployment/{service} -n petclinic-{env}
  ```
- **`OOMKilled`:** the container hit its memory limit (512Mi, spec "Resource Requests and Limits"). Check for a memory leak or load spike before raising the limit; a higher limit is a spec change and needs approval.
- **Probe failures only** (events show `Startup probe failed` / `Liveness probe failed`, no error in logs): check that `config-server` and `discovery-server` are healthy, because services fetch their configuration at startup.

**Real case (2026-12-12, dev):** commit `09e8865` added the env var `MANAGEMENT_METRICS_DISTRIBUTION_PERCENTILES_HISTOGRAM_HTTP_SERVER_REQUESTS=true` to the services' ConfigMaps. The services failed at startup with a `double[]` bind error: the real property key `percentiles-histogram` contains a dash, which an env var name cannot express. Fix in commit `47118a5`: set the property through `SPRING_APPLICATION_JSON` instead (see the comment in `helm-values/customers-service.yaml`). Because the chart has no ConfigMap checksum, `customers-service` and `genai-service` needed a `kubectl rollout restart` to pick up the fix.

---

## 5. Scenario: Service not registering with Eureka

**Symptoms:**
- The gateway returns errors or fallback responses for one service while its pod is `Running`.
- `./scripts/smoke-test.sh petclinic-{env}` reports `Not registered with Eureka` or `0/N instances UP`.
- The service is missing in the Spring Boot Admin dashboard.

**Diagnosis commands:**
1. Check the registry itself is up:
   ```bash
   kubectl get pods -n petclinic-{env} -l app.kubernetes.io/name=discovery-server
   ```
2. List the registered applications and their status (leave the port-forward running in a second terminal):
   ```bash
   kubectl port-forward -n petclinic-{env} svc/discovery-server 8761:8761
   ```
   ```bash
   curl -s http://localhost:8761/eureka/apps | grep -E '<name>|<status>'
   ```
3. Read the service's log for discovery and config-client messages:
   ```bash
   kubectl logs -n petclinic-{env} deployment/{service} --tail=300 | grep -i -E 'eureka|discovery|config'
   ```
4. Check the init container that waits for the registry:
   ```bash
   kubectl logs -n petclinic-{env} {pod} -c wait-for-discovery-server
   ```
5. Check the NetworkPolicies (PETPLAT-67) allow the traffic:
   ```bash
   kubectl get networkpolicy -n petclinic-{env}
   ```
   ```bash
   kubectl describe networkpolicy allow-discovery-server -n petclinic-{env}
   ```

**Resolution:**
- **discovery-server not ready:** fix it first (use [section 4](#4-scenario-pod-in-crashloopbackoff) if it crash-loops), then restart the services that did not register:
  ```bash
  kubectl rollout restart deployment/{service} -n petclinic-{env}
  ```
- **Service started before config-server or discovery-server** (wrong configuration in its log): check `config-server` is healthy, then restart the service as above. The startup order is Config Server → Discovery Server → others (init containers).
- **Blocked by a NetworkPolicy:** fix the policy in `k8s/base/network-policies/`, or remove the policies quickly with the runbook procedure [Remove the NetworkPolicies quickly](runbook.md#procedure-remove-the-networkpolicies-quickly).

---

## 6. Scenario: Database connection failures

**Symptoms:**
- `customers-service`, `visits-service` or `vets-service` fail at startup or return `500`.
- Their logs contain `Communications link failure` (network / RDS down) or `Access denied for user` (wrong credentials).

**Diagnosis commands:**
1. Read the error in the service log:
   ```bash
   kubectl logs -n petclinic-{env} deployment/{service} --tail=300 | grep -i -E 'jdbc|mysql|hikari|communications link|access denied'
   ```
2. Check the RDS instance is `available` (the dev instance may be stopped by `scripts/stop-env.sh`):
   ```bash
   aws rds describe-db-instances --db-instance-identifier petclinic-{env}-mysql --region eu-central-1 --query 'DBInstances[0].[DBInstanceStatus,Endpoint.Address]' --output text
   ```
3. Check the JDBC URL the pods use matches the current RDS endpoint:
   ```bash
   kubectl get configmap {service} -n petclinic-{env} -o jsonpath='{.data.SPRING_DATASOURCE_URL}'
   ```
   ```bash
   (cd terraform/environments/{env} && terraform output -raw rds_jdbc_url)
   ```
4. Check the credentials Secret is synced from Secrets Manager (`STATUS` must be `SecretSynced`; do not print the Secret's values):
   ```bash
   kubectl get externalsecret rds-credentials -n petclinic-{env}
   ```
5. Check the RDS security group still allows `3306` from the node security group only:
   ```bash
   aws ec2 describe-security-groups --region eu-central-1 --filters Name=tag:Name,Values=petclinic-{env}-rds-sg --query 'SecurityGroups[0].IpPermissions'
   ```
   With NetworkPolicies applied, `allow-egress` must still allow `3306`: `kubectl describe networkpolicy allow-egress -n petclinic-{env}`.

**Resolution:**
- **RDS stopped:** start it with `scripts/start-env.sh`, wait for `available`, then restart the three services.
- **Endpoint changed** (RDS recreated): set `database.jdbcUrl` in `helm-values/{env}.yaml` to the Terraform output from step 3, commit and push.
- **Credentials out of date** (RDS recreated, password rotated): the ExternalSecret refreshes every hour. Force a refresh, then restart the services, because they read the Secret only at startup:
  ```bash
  kubectl annotate externalsecret rds-credentials -n petclinic-{env} force-sync="$(date +%s)" --overwrite
  ```
  ```bash
  kubectl rollout restart deployment/customers-service deployment/visits-service deployment/vets-service -n petclinic-{env}
  ```
- **Security group or NetworkPolicy changed:** restore the rule through Terraform (`terraform/modules/vpc/`) or the policy files; never open `3306` to `0.0.0.0/0`.

---

## 7. Scenario: Image pull errors from ECR

**Symptoms:**
- The pod status is `ErrImagePull`, `ImagePullBackOff` or `InvalidImageName`; the old pod keeps serving during a rolling update.

**Diagnosis commands:**
1. Read the pull error in the pod events (`not found`, `unauthorized`, `no match for platform`, invalid reference):
   ```bash
   kubectl describe pod -n petclinic-{env} {pod}
   ```
2. See which image the Deployment asks for:
   ```bash
   kubectl get deployment {service} -n petclinic-{env} -o jsonpath='{.spec.template.spec.containers[0].image}'
   ```
3. Check the tag exists in ECR. Dev keeps only the last 10 tagged images (lifecycle policy, `terraform/modules/ecr/`), so an old tag may have expired:
   ```bash
   aws ecr describe-images --region eu-central-1 --repository-name petclinic-{env}/{service} --image-ids imageTag={tag}
   ```
4. Check the image is built for `linux/arm64` (Graviton nodes). Log in first with `scripts/ecr-login.sh`:
   ```bash
   docker buildx imagetools inspect {account-id}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/{service}:{tag}
   ```

**Resolution:**
- **Tag does not exist or is wrong:** roll back to the last good tag with the GitOps rollback in [rollback-runbook.md](rollback-runbook.md) (`git revert` of the tag commit).
- **Image missing or expired:** rebuild and push it with `scripts/build-push-images.sh` (SHA tags, `linux/arm64`), see the runbook procedure [Build and push the initial images](runbook.md#procedure-build-and-push-the-initial-images).
- **Wrong architecture:** rebuild for `linux/arm64`.
- **`unauthorized`:** the node role needs the `AmazonEC2ContainerRegistryReadOnly` policy (`terraform/modules/eks/main.tf`); check it with a `terraform plan`.
- **`InvalidImageName`:** the image reference is not valid. Deploy with ArgoCD / Helm (`helm-values/`), never the raw `k8s/base/` manifests.

**Real case (2026-12-05, dev, PETPLAT-48):** the base manifests in `k8s/base/` were applied directly. They hold a placeholder image (`{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/config-server:TAG`), which is not a valid image reference, so `config-server` went to `InvalidImageName`. Fix: the dev overlay was rendered (`kubectl kustomize k8s/overlays/dev`) and applied service by service in startup order (config-server, discovery-server, then the other 6). The base files keep their placeholders.

---

## 8. Scenario: Node not ready

**Symptoms:**
- `kubectl get nodes` shows a node `NotReady` or `Unknown`.
- Pods on that node are `Terminating` or `Unknown`; new pods stay `Pending`.

**Diagnosis commands:**
1. List the nodes and see the conditions of the bad one (`Ready` reason, `MemoryPressure`, `DiskPressure`, `PIDPressure`):
   ```bash
   kubectl get nodes -o wide
   ```
   ```bash
   kubectl describe node {node}
   ```
2. See what runs on it, including the CNI (`aws-node`) and `kube-proxy` pods:
   ```bash
   kubectl get pods -A -o wide --field-selector spec.nodeName={node}
   ```
3. Check the managed node group for health issues:
   ```bash
   aws eks describe-nodegroup --cluster-name petclinic-{env} --nodegroup-name petclinic-{env}-nodes --region eu-central-1 --query 'nodegroup.[status,health]'
   ```
4. Check the EC2 instance (the instance ID is the last part of the node's `providerID`):
   ```bash
   kubectl get node {node} -o jsonpath='{.spec.providerID}'
   ```
   ```bash
   aws ec2 describe-instance-status --region eu-central-1 --include-all-instances --instance-ids {instance-id}
   ```
5. Karpenter nodes: check the NodeClaims:
   ```bash
   kubectl get nodeclaims -o wide
   ```

**Resolution:**
- **Managed node group node:** move the pods off it, then replace the instance; the Auto Scaling group starts a new one (prod: L2 approval):
  ```bash
  kubectl drain {node} --ignore-daemonsets --delete-emptydir-data
  ```
  ```bash
  aws ec2 terminate-instances --region eu-central-1 --instance-ids {instance-id}
  ```
- **Karpenter node:** delete its NodeClaim; Karpenter drains the node and creates a replacement:
  ```bash
  kubectl delete nodeclaim {nodeclaim}
  ```
- **`aws-node` or `kube-proxy` failing on the node:** check the add-ons (`aws eks describe-addon`, see the runbook procedure [Upgrade managed add-on versions](runbook.md#procedure-upgrade-managed-add-on-versions), "Verify").
- **Whole node group at 0 nodes** (dev stopped with `scripts/stop-env.sh`): start it with `scripts/start-env.sh`.

**Related real case (2026-12-12, dev): nodes `Ready` but full.** After the observability stack was added, `zipkin` stayed `Pending` and `kubectl describe pod -n tracing -l app.kubernetes.io/name=zipkin` showed `0/4 nodes are available: 4 Too many pods`: the 4 t4g.small nodes had no pod slots left. Fix: dev was raised to 5 nodes (approved deviation from the spec maximum of 4), see the runbook [Observability: Epic 11 notes](runbook.md#observability-epic-11-notes).

---

## 9. Scenario: High latency / timeouts

**Symptoms:**
- Alert `HighLatency` (p95 above 500 ms for 5 minutes) fires.
- Pages load slowly; the gateway returns fallback responses (Resilience4j `TimeLimiter` cuts calls at 10 seconds, spec "API Gateway Routes").

**Diagnosis commands:**
1. Find the slow service and endpoint in Prometheus (leave the port-forward running, open http://localhost:9090):
   ```bash
   kubectl port-forward -n monitoring svc/prometheus 9090:9090
   ```
   Query: `histogram_quantile(0.95, rate(http_server_requests_seconds_bucket[5m]))`
2. Check CPU and memory against the limits (500m CPU, 512Mi memory; `api-gateway` 1000m CPU):
   ```bash
   kubectl top pods -n petclinic-{env}
   ```
   ```bash
   kubectl top nodes
   ```
3. Prod: check the autoscaler is scaling (and not stuck at its maximum):
   ```bash
   kubectl get hpa -n petclinic-prod
   ```
4. Find the slow call in a trace (open http://localhost:9411):
   ```bash
   kubectl port-forward -n tracing svc/zipkin 9411:9411
   ```
5. Check the database is not the bottleneck (RDS CPU, last hour):
   ```bash
   aws cloudwatch get-metric-statistics --region eu-central-1 --namespace AWS/RDS --metric-name CPUUtilization --dimensions Name=DBInstanceIdentifier,Value=petclinic-{env}-mysql --start-time "$(date -u -d '-1 hour' +%Y-%m-%dT%H:%M:%SZ)" --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --period 300 --statistics Average --output table
   ```
6. Check whether it started with a deploy: `argocd app history {service}-{env}`.

**Resolution:**
- **Started with a deploy:** roll back ([rollback-runbook.md](rollback-runbook.md)).
- **CPU at the limit / not enough replicas:** in prod, raise `replicaCount` or the HPA maximum for the service in `helm-values/prod.yaml` through Git (a change to the spec values needs approval). Do not `kubectl scale` by hand: ArgoCD reverts it in dev and reports drift in prod.
- **One pod slow** (others fine): restart it with `kubectl rollout restart deployment/{service} -n petclinic-{env}`.
- **Database slow:** check the slow queries and the instance size with L2; RDS changes go through `terraform/modules/rds/`.
- **Calls to a downstream service time out:** treat the downstream service as the incident ([section 4](#4-scenario-pod-in-crashloopbackoff) to [section 6](#6-scenario-database-connection-failures)).

---

## 10. Communication template: stakeholder status update

Format for status updates to stakeholders.

```text
Subject: [{SEV1|SEV2|SEV3}] [{Investigating|Identified|Monitoring|Resolved}] Petclinic {env}: {short description}

Status:        {Investigating | Identified | Monitoring | Resolved}
Severity:      {SEV1 | SEV2 | SEV3}
Started:       {YYYY-MM-DD HH:MM UTC}
Impact:        {who/what is affected, e.g. "owners page returns errors"; or "no user impact"}
Current state: {what we know and what we are doing now}
Workaround:    {if any, else "none"}
Next update:   {YYYY-MM-DD HH:MM UTC}
Incident lead: {role, e.g. on-call engineer (L1)}
```

---

## 11. Post-incident review (RCA) template

```markdown
# Post-incident review: {short title}

**Date of incident:** YYYY-MM-DD
**Severity:** SEV1 | SEV2 | SEV3
**Environment:** dev | prod
**Duration:** {start} – {end} UTC ({total})
**Incident lead:** {role}
**Related tickets:** PETPLAT-xxx

## Timeline (UTC)
| Time | Event |
|------|-------|
| HH:MM | {first alert / report} |
| HH:MM | {acknowledged, severity set} |
| HH:MM | {escalated to L2/L3, if any} |
| HH:MM | {cause identified} |
| HH:MM | {fix applied} |
| HH:MM | {resolved, monitoring} |

## Root cause
{The underlying cause, with evidence: logs, commands, commits.}

## Contributing factors
- {What made it possible, worse, or slower to detect/fix.}

## Action items
| Action | Owner (role) | Ticket | Due |
|--------|--------------|--------|-----|
| {action} | {role} | PETPLAT-xxx | YYYY-MM-DD |

## Prevention
{What changes (tests, alerts, docs, guards) stop it from happening again, and how we will know.}
```
