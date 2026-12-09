# dev environment root module — petclinic-dev
# Calls reusable modules from ../../modules/ (VPC, EKS, ECR, RDS, ...).

# Networking: VPC, 2 public subnets, IGW, route table, baseline SGs (PETPLAT-9).
# Spec: docs/technical-spec.md#vpc-network-design
module "vpc" {
  source = "../../modules/vpc"

  project             = var.project
  environment         = var.environment
  vpc_cidr            = var.vpc_cidr
  public_subnet_cidrs = var.public_subnet_cidrs
  availability_zones  = var.availability_zones
}

# Kubernetes: EKS cluster, managed node group, access entries, add-ons (PETPLAT-15).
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

  node_instance_types = var.eks_node_instance_types
  node_min_size       = var.eks_node_min_size
  node_max_size       = var.eks_node_max_size
  node_desired_size   = var.eks_node_desired_size
  node_disk_size      = var.eks_node_disk_size
}

# Container registry: one private ECR repo per service under petclinic-dev/ (PETPLAT-20).
# Spec: docs/technical-spec.md#ecr-container-registry
module "ecr" {
  source = "../../modules/ecr"

  project              = var.project
  environment          = var.environment
  service_names        = var.ecr_service_names
  image_tag_mutability = var.ecr_image_tag_mutability
  keep_tagged_images   = var.ecr_keep_tagged_images

  # Dev: images are rebuilt by CI, so a destroy may delete repos that still
  # hold images.
  force_delete = var.ecr_force_delete
}

# Database: RDS MySQL 8.4 + credentials in Secrets Manager (PETPLAT-25).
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

# DNS: Route 53 hosted zone + wildcard ACM certificate (PETPLAT-32),
# A/alias record petclinic-dev.{domain} -> ALB once the ALB exists (PETPLAT-31).
# Spec: docs/technical-spec.md#dns-and-ingress
module "dns" {
  source = "../../modules/dns"

  domain_name  = var.domain_name
  record_name  = var.dns_record_name
  alb_dns_name = var.dns_alb_dns_name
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

# CI: GitHub Actions OIDC provider + ECR push role (PETPLAT-52).
# Account-wide (one OIDC provider per account), so only dev calls this module.
# Only main of the application repo fork may assume the role, and it may
# only push to the petclinic-dev/* ECR repos.
# Spec: docs/technical-spec.md#oidc-federation-no-long-lived-credentials
module "github_oidc" {
  source = "../../modules/github-oidc"

  project             = var.project
  environment         = var.environment
  github_repository   = var.github_app_repository
  github_sub_prefix   = var.github_app_sub_prefix
  github_branch       = "main"
  ecr_repository_arns = values(module.ecr.repository_arns)
}
