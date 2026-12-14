# Input variables for the dev environment (PETPLAT-5).

variable "aws_region" {
  description = "AWS region for all resources in this environment"
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Environment name, used in resource names (petclinic-{env}-{resource}) and tags"
  type        = string
  default     = "dev"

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

# --- Networking (PETPLAT-9) -----------------------------------------------------
# Spec: docs/technical-spec.md#cidr-allocation

variable "vpc_cidr" {
  description = "CIDR block for the dev VPC (must not overlap the other environment)"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs, one per AZ (same order as availability_zones)"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "availability_zones" {
  description = "Availability zones for the public subnets"
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b"]
}

# --- EKS (PETPLAT-15) ----------------------------------------------------------------
# Spec: docs/technical-spec.md#eks-cluster

variable "cluster_version" {
  description = "Kubernetes version for the dev cluster (must be in EKS standard support)"
  type        = string
  default     = "1.37"
}

variable "eks_cluster_admin_principal_arns" {
  description = "IAM user/role ARNs given cluster-admin through EKS access entries. Set in terraform.tfvars"
  type        = list(string)
}

variable "eks_public_access_cidrs" {
  description = "CIDRs allowed to reach the dev EKS public API endpoint (admin IP as /32). No default: set in terraform.tfvars"
  type        = list(string)
}

variable "eks_node_instance_types" {
  description = "Instance types for the dev node group (ARM/Graviton)"
  type        = list(string)
  default     = ["t4g.small"]
}

variable "eks_node_min_size" {
  description = "Minimum number of dev worker nodes"
  type        = number
  default     = 2
}

variable "eks_node_max_size" {
  description = "Maximum number of dev worker nodes"
  type        = number
  default     = 4
}

variable "eks_node_desired_size" {
  description = "Desired number of dev worker nodes"
  type        = number
  default     = 2
}

variable "eks_node_disk_size" {
  description = "Root volume size (GiB) per dev worker node"
  type        = number
  default     = 20
}

# --- ECR (PETPLAT-20) ---------------------------------------------------------------
# Spec: docs/technical-spec.md#ecr-container-registry

variable "ecr_service_names" {
  description = "Services that get an ECR repository petclinic-dev/{service}"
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
  description = "ECR tag mutability for dev (MUTABLE — the same tag can be re-pushed during development)"
  type        = string
  default     = "MUTABLE"
}

variable "ecr_keep_tagged_images" {
  description = "Lifecycle policy: tagged images kept per dev repository (CI rebuilds images often; 10 is plenty)"
  type        = number
  default     = 10
}

variable "ecr_force_delete" {
  description = "Allow destroying dev ECR repositories that still contain images"
  type        = bool
  default     = true
}

# --- RDS (PETPLAT-25) ---------------------------------------------------------
# Spec: docs/technical-spec.md#rds-database

variable "rds_instance_class" {
  description = "RDS instance class for dev"
  type        = string
  default     = "db.t4g.micro"
}

variable "rds_multi_az" {
  description = "Multi-AZ for dev (false: single-AZ to save cost; real production would enable it)"
  type        = bool
  default     = false
}

variable "rds_backup_retention_period" {
  description = "Automated backup retention in days for dev"
  type        = number
  default     = 7
}

variable "rds_skip_final_snapshot" {
  description = "Skip the final snapshot on delete for dev (dev data is disposable)"
  type        = bool
  default     = true
}

variable "rds_deletion_protection" {
  description = "Deletion protection for the dev RDS instance"
  type        = bool
  default     = false
}

variable "rds_apply_immediately" {
  description = "Apply dev RDS changes immediately instead of in the maintenance window"
  type        = bool
  default     = true
}

variable "rds_secret_recovery_window_days" {
  description = "Recovery window for the dev RDS credentials secret (0 = delete at once, so a destroyed dev can be recreated with the same secret name)"
  type        = number
  default     = 0
}

# --- DNS (PETPLAT-32) ---------------------------------------------------------
# Spec: docs/technical-spec.md#dns-and-ingress

variable "domain_name" {
  description = "Domain for the Route 53 hosted zone; the ACM certificate covers *.{domain_name}"
  type        = string
  default     = "inibehesunday.online"
}

variable "dns_record_name" {
  description = "Host part of the dev record: petclinic-dev.{domain_name} -> ALB"
  type        = string
  default     = "petclinic-dev"
}

variable "dns_alb_dns_name" {
  description = "DNS name of the ALB created from the Ingress (kubectl get ingress -n petclinic-dev). null = record not created yet"
  type        = string
  default     = null
}

# --- Secrets (PETPLAT-33) -----------------------------------------------------
# Spec: docs/technical-spec.md#secrets-management

variable "openai_api_key" {
  description = "OpenAI API key stored in petclinic/dev/openai-api-key. Set it with the TF_VAR_openai_api_key environment variable; never put it in a file"
  type        = string
  sensitive   = true
}

# --- CI / GitHub OIDC (PETPLAT-52) ---

variable "github_app_repository" {
  description = "Application repo fork ({owner}/{repo}) whose main branch may assume the GitHub Actions role"
  type        = string
  default     = "sundayinibehe75-afk/spring-petclinic-microservices"
}

variable "github_app_sub_prefix" {
  description = "OIDC sub prefix of the application repo (immutable-ID format, taken from the failed AssumeRoleWithWebIdentity event in CloudTrail)"
  type        = string
  default     = "repo:sundayinibehe75-afk@221681591/spring-petclinic-microservices@1402786241"
}

# --- Budget (PETPLAT-75) ------------------------------------------------------
# Spec: docs/technical-spec.md#budget-alerts

variable "budget_limit_amount" {
  description = "Monthly budget limit in USD for the dev budget"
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
