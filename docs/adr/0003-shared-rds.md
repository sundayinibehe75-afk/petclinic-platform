# ADR-0003: Shared RDS instance for all services

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
Three services store data in MySQL: `customers-service`, `visits-service` and `vets-service`. The application (read-only for this project) is written for one shared `petclinic` schema: `visits.pet_id` has a foreign key to `pets.id`, which belongs to `customers-service` (see ADR-0012). The options were one RDS instance per service (database-per-service) or one instance with one shared database.

**Decision:**
Use **one RDS MySQL instance per environment** (`petclinic-{env}-mysql`, `db.t4g.micro`, `terraform/modules/rds/`, PETPLAT-22..27) with one database, `petclinic`, shared by the three services. The master credentials are generated with `random_password` and stored in Secrets Manager as `petclinic/{env}/rds-credentials` (ADR-0010).

**Consequences:**
- Positive: matches the application's design (cross-service foreign keys work); one instance to back up, patch and pay for; fits the free-tier instance class.
- Negative: the services are coupled at the database level. A schema change or heavy load from one service affects the others, and the services cannot be scaled or moved independently.
- Negative: all three services use the same (master) user; see ADR-0012 for the per-service-user recommendation.
- Deviation from the spec: engine **MySQL 8.4** (LTS) instead of `8.0` (spec: Instance Configuration), with `engine_lifecycle_support = open-source-rds-extended-support-disabled`. MySQL 8.0 on RDS has been in paid extended support since 2026-08-01.
- Deviation from the spec: `max_allocated_storage = 30` GB instead of 20 GB, so storage autoscaling is actually enabled (with max equal to allocated, autoscaling is off).
