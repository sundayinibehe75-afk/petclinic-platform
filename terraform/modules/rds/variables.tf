# Module: rds — input variables (PETPLAT-22, PETPLAT-23).
# Spec: docs/technical-spec.md#module-rds

variable "project" {
  description = "Project name, used as the resource name prefix and Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod), used in resource names and tags"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

# --- Network ---------------------------------------------------------------------

variable "subnet_ids" {
  description = "Subnet IDs for the DB subnet group (at least 2 AZs). Public subnets: the instance itself is NOT publicly accessible"
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "A DB subnet group needs subnets in at least 2 availability zones."
  }
}

variable "security_group_id" {
  description = "RDS security group (vpc module output rds_sg_id): allows 3306 from the EKS node SG only"
  type        = string
}

# --- Engine and sizing -----------------------------------------------------------

variable "engine_version" {
  description = "MySQL major (e.g. 8.4) or full version. 8.4 LTS is in standard support until 2029-07; 8.0 is in paid Extended Support since 2026-08"
  type        = string
  default     = "8.4"
}

variable "parameter_group_family" {
  description = "DB parameter group family; must match engine_version's major version"
  type        = string
  default     = "mysql8.4"
}

variable "instance_class" {
  description = "RDS instance class (ARM/Graviton)"
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Initial storage in GiB"
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "allocated_storage must be at least 20 GiB for MySQL on gp2."
  }
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling in GiB (must be greater than allocated_storage to enable autoscaling). RDS only grows storage when free space runs low"
  type        = number
  default     = 30
}

variable "storage_type" {
  description = "Storage type (gp2 per spec)"
  type        = string
  default     = "gp2"
}

variable "multi_az" {
  description = "Multi-AZ standby replica. false for both envs (cost); enable for real production (automatic failover, ~2x cost)"
  type        = bool
  default     = false
}

# --- Database and credentials (PETPLAT-23) ---------------------------------------

variable "db_name" {
  description = "Initial database created on the instance; shared by customers, vets and visits services"
  type        = string
  default     = "petclinic"
}

variable "master_username" {
  description = "Master username (stored with the generated password in Secrets Manager)"
  type        = string
  default     = "petclinic"

  validation {
    condition     = can(regex("^[A-Za-z][A-Za-z0-9_]{0,15}$", var.master_username)) && !contains(["admin", "root", "rdsadmin"], lower(var.master_username))
    error_message = "master_username must start with a letter, be 1-16 letters/digits/underscores, and not be a reserved name."
  }
}

variable "password_length" {
  description = "Length of the generated master password"
  type        = number
  default     = 24

  validation {
    condition     = var.password_length >= 16 && var.password_length <= 41
    error_message = "password_length must be 16-41 (MySQL limit is 41)."
  }
}

variable "password_version" {
  description = "Bump (1 -> 2 -> ...) to rotate the master password: a new write-only password is sent to RDS and Secrets Manager in the same apply"
  type        = number
  default     = 1

  validation {
    condition     = var.password_version >= 1 && floor(var.password_version) == var.password_version
    error_message = "password_version must be a whole number >= 1."
  }
}

variable "secret_recovery_window_days" {
  description = "Days Secrets Manager keeps a deleted secret recoverable. 0 = delete immediately (dev: lets a destroyed env be recreated with the same secret name)"
  type        = number
  default     = 30

  validation {
    condition     = var.secret_recovery_window_days == 0 || (var.secret_recovery_window_days >= 7 && var.secret_recovery_window_days <= 30)
    error_message = "secret_recovery_window_days must be 0 or 7-30."
  }
}

# --- Backups and deletion --------------------------------------------------------

variable "backup_retention_period" {
  description = "Automated backup retention in days (7 dev, 30 prod)"
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 1 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be 1-35 days (0 would disable backups)."
  }
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot when the instance is deleted (true dev, false prod)"
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "Block deletion of the instance until this is turned off"
  type        = bool
  default     = false
}

variable "apply_immediately" {
  description = "Apply modifications now instead of in the next maintenance window"
  type        = bool
  default     = false
}

variable "ca_cert_identifier" {
  description = "RDS server certificate CA, pinned so clients can verify a known CA bundle (sslMode=VERIFY_IDENTITY) and it doesn't change unexpectedly"
  type        = string
  default     = "rds-ca-rsa2048-g1"
}

variable "log_retention_days" {
  description = "Retention (days) for the exported MySQL error log in CloudWatch"
  type        = number
  default     = 7
}

variable "tags" {
  description = "Additional tags merged into every resource's tags"
  type        = map(string)
  default     = {}
}
