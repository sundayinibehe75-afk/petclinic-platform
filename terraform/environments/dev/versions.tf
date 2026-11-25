# Terraform and provider version constraints (PETPLAT-5).
# Spec: docs/technical-spec.md#general-project-parameters

terraform {
  # >= 1.11: write-only arguments + ephemeral resources (RDS password, PETPLAT-23).
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    # Detects the operator's public IP for the EKS API allowlist.
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    # Ephemeral random_password (>= 3.7) for the RDS master password.
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}
