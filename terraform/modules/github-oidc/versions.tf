# Module: github-oidc — provider constraints (PETPLAT-52).
# The provider itself is configured by the calling environment.

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # Same floor as the eks module: optional OIDC thumbprint_list.
      version = "~> 5.67"
    }
  }
}
