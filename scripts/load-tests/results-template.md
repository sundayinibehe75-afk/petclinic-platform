# Load Test Results — {date} (PETPLAT-102)

Copy this file to `docs/load-test-results-{date}.md` and fill it in on bring-up day. How to run and collect each number: [README.md](README.md).

## Setup

| Item | Value |
|------|-------|
| Date / time (UTC) | TBD |
| Environment | `petclinic-dev` |
| Platform commit | TBD (`git rev-parse --short HEAD`) |
| Service image tags | TBD (`grep '^  tag:' helm-values/*.yaml`) |
| Nodes | TBD (count × type, `kubectl get nodes -L node.kubernetes.io/instance-type,karpenter.sh/capacity-type`) |
| Replicas per service | TBD (dev: 1 each, no HPA) |
| RDS | `db.t4g.micro`, TBD GB, storage type TBD (module default: 20 GB `gp2` = 100 baseline IOPS, bursts to 3,000 on credits) |
| k6 | v2.4.0, in-cluster Job (`run-in-cluster.sh`) |

## Runs

One row per run. Values from the k6 summary in `scripts/load-tests/results/*.log`.

| # | Script | VUs per scenario (total) | Steady | RPS (`http_reqs`/s) | p95 | p99 | Error rate | Thresholds |
|---|--------|--------------------------|--------|---------------------|-----|-----|------------|------------|
| 1 | all-scenarios | 5 (20) | 5m | TBD | TBD | TBD | TBD | TBD |
| 2 | all-scenarios | 10 (40) | 5m | TBD | TBD | TBD | TBD | TBD |
| 3 | all-scenarios | 20 (80) | 5m | TBD | TBD | TBD | TBD | TBD |
| 4 | all-scenarios | 40 (160) | 5m | TBD | TBD | TBD | TBD | TBD |

### Per scenario at target load (run # TBD)

| Scenario | RPS | p95 | p99 | Error rate |
|----------|-----|-----|-----|------------|
| list owners | TBD | TBD | TBD | TBD |
| create visit | TBD | TBD | TBD | TBD |
| get vets | TBD | TBD | TBD | TBD |
| API gateway routing | TBD | TBD | TBD | TBD |

## Baseline (AC)

| Measure | Value |
|---------|-------|
| **Max RPS** (last run with all thresholds met) | TBD |
| **Target load** (defined as) | TBD (e.g. run 1, 20 VUs) |
| **p99 latency at target load** | TBD |
| p95 latency at target load | TBD |
| First threshold to fail (run #, which metric) | TBD |

## Resource utilization (steady phase of run # TBD)

| Service | CPU used (max) / request / limit | Memory used (max) / limit | Restarts | Notes |
|---------|----------------------------------|---------------------------|----------|-------|
| api-gateway | TBD / 200m / 1000m | TBD / 512Mi | TBD | |
| customers-service | TBD / 100m / 500m | TBD / 512Mi | TBD | |
| visits-service | TBD / 100m / 500m | TBD / 512Mi | TBD | |
| vets-service | TBD / 100m / 500m | TBD / 512Mi | TBD | |
| config-server | TBD / 100m / 500m | TBD / 512Mi | TBD | |
| discovery-server | TBD / 100m / 500m | TBD / 512Mi | TBD | |
| genai-service | TBD / 100m / 500m | TBD / 512Mi | TBD | not under load |
| admin-server | TBD / 100m / 500m | TBD / 512Mi | TBD | |

| Node | CPU % (max) | Memory % (max) |
|------|-------------|----------------|
| TBD | TBD | TBD |

| RDS metric (max in the test window) | Value |
|------------------------------------|-------|
| CPUUtilization | TBD |
| DatabaseConnections | TBD |
| ReadIOPS / WriteIOPS | TBD / TBD (sustained above the gp2 baseline uses burst credits: check `BurstBalance`) |
| ReadLatency / WriteLatency | TBD / TBD |
| FreeableMemory | TBD |
| BurstBalance (min) | TBD |

## Bottlenecks

What limited the maximum RPS, with the evidence (metric, dashboard, log line). Things to check: CPU throttling at the 500m limit, heap/GC pauses near the 512Mi limit, Hikari connection pool waits, RDS CPU or IOPS, gateway timeouts or circuit breaker, list-owners response size growing with the data.

1. TBD
2. TBD

## Capacity recommendations

| Item | Recommendation | Based on |
|------|----------------|----------|
| Pods per service | TBD (per service, for the target load and for the max RPS) | TBD |
| HPA (prod) min/max, CPU target | TBD (today: 2–6 api-gateway, 2–4 domain services, 70%) | TBD |
| Resource requests/limits | TBD (keep / change) | TBD |
| Node count and type | TBD (today: 2 × t4g.small + Karpenter) | TBD |
| RDS IOPS / instance class | TBD (today: db.t4g.micro) | TBD |
| ResourceQuota (PETPLAT-89) | TBD (still fits? today 4 CPU / 4Gi / 30 pods requests) | TBD |

## Follow-ups

- TBD
