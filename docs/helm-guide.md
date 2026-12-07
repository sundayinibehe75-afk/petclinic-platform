# Helm Guide: petclinic-service chart

**Last Updated:** 2026-12-07

**Purpose:** How the generic Helm chart and the `helm-values/` files fit together, and how to deploy, add or change a service with them (PETPLAT-111). The deployment itself is done by ArgoCD (E-17); manual Helm commands are for testing and break-glass use.

## Table of Contents

1. [Chart structure](#1-chart-structure)
2. [Values hierarchy and merge order](#2-values-hierarchy-and-merge-order)
3. [How to: deploy a service manually with Helm](#3-how-to-deploy-a-service-manually-with-helm)
4. [How to: add a new service](#4-how-to-add-a-new-service)
5. [How to: change resources, replicas or environment variables](#5-how-to-change-resources-replicas-or-environment-variables)
6. [Integration with ArgoCD (E-17)](#6-integration-with-argocd-e-17)

Related: [ADR-0007 Helm over plain K8s YAML](technical-spec.md#adr-index), [spec: Helm Charts](technical-spec.md#helm-charts), PETPLAT-107 to PETPLAT-111.

---

## 1. Chart structure

One generic chart deploys any of the 8 services. Everything that differs between services or environments is in values files; the templates contain no service names and no environment values.

```
helm/petclinic-service/
├── Chart.yaml              # name: petclinic-service, version: 0.1.0
├── values.yaml             # Chart defaults, common to all services
└── templates/
    ├── _helpers.tpl        # Names, labels, image reference, probes, values merge
    ├── deployment.yaml     # Deployment: probes, resources, env, init containers, securityContext
    ├── service.yaml        # ClusterIP Service, port name "http"
    ├── configmap.yaml      # Non-secret settings (configData), loaded with envFrom
    ├── serviceaccount.yaml # ServiceAccount (IRSA annotation if serviceAccount.annotations is set)
    ├── hpa.yaml            # Only if autoscaling.enabled
    ├── pdb.yaml            # Only if podDisruptionBudget.enabled
    └── NOTES.txt           # Printed after helm install/upgrade

helm-values/
├── config-server.yaml      # One file per service: ports, image name + tag,
├── discovery-server.yaml   #   Spring profiles, configData, secrets, probes,
├── api-gateway.yaml        #   init containers, resources
├── customers-service.yaml
├── visits-service.yaml
├── vets-service.yaml
├── genai-service.yaml
├── admin-server.yaml
├── dev.yaml                # Per-environment: namespace, ECR registry, RDS URL, 1 replica, no HPA/PDB
└── prod.yaml               # Per-environment: same keys + services: map (replicas, HPA, PDB, limits per service)
```

What each release renders:

| Resource | Always | Notes |
|----------|--------|-------|
| ServiceAccount | Yes | Named after the service |
| ConfigMap | If `configData` is set | All 8 services set it (`CONFIG_SERVER_URL`) |
| Service | Yes | ClusterIP, `service.port` -> container port `http` |
| Deployment | Yes | Startup, readiness and liveness probes; wait-for init containers |
| HorizontalPodAutoscaler | Prod: api-gateway, customers, visits, vets, genai | CPU 70% |
| PodDisruptionBudget | Prod: config, discovery, api-gateway, customers, visits, vets | `minAvailable: 1` |

Key values (full list with comments: `helm/petclinic-service/values.yaml`):

| Key | Set in | Meaning |
|-----|--------|---------|
| `name` | service file | Service name; used for every resource name and the DNS name (`config-server:8888`). Not the release name. |
| `component` | service file | `app.kubernetes.io/component`: `infrastructure`, `backend` or `frontend` |
| `image.name`, `image.tag` | service file | ECR image name and commit SHA (CI updates the tag) |
| `image.registry` | env file | `787235390442.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}` |
| `containerPort`, `service.port` | service file | Container and Service port |
| `springProfiles` | service file | `SPRING_PROFILES_ACTIVE` |
| `configData` | service file | ConfigMap entries; values are rendered with `tpl` |
| `env` | service file | Extra plain env vars (Kubernetes `EnvVar` list) |
| `secrets` | service file | `{name, secretName, key}` -> env var from a Kubernetes Secret (synced by ESO) |
| `initContainers` | service file | `{name, url}` -> busybox container that waits until the URL answers |
| `database.jdbcUrl` | env file | RDS JDBC URL, used by `configData.SPRING_DATASOURCE_URL` |
| `namespace` | env file | Namespace written into every resource |
| `services.<name>` | env file | Per-service overrides for that environment (see section 2) |

Labels on every resource: `app.kubernetes.io/name`, `instance`, `version` (image tag), `component`, `part-of: petclinic`, `managed-by: Helm`, `helm.sh/chart`. The selector uses only `app.kubernetes.io/name`, identical to the original `k8s/base/` manifests, because selectors are immutable.

## 2. Values hierarchy and merge order

Later wins:

```
1. helm/petclinic-service/values.yaml          chart defaults
2. helm-values/{service}.yaml                  per-service
3. helm-values/{env}.yaml                      per-environment (top level)
4. helm-values/{env}.yaml -> services.{name}   per-environment, per-service
5. --set on the command line                   manual overrides only
```

In short: **defaults < per-service < per-environment**.

Levels 1 to 3 are Helm's normal merge of `-f` files (maps are merged key by key, lists are replaced). Level 4 is done by the chart:

- `prod.yaml` is the same file for all 8 services, so a top-level key in it applies to all of them. Prod needs different settings per service (replicas, HPA range, PDB), so `prod.yaml` has a `services:` map keyed by the service `name`.
- The helper `petclinic.values` in `templates/_helpers.tpl` takes the merged values and lays `services.<name>` on top. Only the entry matching this release's `name` is used.
- An entry under `services:` can switch a feature **on** or set a value; it cannot switch one **off** (the merge skips `false`, `0` and `""`). Keep features off at the top level of the env file and turn them on per service.

`configData` values are rendered with `tpl`, so a service file can use a value that only the env file knows. `helm-values/customers-service.yaml` has:

```yaml
configData:
  SPRING_DATASOURCE_URL: "{{ .Values.database.jdbcUrl }}"
```

and `dev.yaml` / `prod.yaml` set `database.jdbcUrl` to that environment's RDS endpoint.

Check what a release will get:

```bash
helm template customers-service helm/petclinic-service/ -n petclinic-prod \
  -f helm-values/customers-service.yaml \
  -f helm-values/prod.yaml
```

## 3. How to: deploy a service manually with Helm

Normally ArgoCD deploys (section 6). Use this to test a chart change in dev.

**Before:** the namespace and the ExternalSecrets must exist (the pods read the `rds-credentials` and `openai-api-key` Secrets). ESO and the ClusterSecretStore are installed as described in `docs/runbook.md`. The ExternalSecret files in `k8s/base/external-secrets/` target `petclinic-dev`:

```bash
kubectl apply -f k8s/base/namespaces.yaml
kubectl apply -f k8s/base/external-secrets/
```

**Deploy** (example: customers-service to dev; replace the service name and `dev` as needed):

```bash
helm upgrade --install customers-service helm/petclinic-service/ \
  -n petclinic-dev \
  -f helm-values/customers-service.yaml \
  -f helm-values/dev.yaml
```

To deploy a different image than the one in the values file, add `--set image.tag=<sha>`. The next ArgoCD sync puts the Git value back.

Services start in order through init containers (config-server, then discovery-server, then the rest; visits-service also waits for customers-service), so you can install them in any order.

**Verify:**

```bash
kubectl -n petclinic-dev rollout status deployment/customers-service --timeout=6m
helm -n petclinic-dev status customers-service
```

**Roll back:**

```bash
helm -n petclinic-dev history customers-service
helm -n petclinic-dev rollback customers-service <revision>
```

If the service's objects were created earlier with `kubectl apply -k k8s/overlays/{env}`, `helm install` refuses to take them over ("invalid ownership metadata"). Let ArgoCD take them over (section 6) instead.

## 4. How to: add a new service

Example: a new service `billing-service` on port 8085 that uses MySQL.

1. Push its image to ECR (`petclinic-{env}/billing-service`); the ECR repositories are created by `terraform/modules/ecr/`.

2. Create `helm-values/billing-service.yaml`. Copy the closest existing file (`customers-service.yaml` for a MySQL service) and change:

   ```yaml
   name: billing-service
   component: backend
   image:
     name: billing-service
     tag: "<commit-sha>"
   containerPort: 8085
   service:
     port: 8085
   springProfiles: "docker,mysql"
   configData:
     CONFIG_SERVER_URL: "http://config-server:8888"
     SPRING_DATASOURCE_URL: "{{ .Values.database.jdbcUrl }}"
   secrets:
     - name: SPRING_DATASOURCE_USERNAME
       secretName: rds-credentials
       key: username
     - name: SPRING_DATASOURCE_PASSWORD
       secretName: rds-credentials
       key: password
   initContainers:
     - name: wait-for-config-server
       url: http://config-server:8888/actuator/health
     - name: wait-for-discovery-server
       url: http://discovery-server:8761/actuator/health
   ```

   Keep `resources` and `probes` as in the copied file unless the service needs something else.

3. If it needs prod settings different from the defaults (more replicas, HPA, PDB, larger limits), add an entry under `services:` in `helm-values/prod.yaml`:

   ```yaml
   services:
     billing-service:
       replicaCount: 2
       podDisruptionBudget:
         enabled: true
         minAvailable: 1
   ```

4. Add the service to `ALL_SERVICES` and to the expectation functions (`port_of`, `profiles_of`, `inits_of`, ...) in `scripts/validate-helm.sh`, then run:

   ```bash
   scripts/validate-helm.sh --service billing-service
   ```

5. Add one ArgoCD Application per environment: `k8s/argocd/applications/dev/billing-service.yaml` and `k8s/argocd/applications/prod/billing-service.yaml`, copied from an existing service, with the name and the first value file changed (template in section 6).

6. If the service calls AWS APIs, set `serviceAccount.annotations` in its values file to its IRSA role:

   ```yaml
   serviceAccount:
     annotations:
       eks.amazonaws.com/role-arn: arn:aws:iam::787235390442:role/petclinic-{env}-billing-service
   ```

## 5. How to: change resources, replicas or environment variables

Decide first whether the change is for **one service in all environments** (service file), **all services in one environment** (top level of the env file) or **one service in one environment** (`services.<name>` in the env file).

| Change | Where |
|--------|-------|
| Requests/limits of a service, everywhere | `resources` in `helm-values/{service}.yaml` |
| Prod limits of a service | `services.<name>.resources.limits` in `helm-values/prod.yaml` |
| Replicas in dev (all services) | `replicaCount` in `helm-values/dev.yaml` |
| Replicas of one service in prod | `services.<name>.replicaCount` in `helm-values/prod.yaml` |
| HPA range of one service in prod | `services.<name>.autoscaling` in `helm-values/prod.yaml` |
| Non-secret env var | `configData` in `helm-values/{service}.yaml` (ConfigMap) |
| Env var computed from other values | `configData` with `{{ .Values.... }}` |
| Env var that must not go in a ConfigMap | `env` list in `helm-values/{service}.yaml` |
| Secret env var | Add the key to the ExternalSecret in `k8s/base/external-secrets/`, then a `secrets` entry in the service file |
| Spring profiles | `springProfiles` in `helm-values/{service}.yaml` |

Example: give vets-service a 1Gi memory limit in prod only. In `helm-values/prod.yaml`:

```yaml
services:
  vets-service:
    resources:
      limits:
        memory: 1Gi
```

Example: add a non-secret env var to api-gateway everywhere. In `helm-values/api-gateway.yaml`:

```yaml
configData:
  CONFIG_SERVER_URL: "http://config-server:8888"
  DISCOVERY_SERVER_URL: "http://discovery-server:8761/eureka/"
  LOGGING_LEVEL_ROOT: "INFO"
```

`configData`, `env`, `secrets` and `initContainers` are maps or lists that a later file replaces as a whole (lists) or merges key by key (`configData`). When you override a list in an env file, repeat every entry.

A ConfigMap change does not restart the pods by itself. After ArgoCD syncs it, restart the service:

```bash
kubectl -n petclinic-dev rollout restart deployment/api-gateway
```

After any change, render and check it before committing:

```bash
scripts/validate-helm.sh --service api-gateway
```

## 6. Integration with ArgoCD (E-17)

ArgoCD deploys every service: one `Application` per service per environment (16 in total) in `k8s/argocd/applications/{dev,prod}/`. Each one points at the chart and lists the two value files in merge order:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: customers-service-dev          # {service}-{env}
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/{your-username}/petclinic-platform.git
    targetRevision: main
    path: helm/petclinic-service
    helm:
      valueFiles:                      # relative to the chart path
        - ../../helm-values/customers-service.yaml
        - ../../helm-values/dev.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: petclinic-dev           # must match `namespace` in the env file
  syncPolicy:                          # dev only; prod has no automated block
    automated:
      prune: true
      selfHeal: true
```

How the pieces connect:

- **Image updates:** CI builds and pushes the image, then commits the new SHA to `image.tag` in `helm-values/{service}.yaml` (`yq -i '.image.tag = "<sha>"'`). ArgoCD sees the commit and syncs dev automatically; prod waits for a manual sync in the ArgoCD UI or `argocd app sync {service}-prod`.
- **Shared tag:** dev and prod read the tag from the same service file. A tag commit deploys to dev at once and is queued for prod until someone syncs it.
- **Release name:** ArgoCD uses the Application name (`customers-service-dev`) as the Helm release name. Resource names come from `name` in the values file, not from the release name, so the objects are still called `customers-service` and the in-cluster DNS names do not change.
- **Taking over existing objects:** ArgoCD applies the rendered manifests and labels them as its own, so it can take over the objects deployed earlier with `kubectl apply -k`. The selectors are unchanged (`app.kubernetes.io/name` only), so the Deployments are updated in place.
- **HPA and replicas:** in prod the Deployment sets `replicas` and an HPA also manages it. A sync resets the count to `replicaCount` until the HPA scales again. If that causes problems, add `ignoreDifferences` for `/spec/replicas` on the Deployment in the prod Applications.
- **Not in the chart:** the namespaces (`k8s/base/namespaces.yaml`), the ExternalSecrets and ClusterSecretStore (`k8s/base/external-secrets/`) and the Ingress (`k8s/base/ingress/`) are applied on their own.
