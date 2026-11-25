# Module: ecr — input variables (PETPLAT-18, PETPLAT-19).
# Spec: docs/technical-spec.md#module-ecr

variable "project" {
  description = "Project name, used as the repository namespace prefix and Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod); repositories are created under petclinic-{env}/"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "service_names" {
  description = "Microservice names; one ECR repository petclinic-{env}/{service} is created per name"
  type        = list(string)

  validation {
    condition     = length(var.service_names) > 0 && alltrue([for s in var.service_names : can(regex("^[a-z0-9]+(-[a-z0-9]+)*$", s))])
    error_message = "service_names must be a non-empty list of lowercase names (letters, digits, single hyphens), e.g. \"config-server\"."
  }

  validation {
    condition     = length(distinct(var.service_names)) == length(var.service_names)
    error_message = "service_names must not contain duplicates."
  }
}

variable "image_tag_mutability" {
  description = "MUTABLE (dev: tags can be re-pushed) or IMMUTABLE (prod: a deployed tag can never be overwritten)"
  type        = string
  default     = "MUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.image_tag_mutability)
    error_message = "image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "keep_tagged_images" {
  description = "Lifecycle policy: number of most recent tagged images kept per repository; older ones expire"
  type        = number
  default     = 10

  validation {
    condition     = var.keep_tagged_images >= 1
    error_message = "keep_tagged_images must be at least 1."
  }
}

variable "untagged_expiry_days" {
  description = "Lifecycle policy: untagged images expire this many days after push"
  type        = number
  default     = 7

  validation {
    condition     = var.untagged_expiry_days >= 1
    error_message = "untagged_expiry_days must be at least 1."
  }
}

variable "force_delete" {
  description = "Allow Terraform to delete repositories that still contain images (keep false for prod)"
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags merged into every resource's tags"
  type        = map(string)
  default     = {}
}
