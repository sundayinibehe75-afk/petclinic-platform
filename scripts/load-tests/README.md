# Load Tests (PETPLAT-102)

Load tests for the petclinic API with [k6](https://grafana.com/docs/k6/latest/) v2.4.0. They run inside the cluster as a Job and call api-gateway directly, so the results are not skewed by the internet path or the ALB. Results go into [results-template.md](results-template.md), copied and filled in on bring-up day.

## Files

| File | What it is |
|------|-----------|
| `common.js` | Parameters, load profile, thresholds, request helpers, test data setup |
| `list-owners.js` | Scenario "list owners" |
| `create-visit.js` | Scenario "create visit" |
| `get-vets.js` | Scenario "get vets" |
| `gateway-routing.js` | Scenario "API gateway routing" |
| `all-scenarios.js` | All four at once (the baseline mix) |
| `run-in-cluster.sh` | Runs one of the scripts as a k6 Job in the `load-test` namespace |
| `k8s/namespace.yaml` | The `load-test` namespace (PSA `restricted`) |
| `k8s/job.yaml` | The k6 Job (template, filled in by `run-in-cluster.sh`) |
| `k8s/allow-load-test-ingress.yaml` | Temporary NetworkPolicy, applied and removed by `run-in-cluster.sh` |
| `results/` | Logs saved by `run-in-cluster.sh`; not committed (`results/.gitignore`). The evidence is the filled-in results template |
| `results-template.md` | Template for the AC results |

## Scenarios

All requests go through api-gateway. The genai route is never called: the chat endpoint costs OpenAI money.

| Scenario | Requests per iteration | Service and database work |
|----------|------------------------|---------------------------|
| list owners | `GET /api/customer/owners` | customers-service: all owners with their pets (RDS read; grows with the data) |
| create visit | `POST /api/visit/owners/{id}/pets/{id}/visits` | visits-service: one INSERT |
| get vets | `GET /api/vet/vets` | vets-service: served from its Caffeine cache after the first call, so this measures the gateway and service, not RDS |
| API gateway routing | `GET /api/gateway/owners/{id}` (gateway calls customers + visits), `GET /api/customer/petTypes`, `GET /api/visit/pets/visits?petId=`, `GET /api/vet/vets` | Every gateway route except genai, plus the gateway's own aggregating endpoint |

Each virtual user (VU) waits `THINK_TIME` (1 s) between iterations, so one VU makes about 1 iteration per second.

**Pass/fail thresholds**, per scenario, from the spec alert rules: p95 latency < 500 ms (HighLatency) and error rate < 5% (HighErrorRate), plus 95% of checks passing. A crossed threshold makes k6 exit with 99 (the Job shows `Failed`), but the run continues to the end. The summary also shows p99.

## Parameters

| Variable | Default | Meaning |
|----------|---------|---------|
| `BASE_URL` | `http://api-gateway.petclinic-dev:8080` | api-gateway URL |
| `VUS` | `5` | VUs per scenario in the steady phase (`all-scenarios.js`: 4 × `VUS` in total) |
| `RAMP_UP` / `STEADY` / `RAMP_DOWN` | `1m` / `5m` / `1m` | Load profile: ramp up to `VUS`, hold, ramp down to 0 (7.5 minutes in total) |
| `THINK_TIME` | `1` | Seconds between iterations per VU |
| `ALLOW_PROD` | not set | Must be `true` for a target containing `prod`; otherwise the test refuses to start |

With the defaults, `all-scenarios.js` runs 20 VUs and about 35 requests per second (gateway-routing makes 4 requests per iteration). That is deliberately modest for one `db.t4g.micro` and `t4g.small` nodes; raise `VUS` step by step (see [Finding the maximum RPS](#finding-the-maximum-rps)).

## Before you run

- Dev is up and healthy: `./scripts/smoke-test.sh petclinic-dev` passes.
- Grafana is open on the service dashboards (`kubectl port-forward -n monitoring svc/grafana 3000:3000`).
- The HighLatency and HighErrorRate alerts may fire during the test and send to Slack. Tell the channel first.
- **Test data:** the app has no DELETE endpoints. Each run leaves 2 owners (first name `Loadtest`), 2 pets and one visit per create-visit iteration in the database (about 1,800 visits for a default run of `create-visit.js` or `all-scenarios.js`). Accepted for dev. Prod is not deployed; decide before any prod run.

## Run in the cluster (recommended)

```bash
./scripts/load-tests/run-in-cluster.sh all-scenarios 5            # baseline, 7.5 minutes
STEADY=10m ./scripts/load-tests/run-in-cluster.sh list-owners 10  # one scenario, longer
```

The script creates the `load-test` namespace and the `k6-scripts` ConfigMap, applies the temporary NetworkPolicy in `petclinic-dev`, replaces any earlier k6 Job, follows the log, saves it to `results/{time}-{scenario}-vus{N}.log` and removes the NetworkPolicy again (also on Ctrl-C or an error). Exit code 0 means all thresholds were met.

### Why the platform controls allow it

| Control | Effect on the load test |
|---------|------------------------|
| NetworkPolicies (PETPLAT-67) | `allow-api-gateway` admits 8080 only from the VPC CIDR, Prometheus and admin-server. The k6 pod's IP is in the VPC CIDR too, but whether an `ipBlock` rule matches pod traffic is implementation-defined in Kubernetes. So `run-in-cluster.sh` adds `allow-load-test-to-api-gateway` for the run: the k6 pod in `load-test` may reach api-gateway on 8080, nothing else. api-gateway reaches the domain services as always (`allow-domain-services`, `allow-egress`). The `load-test` namespace has no policies, so k6's own egress (DNS, api-gateway) is open. |
| ResourceQuota (PETPLAT-89) | The quota exists only in `petclinic-dev`/`petclinic-prod`; the k6 pod runs in `load-test` and does not count against it. Dev has no HPA, so the load creates no new pods in `petclinic-dev` either. The k6 pod sets its own requests/limits (250m/256Mi, 1 CPU/512Mi). |
| Pod Security (PETPLAT-101) | `load-test` enforces `restricted`. The k6 pod meets it: runs as UID 12345, `runAsNonRoot`, `RuntimeDefault` seccomp, no privilege escalation, drops ALL, read-only root filesystem, only `configMap` and `emptyDir` volumes, no ServiceAccount token. The petclinic namespaces' PSA is unchanged. |

## Run locally (optional)

For a quick check of the scripts, not for the baseline numbers (a port-forward tunnels everything through one connection and the API server):

```bash
kubectl port-forward -n petclinic-dev svc/api-gateway 8080:8080
k6 run -e BASE_URL=http://127.0.0.1:8080 -e VUS=2 -e STEADY=30s scripts/load-tests/all-scenarios.js
```

A port-forward is not affected by the NetworkPolicies.

## Finding the maximum RPS

Run `all-scenarios` with more users each time, and stop at the first run where a threshold fails or errors appear:

| Step | Command | VUs in total |
|------|---------|--------------|
| 1 | `run-in-cluster.sh all-scenarios 5` | 20 |
| 2 | `run-in-cluster.sh all-scenarios 10` | 40 |
| 3 | `run-in-cluster.sh all-scenarios 20` | 80 |
| 4 | `run-in-cluster.sh all-scenarios 40` | 160 |

The maximum RPS is `http_reqs` (per second) of the last run that passed. Leave 2 to 3 minutes between runs so the services settle.

## Collecting resource utilization

During the steady phase of each run:

```bash
kubectl top pods -n petclinic-dev
kubectl top nodes
kubectl get pods -n petclinic-dev   # restarts (OOMKilled?)
```

Grafana: CPU, heap and GC per service (JVM dashboard), RPS and p95/p99 per service.

RDS, from CloudWatch for the test window (set the times in UTC):

```bash
for m in CPUUtilization DatabaseConnections ReadIOPS WriteIOPS ReadLatency WriteLatency FreeableMemory; do
  echo "$m: $(aws cloudwatch get-metric-statistics --region eu-central-1 --namespace AWS/RDS \
    --metric-name "$m" --dimensions Name=DBInstanceIdentifier,Value=petclinic-dev-mysql \
    --start-time 2026-12-20T10:00:00Z --end-time 2026-12-20T10:10:00Z --period 60 \
    --statistics Maximum --query 'max(Datapoints[].Maximum)' --output text)"
done
```

For `BurstBalance` the minimum matters (gp2 storage: below 100% means IOPS above the baseline were used): run the same command with `--statistics Minimum --query 'min(Datapoints[].Minimum)'`.

## After the test

```bash
kubectl delete namespace load-test
kubectl get networkpolicy allow-load-test-to-api-gateway -n petclinic-dev   # expected: NotFound
```

If `run-in-cluster.sh` was killed hard (so its cleanup did not run), remove the policy by hand:

```bash
kubectl delete networkpolicy allow-load-test-to-api-gateway -n petclinic-dev
```

## Checking the scripts offline

```bash
k6 inspect --execution-requirements scripts/load-tests/all-scenarios.js   # parses, resolves imports, prints options
bash -n scripts/load-tests/run-in-cluster.sh && shellcheck scripts/load-tests/run-in-cluster.sh
```
