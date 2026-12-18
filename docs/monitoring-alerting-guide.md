# Monitoring and Alerting Guide — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** Which alerts exist, where they are sent, who acts on them, how to silence and change them, and how to use Grafana and Loki (PETPLAT-97). Run every command from the repository root in a bash shell; `{env}` is `dev` or `prod`.

The stack lives in `k8s/base/observability/` (Prometheus, Alertmanager, Loki, FluentBit, Grafana, Zipkin) and is applied with `kubectl apply -k`, not by ArgoCD. To install it, see the header of `k8s/base/observability/kustomization.yaml`. Values come from [technical-spec.md § Observability](./technical-spec.md#observability).

## Table of Contents

1. [Known gaps (read first)](#1-known-gaps-read-first)
2. [Alert rules](#2-alert-rules)
3. [Notification channels](#3-notification-channels)
4. [Alert routing: who gets which alert](#4-alert-routing-who-gets-which-alert)
5. [Silence and acknowledge alerts](#5-silence-and-acknowledge-alerts)
6. [Add or modify alerts](#6-add-or-modify-alerts)
7. [Grafana access and key dashboards](#7-grafana-access-and-key-dashboards)
8. [Loki in Grafana Explore (LogQL)](#8-loki-in-grafana-explore-logql)
9. [Related docs](#9-related-docs)

---

## 1. Known gaps (read first)

These are Epic 11 decisions, recorded in the manifest headers. Keep them in mind when an alert is quiet.

| Gap | Effect | Where it is recorded |
|-----|--------|----------------------|
| Only **5 of 8 services** are scraped: api-gateway, customers-service, visits-service, vets-service, genai-service | config-server, discovery-server and admin-server have no Prometheus metrics (no `micrometer-registry-prometheus` in the app). **ServiceDown cannot fire for them**, and they have no Grafana dashboards. Watch them with `kubectl get pods` and the Loki rules. | Header of `k8s/base/observability/prometheus.yaml` |
| Prometheus scrapes **`petclinic-dev` only** | The scrape targets are dev values. No Prometheus alert covers `petclinic-prod` today. The Loki rules match `petclinic-.*`, so they cover both namespaces. | `scrape_configs` in `k8s/base/observability/prometheus.yaml` |
| **PodRestartLoop** and **HighMemoryUsage** have **no data** | They need kube-state-metrics and kubelet/cAdvisor metrics. Neither is installed, so these two rules never fire. Watch restarts with `kubectl get pods -n petclinic-{env}` (RESTARTS column). | Header of `k8s/base/observability/alerting-rules.yaml` |
| **Silences are not persisted** | Alertmanager stores data in an `emptyDir`. A pod restart, a node replacement or a config change (which needs a restart) deletes every silence. | Header of `k8s/base/observability/alertmanager.yaml` |
| **Slack only** | The spec asks for email as a minimum. Slack-only was approved in Epic 11. No email, no PagerDuty, no phone paging. | Header of `k8s/base/observability/alertmanager.yaml` |

---

## 2. Alert rules

Source: `k8s/base/observability/alerting-rules.yaml`. Prometheus and the Loki ruler both send to Alertmanager (`alertmanager.monitoring:9093`). Prometheus evaluates every 15s.

### Prometheus rules (ConfigMap `prometheus-alert-rules`, group `petclinic`)

| Alert | Expression | For | Severity | Has data? |
|-------|-----------|-----|----------|-----------|
| ServiceDown | `up == 0` | 1m | `critical` | Yes (5 scraped services) |
| HighErrorRate | `rate(http_server_requests_seconds_count{status=~"5.."}[5m]) / rate(http_server_requests_seconds_count[5m]) > 0.05` (more than 5% 5xx) | 5m | `warning` | Yes |
| HighLatency | `histogram_quantile(0.95, rate(http_server_requests_seconds_bucket[5m])) > 0.5` (p95 above 500 ms) | 5m | `warning` | Yes |
| PodRestartLoop | `increase(kube_pod_container_status_restarts_total[15m]) > 3` | 0m | `critical` | **No** (no kube-state-metrics) |
| HighMemoryUsage | `container_memory_working_set_bytes / container_spec_memory_limit_bytes > 0.8` (above 80% of the limit) | 5m | `warning` | **No** (no cAdvisor) |

### Loki rules (ConfigMap `loki-alert-rules`, group `petclinic-logs`)

| Alert | LogQL expression | For | Severity |
|-------|------------------|-----|----------|
| LogErrorSpike | `rate({namespace=~"petclinic-.*"} \|= "ERROR" [5m]) > 0.5` (more than 0.5 ERROR lines per second) | 5m | `warning` |
| JVMOutOfMemory | `count_over_time({namespace=~"petclinic-.*"} \|= "OutOfMemoryError" [5m]) > 0` | 0m | `critical` |

See which rules are loaded and which are firing:

```bash
kubectl get --raw /api/v1/namespaces/monitoring/services/prometheus/proxy/api/v1/rules | grep -o '"name":"[^"]*"\|"state":"[^"]*"'
kubectl get --raw /api/v1/namespaces/monitoring/services/loki/proxy/prometheus/api/v1/rules | grep -o '"name":"[^"]*"\|"state":"[^"]*"'
```

Expected: every alert name above, each with `"state":"inactive"` when all is well (`pending` = condition true but `for` not reached yet, `firing` = sent to Alertmanager).

---

## 3. Notification channels

| Channel | Status | Configuration |
|---------|--------|---------------|
| Slack | **Configured** | Receiver `slack` in `k8s/base/observability/alertmanager.yaml`. The incoming-webhook URL is read from the Secret `alertmanager-slack` (key `slack-webhook-url`), created by hand, never in Git. The Slack channel is the one the webhook was created for. |
| Email | Not configured | See [Known gaps](#1-known-gaps-read-first). |
| PagerDuty | Not configured | — |

Message format: title `[FIRING] {alertname} ({severity})` or `[RESOLVED] ...`, body = the `summary` annotation of each alert. Resolved messages are sent (`send_resolved: true`).

Check that the Secret exists (shows the key name and size only, not the value):

```bash
kubectl describe secret alertmanager-slack -n monitoring
```

To change the webhook, recreate the Secret with the command in the `alertmanager.yaml` header, then `kubectl rollout restart deployment/alertmanager -n monitoring` (this deletes active silences, see [§5](#5-silence-and-acknowledge-alerts)).

---

## 4. Alert routing: who gets which alert

**Alertmanager routing** (`alertmanager.yaml`): every alert goes to the same Slack receiver; severity changes only the timing.

| Severity | Grouping | First message | Repeat while firing |
|----------|----------|---------------|---------------------|
| `critical` | None (each alert on its own) | Immediately (`group_wait: 0s`) | Every 1h |
| `warning` | By `alertname`, `job`, `namespace` | After 30s, then batched every 5m | Every 4h |

**Inhibition:** while a `critical` alert fires, `warning` alerts with the same `job` and `namespace` are muted. Example: ServiceDown for vets-service mutes HighErrorRate and HighLatency for vets-service.

**Who acts:** the **L1 on-call engineer** watches the Slack channel and acknowledges. Use the [escalation tiers](./incident-playbook.md#2-escalation-tiers) and [severity table](./incident-playbook.md#1-severity-classification-and-response-times) in the incident playbook. Default starting severity (L1 confirms it with the playbook table):

| Alert | Starting severity | Response target | Escalation | Playbook scenario |
|-------|-------------------|-----------------|------------|-------------------|
| ServiceDown | SEV1 | 15 min | L1 → L2 immediately | [§4 CrashLoopBackOff](./incident-playbook.md#4-scenario-pod-in-crashloopbackoff), [§6 Database](./incident-playbook.md#6-scenario-database-connection-failures), [§8 Node not ready](./incident-playbook.md#8-scenario-node-not-ready) |
| JVMOutOfMemory | SEV1 | 15 min | L1 → L2 immediately | [§4 CrashLoopBackOff](./incident-playbook.md#4-scenario-pod-in-crashloopbackoff) |
| PodRestartLoop (no data) | SEV1 | 15 min | L1 → L2 immediately | [§4 CrashLoopBackOff](./incident-playbook.md#4-scenario-pod-in-crashloopbackoff) |
| HighErrorRate | SEV2 | 1 h | L1, then L2 if the scenario does not fix it | [§6 Database](./incident-playbook.md#6-scenario-database-connection-failures), [§5 Eureka](./incident-playbook.md#5-scenario-service-not-registering-with-eureka) |
| HighLatency | SEV2 | 1 h | L1, then L2 | [§9 High latency](./incident-playbook.md#9-scenario-high-latency--timeouts) |
| LogErrorSpike | SEV2 | 1 h | L1, then L2 | Read the errors in Loki ([§8](#8-loki-in-grafana-explore-logql)) |
| HighMemoryUsage (no data) | SEV2 | 1 h | L1, then L2 | [§4 CrashLoopBackOff](./incident-playbook.md#4-scenario-pod-in-crashloopbackoff) |

Contacts: [incident-playbook.md §3](./incident-playbook.md#3-contact-information).

---

## 5. Silence and acknowledge alerts

**Acknowledge:** Alertmanager has no acknowledge button. The L1 engineer acknowledges in the Slack channel (reply to the alert message) and follows the [incident playbook](./incident-playbook.md). If the alert keeps repeating while the fix is in progress, add a silence.

**Silences are lost when the Alertmanager pod restarts** (see [Known gaps](#1-known-gaps-read-first)). After a restart, list the silences and create them again.

### Procedure: Silence an alert

**When:** Known issue being worked on, or a planned maintenance window
**Who:** On-call engineer
**Time:** 2 minutes

**Steps (UI):**
1. Start the port-forward and leave it running:
   ```bash
   kubectl port-forward -n monitoring svc/alertmanager 9093:9093
   ```
2. Open `http://localhost:9093`, find the alert, click **Silence**. Set a duration, your role as creator (e.g. `on-call`) and a comment, then **Create**.

**Steps (amtool, inside the Alertmanager pod):**
1. Silence one alert for one service for 2 hours:
   ```bash
   kubectl exec -n monitoring deploy/alertmanager -- amtool silence add --alertmanager.url=http://localhost:9093 --duration=2h --author="on-call" --comment="investigating" alertname="HighLatency" job="vets-service"
   ```
2. Silence everything in a namespace (maintenance window):
   ```bash
   kubectl exec -n monitoring deploy/alertmanager -- amtool silence add --alertmanager.url=http://localhost:9093 --duration=2h --author="on-call" --comment="maintenance" namespace=~"petclinic-dev"
   ```
   Note: Prometheus alerts carry the `job` label (the service name); Loki alerts carry `namespace`, `pod` and `container`. ServiceDown, HighErrorRate and HighLatency have **no** `namespace` label (static scrape targets), so a namespace silence does not cover them; silence them by `job`.

**Verify:**
- The silence is listed:
  ```bash
  kubectl exec -n monitoring deploy/alertmanager -- amtool silence query --alertmanager.url=http://localhost:9093
  ```

**Rollback (end a silence early):**
- Expire it by its ID (from `silence query`):
  ```bash
  kubectl exec -n monitoring deploy/alertmanager -- amtool silence expire --alertmanager.url=http://localhost:9093 {silence-id}
  ```

---

## 6. Add or modify alerts

### Procedure: Add or change an alert rule

**When:** A new failure mode needs an alert, or a threshold is too noisy or too quiet
**Who:** Senior engineer (L2), with team lead approval when it changes a spec value
**Time:** 15 minutes

The thresholds come from the spec tables ([Prometheus](./technical-spec.md#alert-rules-prometheus), [Loki](./technical-spec.md#loki-alert-rules)); a change to them is a spec change.

**Steps:**
1. Edit `k8s/base/observability/alerting-rules.yaml`:
   - Prometheus rule (PromQL): add or change an entry under the `petclinic` group in ConfigMap `prometheus-alert-rules`.
   - Loki rule (LogQL): add or change an entry under the `petclinic-logs` group in ConfigMap `loki-alert-rules`.
   - Every rule needs `labels.severity` set to `critical` or `warning` (routing depends on it) and an `annotations.summary` (it is the Slack message text).
2. Check the change against the cluster without applying:
   ```bash
   kubectl apply -k k8s/base/observability --dry-run=server
   ```
3. Apply:
   ```bash
   kubectl apply -k k8s/base/observability
   ```
4. **Prometheus rules:** the rules folder is updated in the pod about 1–2 minutes later. Check the syntax there, then restart Prometheus (it does not reload rules on its own):
   ```bash
   kubectl exec -n monitoring deploy/prometheus -- promtool check rules /etc/prometheus/rules/petclinic-alerts.yaml
   kubectl rollout restart deployment/prometheus -n monitoring
   kubectl rollout status deployment/prometheus -n monitoring
   ```
   Expected: `SUCCESS: N rules found`, then `successfully rolled out`.
5. **Loki rules:** the file is mounted with `subPath`, so it is only picked up after a restart:
   ```bash
   kubectl rollout restart deployment/loki -n monitoring
   kubectl rollout status deployment/loki -n monitoring
   ```
6. Commit the change to Git (the cluster must match the repo).

**Verify:**
- The new or changed rule is listed (commands in [§2](#2-alert-rules)), or open `http://localhost:9090/alerts` after `kubectl port-forward -n monitoring svc/prometheus 9090:9090`.
- No rule errors in the logs:
  ```bash
  kubectl logs -n monitoring deploy/prometheus --tail=50 | grep -i "error"
  kubectl logs -n monitoring deploy/loki --tail=100 | grep -i "rule"
  ```

**Rollback:**
- Restore the previous file, then repeat steps 3–5:
  ```bash
  git checkout -- k8s/base/observability/alerting-rules.yaml
  ```

### Procedure: Change routing or the notification channel

**When:** New receiver, different timing, new inhibition rule
**Who:** Senior engineer (L2)
**Time:** 10 minutes

**Steps:**
1. Edit the `alertmanager-config` ConfigMap in `k8s/base/observability/alertmanager.yaml` (`route`, `inhibit_rules`, `receivers`). Never put a webhook URL or key in this file; mount it from a Secret like `alertmanager-slack`.
2. Note the active silences (the restart deletes them):
   ```bash
   kubectl exec -n monitoring deploy/alertmanager -- amtool silence query --alertmanager.url=http://localhost:9093
   ```
3. Apply and restart (the config is mounted with `subPath`):
   ```bash
   kubectl apply -k k8s/base/observability
   kubectl rollout restart deployment/alertmanager -n monitoring
   kubectl rollout status deployment/alertmanager -n monitoring
   ```
4. Check that the new config loaded, then re-create the silences ([§5](#5-silence-and-acknowledge-alerts)):
   ```bash
   kubectl exec -n monitoring deploy/alertmanager -- amtool check-config /etc/alertmanager/alertmanager.yml
   ```
   Expected: `SUCCESS`.

**Verify:**
- `http://localhost:9093/#/status` (with the port-forward from §5) shows the new config.

**Rollback:**
- `git checkout -- k8s/base/observability/alertmanager.yaml`, then repeat step 3.

---

## 7. Grafana access and key dashboards

| Item | Value |
|------|-------|
| Port-forward | `kubectl port-forward -n monitoring svc/grafana 3000:3000` |
| URL | `http://localhost:3000` |
| Credentials | Secret `grafana-admin` in namespace `monitoring`, keys `admin-user` and `admin-password`. Created by hand at install time, never in Git. How to read them: [onboarding.md §3.2](./onboarding.md#32-check-the-dashboards). |
| Data sources | Prometheus (default) and Loki, provisioned automatically |

Dashboards are in the **Petclinic** folder. They are provisioned from `k8s/base/observability/grafana-dashboards/*.json` and cannot be saved from the UI; change the JSON file and re-apply.

| Dashboard | What it shows | Use it when |
|-----------|---------------|-------------|
| **Petclinic - Service Overview** | Up/down status, RPS and 5xx error rate of the 5 scraped services | First stop for any alert |
| **Petclinic - api-gateway**, **- customers-service**, **- visits-service**, **- vets-service**, **- genai-service** | Request rate, 5xx error rate, p95/p99 latency of one service | HighErrorRate, HighLatency |
| **Petclinic - JVM Metrics** | Heap used, GC pause time, average GC pause, live threads | Memory or GC suspicion, JVMOutOfMemory |

No dashboard exists for config-server, discovery-server or admin-server ([Known gaps](#1-known-gaps-read-first)).

---

## 8. Loki in Grafana Explore (LogQL)

FluentBit (DaemonSet) ships container logs from every node to Loki. Each log stream has three labels: `namespace`, `pod`, `container` (the container name is the service name). Retention: 7 days in dev.

**Steps:**
1. Open Grafana ([§7](#7-grafana-access-and-key-dashboards)), click **Explore**, choose the **Loki** data source.
2. Set the time range (top right), switch the query editor to **Code**, paste a query, click **Run query**.

A LogQL query starts with a **stream selector** in `{}` (labels only), then optional **line filters**: `|=` contains, `!=` does not contain, `|~` matches a regex, `!~` does not match. Wrapping it in `rate(...)`, `count_over_time(...)` and `sum by (...)` turns lines into numbers for a graph.

**Examples (petclinic):**

| Goal | Query |
|------|-------|
| All logs of one service | `{namespace="petclinic-dev", container="customers-service"}` |
| Errors of one service | `{namespace="petclinic-dev", container="customers-service"} \|= "ERROR"` |
| Exceptions in the gateway, case-insensitive | `{namespace="petclinic-dev", container="api-gateway"} \|~ "(?i)exception"` |
| Out-of-memory errors in any petclinic namespace (what JVMOutOfMemory checks) | `{namespace=~"petclinic-.*"} \|= "OutOfMemoryError"` |
| Database connection problems | `{namespace="petclinic-dev", container=~"customers-service\|visits-service\|vets-service"} \|~ "(?i)(connection refused\|communications link failure\|hikari)"` |
| ERROR lines per second, by service (what LogErrorSpike checks) | `sum by (container) (rate({namespace="petclinic-dev"} \|= "ERROR" [5m]))` |
| ERROR count per service over 1 hour (set the range to 1h) | `sum by (container) (count_over_time({namespace="petclinic-dev"} \|= "ERROR" [1h]))` |
| Logs of one pod (after a restart or OOM) | `{namespace="petclinic-dev", pod="{pod-name}"}` |

In the tables above, `\|` is an escaped `|` for Markdown; type a plain `|` in Grafana.

Replace `petclinic-dev` with `petclinic-prod` for prod. Get pod names with `kubectl get pods -n petclinic-{env}`.

Live logs with kubectl, and a check that Loki receives logs: [runbook.md § Access logs](./runbook.md#procedure-access-logs).

---

## 9. Related docs

| Doc | Use it for |
|-----|-----------|
| [incident-playbook.md](./incident-playbook.md) | Severity, escalation, contacts, diagnosis scenarios, RCA template |
| [runbook.md](./runbook.md) | Restart, scale, access logs ([Day-2 Operations](./runbook.md#day-2-operations-petplat-78)), Epic 11 node-count notes ([Observability](./runbook.md#observability-epic-11)) |
| [onboarding.md §3](./onboarding.md#3-explore-the-running-app-dashboards-logs) | First look at Grafana, Prometheus, Alertmanager and Zipkin UIs |
| [technical-spec.md § Observability](./technical-spec.md#observability) | Source values for scrape targets, retention, rules and routing |
| `k8s/base/observability/` | The manifests; each file header records its decisions and deviations |
