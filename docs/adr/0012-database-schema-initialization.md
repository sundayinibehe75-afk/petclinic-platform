# ADR-0012: Database schema initialization via Spring Boot auto-init

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
Three services store data in MySQL: customers, vets and visits. They share **one** database, `petclinic`, on the RDS instance `petclinic-{env}-mysql` (ADR-0003). They have to share it because `visits.pet_id` has a foreign key to `pets.id`, and `pets` belongs to the customers service.

The schemas ship inside each service's jar. The application repo (`spring-petclinic-microservices`) is read-only for this project.

| Service | Script (in the jar, `classpath:db/mysql/`) | Tables |
|---------|-------------------------------------------|--------|
| customers-service | `schema.sql`, `data.sql` | `types`, `owners`, `pets` |
| vets-service | `schema.sql`, `data.sql` | `vets`, `specialties`, `vet_specialties` |
| visits-service | `schema.sql`, `data.sql` | `visits` (FK `pet_id` → `pets.id`) |

That is 7 tables in total. Every `schema.sql` starts with `CREATE DATABASE IF NOT EXISTS petclinic; USE petclinic;` and uses `CREATE TABLE IF NOT EXISTS`. Every `data.sql` uses `INSERT IGNORE`. Running the scripts again is therefore harmless.

Order matters: **customers first** (it creates `pets`), then vets (independent), then **visits** (it needs `pets`). If visits starts against an empty database, its `CREATE TABLE visits` fails on the foreign key.

We considered three options:
1. **Spring Boot auto-init:** each service runs its own scripts on startup (`spring.sql.init.mode=always` with the `mysql` profile).
2. **Manual run:** an operator runs the three scripts with the `mysql` CLI after the first apply.
3. **Init Job/container:** a Kubernetes Job (or an init container) runs the scripts before the services start.

**Decision:**
Use **option 1, Spring Boot auto-init**, as the spec requires.

- **Database:** Terraform creates the empty `petclinic` database (`db_name = "petclinic"` in `terraform/modules/rds/`, PETPLAT-22). Every service connects to that same database.
- **Spring profiles:** the three database services run with `SPRING_PROFILES_ACTIVE=docker,mysql`. The `mysql` profile in the config-server repo turns on `spring.sql.init.mode=always` and points `schema.sql` and `data.sql` at `db/mysql/`.
- **Connection settings:** these Kubernetes environment variables override the config-server defaults:

  | Variable | Value | Source |
  |----------|-------|--------|
  | `SPRING_DATASOURCE_URL` | `jdbc:mysql://{rds-endpoint}:3306/petclinic` | ConfigMap (`terraform output -raw rds_jdbc_url`) |
  | `SPRING_DATASOURCE_USERNAME` | key `username` | K8s Secret `rds-credentials` (ExternalSecret → `petclinic/{env}/rds-credentials`) |
  | `SPRING_DATASOURCE_PASSWORD` | key `password` | same Secret |

- **Startup order:** the order comes from deployment, not from the scripts. customers-service must be Ready before visits-service starts. visits-service gets an init container that waits for customers-service (the same pattern as config-server → discovery-server). It will be added in `helm-values/visits-service.yaml` when the Helm values are written.
- **TLS:** the parameter group sets `require_secure_transport = 1`. MySQL Connector/J negotiates TLS by default, so the URL needs no extra flags. Add `?sslMode=VERIFY_IDENTITY` once the RDS CA bundle is mounted.

**Consequences:**
- Positive: no extra tooling, and the schema always matches the deployed code. A fresh environment builds itself on first boot. The scripts are idempotent, so restarts are safe.
- Positive: a single source of truth. The schema lives in the application jars, not copied into this repo.
- Negative: services run with the RDS **master** user, which can run DDL. For real production, create a per-service user with only DML rights and run DDL from a migration tool such as Flyway or Liquibase.
- Negative: changes to existing tables are not handled. `CREATE TABLE IF NOT EXISTS` never alters a table that already exists, so a schema change needs a migration tool or a manual step.
- Negative: if visits-service starts first on an empty database, it crash-loops until customers-service has created `pets`. The init container prevents this, and Kubernetes restarts would recover it anyway.

**Verification (PETPLAT-24 "Tested", done after the services are deployed):** see `docs/runbook.md` → "RDS: Connect to the database from the cluster". Expect `SHOW TABLES;` in `petclinic` to list the 7 tables.
