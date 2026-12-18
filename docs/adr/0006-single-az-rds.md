# ADR-0006: Single-AZ RDS for both environments

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
Multi-AZ RDS keeps a standby in a second AZ and fails over automatically, but it doubles the RDS cost and is not free-tier eligible. This is a learning project: dev and prod both use `db.t4g.micro` for cost reasons (spec: RDS Database), and an outage of the database is acceptable.

**Decision:**
Run RDS **single-AZ in both environments** (`multi_az = false`, `terraform/modules/rds/`, PETPLAT-22). The DB subnet group still spans two AZs, so Multi-AZ can be turned on later by changing one variable.

**Consequences:**
- Positive: half the RDS cost of Multi-AZ; fits the free tier.
- Negative: no automatic failover. An AZ outage or instance failure means downtime until AWS recovers the instance or it is restored from a backup. Maintenance windows also cause short outages.
- For real production: enable `multi_az`, use a larger instance class, and turn on deletion protection.
- Deviation from the spec: prod keeps backups for **30 days** and takes a **final snapshot** on delete (`skip_final_snapshot = false`); the spec gives 7 days and `true` for both environments. The backlog's acceptance criteria require this for prod, and without Multi-AZ, backups are prod's only recovery path. Dev keeps the spec values.
