# Terraform and provider version constraints (PETPLAT-5).
# Spec: docs/technical-spec.md#general-project-parameters

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    # Generates the RDS master password (rds module).
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}
