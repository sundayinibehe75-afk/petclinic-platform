# prod environment root module — petclinic-prod
# Calls reusable modules from ../../modules/ (VPC, EKS, ECR, RDS, ...).

# Networking: VPC, 2 public subnets, IGW, route table, baseline SGs (PETPLAT-10).
# Spec: docs/technical-spec.md#vpc-network-design
module "vpc" {
  source = "../../modules/vpc"

  project             = var.project
  environment         = var.environment
  vpc_cidr            = var.vpc_cidr
  public_subnet_cidrs = var.public_subnet_cidrs
  availability_zones  = var.availability_zones
}

# Kubernetes: EKS cluster, managed node group, access entries, add-ons (PETPLAT-17).
# Spec: docs/technical-spec.md#eks-cluster
module "eks" {
  source = "../../modules/eks"

  project         = var.project
  environment     = var.environment
  cluster_version = var.cluster_version

  subnet_ids    = module.vpc.public_subnet_ids
  cluster_sg_id = module.vpc.eks_cluster_sg_id
  node_sg_id    = module.vpc.eks_node_sg_id

  cluster_admin_principal_arns = var.eks_cluster_admin_principal_arns
  public_access_cidrs          = var.eks_public_access_cidrs

  node_instance_types = var.eks_node_instance_types
  node_min_size       = var.eks_node_min_size
  node_max_size       = var.eks_node_max_size
  node_desired_size   = var.eks_node_desired_size
  node_disk_size      = var.eks_node_disk_size
}

# Node autoscaling prerequisites: Karpenter controller IRSA role, node
# instance profile (existing node role), SQS interruption queue and
# EventBridge rules (PETPLAT-73). Karpenter itself is installed in-cluster.
# Spec: docs/technical-spec.md#karpenter-node-autoscaling
module "karpenter" {
  source = "../../modules/karpenter"

  project     = var.project
  environment = var.environment

  cluster_name      = module.eks.cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  node_role_arn     = module.eks.node_role_arn
}

# Container registry: one private ECR repo per service under petclinic-prod/ (PETPLAT-19).
# Spec: docs/technical-spec.md#ecr-container-registry
module "ecr" {
  source = "../../modules/ecr"

  project              = var.project
  environment          = var.environment
  service_names        = var.ecr_service_names
  image_tag_mutability = var.ecr_image_tag_mutability
  keep_tagged_images   = var.ecr_keep_tagged_images

  # Prod: a destroy fails while a repo still holds images (protects releases).
  force_delete = var.ecr_force_delete
}

# Database: RDS MySQL 8.4 + credentials in Secrets Manager (PETPLAT-27).
# Spec: docs/technical-spec.md#rds-database
module "rds" {
  source = "../../modules/rds"

  project     = var.project
  environment = var.environment

  subnet_ids        = module.vpc.public_subnet_ids
  security_group_id = module.vpc.rds_sg_id

  instance_class          = var.rds_instance_class
  multi_az                = var.rds_multi_az
  backup_retention_period = var.rds_backup_retention_period
  skip_final_snapshot     = var.rds_skip_final_snapshot
  deletion_protection     = var.rds_deletion_protection
  apply_immediately       = var.rds_apply_immediately

  secret_recovery_window_days = var.rds_secret_recovery_window_days
}

# Secrets: non-RDS application secrets in Secrets Manager (PETPLAT-33).
# RDS credentials live in the rds module. The OpenAI key comes from
# TF_VAR_openai_api_key and is never written to a file.
# Spec: docs/technical-spec.md#secrets-management
module "secrets" {
  source = "../../modules/secrets"

  project        = var.project
  environment    = var.environment
  openai_api_key = var.openai_api_key
}

# Cost: monthly AWS Budget with e-mail alerts at 50/80/100% of ACTUAL spend
# (PETPLAT-75). No cost filter: it tracks the whole account's spend (user
# decision 2026-12-13). Separate from the manual "monthly-total" budget.
# Spec: docs/technical-spec.md#budget-alerts
resource "aws_budgets_budget" "monthly" {
  name         = "${var.project}-${var.environment}-monthly-budget"
  budget_type  = "COST"
  limit_amount = var.budget_limit_amount
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = var.budget_alert_thresholds

    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.budget_alert_email]
    }
  }
}
