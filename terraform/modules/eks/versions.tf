# Module: eks — provider constraints (PETPLAT-12).
# The provider itself is configured by the calling environment.

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # >= 5.67 for upgrade_policy; optional OIDC thumbprint_list.
      version = "~> 5.67"
    }
  }
}
