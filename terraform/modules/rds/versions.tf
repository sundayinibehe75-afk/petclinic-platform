# Module: rds — provider constraints (PETPLAT-22, PETPLAT-23).
# The providers themselves are configured by the calling environment.

terraform {
  # >= 1.11: write-only arguments (password_wo, secret_string_wo) and
  # ephemeral resources keep the master password out of state and plans.
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # >= 5.100 guarantees engine_lifecycle_support and the write-only
      # password_wo / secret_string_wo arguments (matches the lock file).
      version = "~> 5.100"
    }
    # Ephemeral random_password (>= 3.7) generates the master password.
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}
