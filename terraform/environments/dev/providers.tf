# AWS provider configuration (PETPLAT-5).
# default_tags adds the required tags to every AWS resource this provider
# creates, so individual resources don't have to repeat them.
# Spec: docs/technical-spec.md#required-tags-all-aws-resources

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}

locals {
  # Required on all AWS resources: Project, Environment, ManagedBy.
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}
