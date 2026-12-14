# Module: rds — MySQL instance, subnet group, parameter group (PETPLAT-22)
#              and master credentials in Secrets Manager (PETPLAT-23).
#
# One shared `petclinic` database for customers, vets and visits services
# (visits.pet_id has a foreign key to pets.id, so they must share a DB).
#
# All-public subnet design (ADR-0001): the instance sits in public subnets
# but publicly_accessible = false (no public IP) and the RDS security group
# only allows 3306 from the EKS node SG.
# Spec: docs/technical-spec.md#rds-database
#       docs/technical-spec.md#secrets-management

locals {
  name_prefix   = "${var.project}-${var.environment}"
  db_identifier = "${local.name_prefix}-mysql"
  secret_name   = "${var.project}/${var.environment}/rds-credentials"

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# -----------------------------------------------------------------------------
# Master password (PETPLAT-23). random_password.result is marked sensitive
# (sensitive = true) by the provider, so it is never shown in plan/apply output.
# -----------------------------------------------------------------------------

resource "random_password" "master" {
  length      = var.password_length
  special     = true
  min_special = 2
  min_upper   = 2
  min_lower   = 2
  min_numeric = 2
  # RDS MySQL forbids / @ " and space in the master password.
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# -----------------------------------------------------------------------------
# Secrets Manager: petclinic/{env}/rds-credentials = {"username","password"}
# Read by External Secrets Operator into the K8s Secret rds-credentials.
# -----------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "rds" {
  # Encrypted with the AWS-managed aws/secretsmanager key (spec).
  #checkov:skip=CKV_AWS_149:AWS-managed aws/secretsmanager key per spec; CMK not used (cost)
  #checkov:skip=CKV2_AWS_57:Rotation not configured yet (needs a rotation Lambda); see docs/runbook.md
  name                    = local.secret_name
  description             = "RDS MySQL master credentials for ${local.db_identifier}"
  recovery_window_in_days = var.secret_recovery_window_days

  tags = merge(local.common_tags, {
    Name = local.secret_name
  })
}

resource "aws_secretsmanager_secret_version" "rds" {
  secret_id = aws_secretsmanager_secret.rds.id
  secret_string = jsonencode({
    username = var.master_username
    password = random_password.master.result
  })
}

# -----------------------------------------------------------------------------
# Subnet group and parameter group
# -----------------------------------------------------------------------------

resource "aws_db_subnet_group" "main" {
  name        = "${local.name_prefix}-db-subnets"
  description = "Subnets for ${local.db_identifier}"
  subnet_ids  = var.subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-db-subnets"
  })
}

resource "aws_db_parameter_group" "main" {
  name_prefix = "${local.name_prefix}-mysql-"
  family      = var.parameter_group_family
  description = "${local.db_identifier}: utf8mb4"

  parameter {
    name  = "character_set_server"
    value = "utf8mb4"
  }

  parameter {
    name  = "collation_server"
    value = "utf8mb4_unicode_ci"
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-mysql-params"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# -----------------------------------------------------------------------------
# RDS MySQL instance
# -----------------------------------------------------------------------------

resource "aws_db_instance" "main" {
  #checkov:skip=CKV_AWS_157:Multi-AZ is variable-driven; false in both envs for cost (spec)
  #checkov:skip=CKV_AWS_118:Enhanced monitoring not used (needs IAM role; CloudWatch basic metrics suffice)
  #checkov:skip=CKV_AWS_353:Performance Insights not used on db.t4g.micro
  #checkov:skip=CKV_AWS_161:IAM DB auth not used; credentials come from Secrets Manager
  #checkov:skip=CKV_AWS_293:Deletion protection is variable-driven (spec: false)
  #checkov:skip=CKV2_AWS_69:SSL available but not enforced per spec (technical-spec.md#encryption-matrix); traffic stays in the VPC, SG allows only EKS nodes
  #checkov:skip=CKV_AWS_129:RDS log exports not in spec (parameter group lists only charset/collation); skipped for CloudWatch cost
  identifier = local.db_identifier

  engine         = "mysql"
  engine_version = var.engine_version
  # Never slip into paid RDS Extended Support when the major version ages out.
  engine_lifecycle_support = "open-source-rds-extended-support-disabled"
  instance_class           = var.instance_class

  db_name  = var.db_name
  username = var.master_username
  password = random_password.master.result
  port     = 3306

  allocated_storage = var.allocated_storage
  # Autoscaling is on when the ceiling is above the initial size.
  max_allocated_storage = var.max_allocated_storage > var.allocated_storage ? var.max_allocated_storage : 0
  storage_type          = var.storage_type
  storage_encrypted     = true # AWS-managed aws/rds KMS key

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [var.security_group_id]
  publicly_accessible    = false
  multi_az               = var.multi_az
  parameter_group_name   = aws_db_parameter_group.main.name

  backup_retention_period = var.backup_retention_period
  backup_window           = "02:00-03:00"         # UTC
  maintenance_window      = "sun:03:30-sun:04:30" # UTC, after backups
  copy_tags_to_snapshot   = true

  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${local.db_identifier}-final"
  deletion_protection       = var.deletion_protection

  auto_minor_version_upgrade = true
  apply_immediately          = var.apply_immediately

  tags = merge(local.common_tags, {
    Name = local.db_identifier
  })
}
