# Module: rds — provider constraints (PETPLAT-22, PETPLAT-23).
# The providers themselves are configured by the calling environment.

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # >= 5.100 guarantees engine_lifecycle_support and the write-only
      # password_wo / secret_string_wo arguments (matches the lock file).
      version = "~> 5.100"
    }
    # Generates the master password (PETPLAT-23).
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}
