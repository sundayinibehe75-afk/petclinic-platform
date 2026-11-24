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
