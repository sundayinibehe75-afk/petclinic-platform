# Input variables for the prod environment (PETPLAT-5).

variable "aws_region" {
  description = "AWS region for all resources in this environment"
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Environment name, used in resource names (petclinic-{env}-{resource}) and tags"
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "project" {
  description = "Project name, used as the resource name prefix and Project tag"
  type        = string
  default     = "petclinic"
}

# --- Networking (PETPLAT-10) -----------------------------------------------------
# Spec: docs/technical-spec.md#cidr-allocation

variable "vpc_cidr" {
  description = "CIDR block for the prod VPC (must not overlap the other environment)"
  type        = string
  default     = "10.1.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs, one per AZ (same order as availability_zones)"
  type        = list(string)
  default     = ["10.1.1.0/24", "10.1.2.0/24"]
}

variable "availability_zones" {
  description = "Availability zones for the public subnets"
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b"]
}

# --- EKS (PETPLAT-17) ----------------------------------------------------------------
# Spec: docs/technical-spec.md#eks-cluster

variable "cluster_version" {
  description = "Kubernetes version for the prod cluster (must be in EKS standard support)"
  type        = string
  default     = "1.37"
}

variable "eks_auto_detect_my_ip" {
  description = "Add the public IP of the machine running Terraform (as /32) to the EKS API allowlist, detected at plan time"
  type        = bool
  default     = true
}

variable "eks_extra_public_access_cidrs" {
  description = "Extra CIDRs allowed to reach the public EKS API endpoint, in addition to the auto-detected IP (e.g. office or VPN)"
  type        = list(string)
  default     = []
}

variable "eks_cluster_admin_principal_arns" {
  description = "IAM user/role ARNs given cluster-admin through EKS access entries. Set in terraform.tfvars"
  type        = list(string)
}

variable "eks_node_instance_types" {
  description = "Instance types for the prod node group (ARM/Graviton)"
  type        = list(string)
  default     = ["t4g.small"]
}

variable "eks_node_min_size" {
  description = "Minimum number of prod worker nodes"
  type        = number
  default     = 2
}

variable "eks_node_max_size" {
  description = "Maximum number of prod worker nodes"
  type        = number
  default     = 4
}

variable "eks_node_desired_size" {
  description = "Desired number of prod worker nodes"
  type        = number
  default     = 2
}

variable "eks_node_disk_size" {
  description = "Root volume size (GiB) per prod worker node"
  type        = number
  default     = 20
}

variable "eks_cluster_log_retention_days" {
  description = "Retention (days) for the prod EKS control plane logs (api, audit, authenticator)"
  type        = number
  default     = 30
}

# --- ECR (PETPLAT-19) ---------------------------------------------------------------
# Spec: docs/technical-spec.md#ecr-container-registry

variable "ecr_service_names" {
  description = "Services that get an ECR repository petclinic-prod/{service}"
  type        = list(string)
  default = [
    "config-server",
    "discovery-server",
    "api-gateway",
    "customers-service",
    "visits-service",
    "vets-service",
    "genai-service",
    "admin-server",
  ]
}

variable "ecr_image_tag_mutability" {
  description = "ECR tag mutability for prod (IMMUTABLE — deployed tags can never be overwritten)"
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = var.ecr_image_tag_mutability == "IMMUTABLE"
    error_message = "Prod ECR tags must be IMMUTABLE (a deployed tag must never be re-pointed)."
  }
}

variable "ecr_keep_tagged_images" {
  description = "Lifecycle policy: tagged images kept per prod repository (prod syncs manually, so the running image and rollback targets must survive more CI pushes)"
  type        = number
  default     = 30
}

variable "ecr_force_delete" {
  description = "Allow destroying prod ECR repositories that still contain images"
  type        = bool
  default     = false

  validation {
    condition     = var.ecr_force_delete == false
    error_message = "Prod ECR repositories must not be force-deleted (they hold release images)."
  }
}

# --- RDS (PETPLAT-27) ---------------------------------------------------------
# Spec: docs/technical-spec.md#rds-database

variable "rds_instance_class" {
  description = "RDS instance class for prod"
  type        = string
  default     = "db.t4g.micro"
}

variable "rds_multi_az" {
  description = "Multi-AZ for prod (false: single-AZ to save cost; real production would enable it)"
  type        = bool
  default     = false
}

variable "rds_backup_retention_period" {
  description = "Automated backup retention in days for prod"
  type        = number
  default     = 30
}

variable "rds_skip_final_snapshot" {
  description = "Skip the final snapshot on delete for prod (a final snapshot is kept when the instance is deleted)"
  type        = bool
  default     = false
}

variable "rds_deletion_protection" {
  description = "Deletion protection for the prod RDS instance"
  type        = bool
  default     = false
}

variable "rds_apply_immediately" {
  description = "Apply prod RDS changes immediately instead of in the maintenance window"
  type        = bool
  default     = false
}

variable "rds_secret_recovery_window_days" {
  description = "Recovery window for the prod RDS credentials secret (a deleted secret stays recoverable for 30 days)"
  type        = number
  default     = 30
}

variable "rds_log_retention_days" {
  description = "Retention (days) for the prod RDS error log in CloudWatch"
  type        = number
  default     = 30
}

variable "rds_password_version" {
  description = "Bump to rotate the prod RDS master password (write-only: the password is never stored in state)"
  type        = number
  default     = 1
}
