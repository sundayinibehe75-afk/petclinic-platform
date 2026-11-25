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

# EKS API allowlist: your current public IP, detected at plan time.
# Home IPs change, so instead of a fixed CIDR in tfvars every plan asks
# checkip.amazonaws.com for the IP of the machine running Terraform. If it
# changed, the plan shows an in-place update of the cluster's public_access_cidrs.
# Quick fix without a full apply: scripts/update-eks-ip.sh dev
data "http" "my_public_ip" {
  count = var.eks_auto_detect_my_ip ? 1 : 0

  url = "https://checkip.amazonaws.com"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", chomp(self.response_body)))
      error_message = "Could not detect your public IPv4 from checkip.amazonaws.com. Set eks_auto_detect_my_ip = false and list your CIDR in eks_extra_public_access_cidrs."
    }
  }
}

locals {
  eks_public_access_cidrs = distinct(concat(
    [for r in data.http.my_public_ip : "${chomp(r.response_body)}/32"],
    var.eks_extra_public_access_cidrs,
  ))
}

# EBS encryption by default is an account-wide setting enabled by
# scripts/bootstrap-state.sh. It is not managed here, because destroying this
# environment would turn it off for the whole account. This check warns at
# plan time if it is off.
data "aws_ebs_encryption_by_default" "current" {}

check "ebs_encryption_by_default" {
  assert {
    condition     = data.aws_ebs_encryption_by_default.current.enabled
    error_message = "EBS encryption by default is OFF in this region. Run ./scripts/bootstrap-state.sh to enable it."
  }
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

  endpoint_public_access_cidrs = local.eks_public_access_cidrs
  cluster_admin_principal_arns = var.eks_cluster_admin_principal_arns
  cluster_log_retention_days   = var.eks_cluster_log_retention_days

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
  password_version            = var.rds_password_version
  log_retention_days          = var.rds_log_retention_days
}
