# Module: github-oidc — input variables (PETPLAT-52).
# Spec: docs/technical-spec.md#oidc-federation-no-long-lived-credentials

variable "project" {
  description = "Project name, used in the Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment that owns these account-wide resources (dev or prod), used in tags"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "role_name" {
  description = "Name of the IAM role GitHub Actions assumes"
  type        = string
  default     = "petclinic-github-actions-role"
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the role, as {owner}/{repo} (the application repo fork that runs build-push.yml)"
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like {owner}/{repo}, with no wildcards."
  }
}

variable "github_sub_prefix" {
  description = "Exact OIDC sub prefix GitHub sends for github_repository. Newer repos use the immutable-ID format repo:{owner}@{owner_id}/{repo}@{repo_id} (see docs/runbook.md)"
  type        = string

  validation {
    condition     = startswith(var.github_sub_prefix, "repo:") && !strcontains(var.github_sub_prefix, "*")
    error_message = "github_sub_prefix must start with \"repo:\" and contain no wildcards."
  }
}

variable "github_branch" {
  description = "Only workflows running on this branch may assume the role"
  type        = string
  default     = "main"
}

variable "ecr_repository_arns" {
  description = "ARNs of the ECR repositories the role may push to"
  type        = list(string)

  validation {
    condition     = length(var.ecr_repository_arns) > 0 && alltrue([for arn in var.ecr_repository_arns : can(regex("^arn:aws:ecr:[a-z0-9-]+:[0-9]{12}:repository/[^*]+$", arn))])
    error_message = "ecr_repository_arns must be a non-empty list of ECR repository ARNs with no wildcards."
  }
}

variable "tags" {
  description = "Additional tags merged with the required Project/Environment/ManagedBy tags"
  type        = map(string)
  default     = {}
}
