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

variable "eks_cluster_admin_principal_arns" {
  description = "IAM user/role ARNs given cluster-admin through EKS access entries. Set in terraform.tfvars"
  type        = list(string)
}

variable "eks_public_access_cidrs" {
  description = "CIDRs allowed to reach the prod EKS public API endpoint (admin IP as /32). No default: set in terraform.tfvars"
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
}

variable "ecr_keep_tagged_images" {
  description = "Lifecycle policy: tagged images kept per prod repository (AC: keep last 10)"
  type        = number
  default     = 10
}

variable "ecr_force_delete" {
  description = "Allow destroying prod ECR repositories that still contain images"
  type        = bool
  default     = false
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

# --- Secrets (PETPLAT-33) -----------------------------------------------------
# Spec: docs/technical-spec.md#secrets-management

variable "openai_api_key" {
  description = "OpenAI API key stored in petclinic/prod/openai-api-key. Set it with the TF_VAR_openai_api_key environment variable; never put it in a file"
  type        = string
  sensitive   = true
}

# --- Budget (PETPLAT-75) ------------------------------------------------------
# Spec: docs/technical-spec.md#budget-alerts

variable "budget_limit_amount" {
  description = "Monthly budget limit in USD for the prod budget"
  type        = string
  default     = "100"
}

variable "budget_alert_thresholds" {
  description = "Alert when ACTUAL spend exceeds these percentages of the monthly budget"
  type        = list(number)
  default     = [50, 80, 100]
}

variable "budget_alert_email" {
  description = "E-mail address that receives the budget alerts. Set in terraform.tfvars (gitignored)"
  type        = string
}
