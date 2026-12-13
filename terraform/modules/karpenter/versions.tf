# Module: karpenter — provider constraints (PETPLAT-73).
# The provider itself is configured by the calling environment.

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
