# Terraform and provider version constraints (PETPLAT-5).
# Spec: docs/technical-spec.md#general-project-parameters

terraform {
  required_version = ">= 1.6.0"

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
  }
}
