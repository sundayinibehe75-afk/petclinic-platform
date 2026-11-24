# Input variables for the dev environment (PETPLAT-5).

variable "aws_region" {
  description = "AWS region for all resources in this environment"
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Environment name, used in resource names (petclinic-{env}-{resource}) and tags"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "project" {
  description = "Project name, used as the resource name prefix and Project tag"
  type        = string
  default     = "petclinic"
}

# --- Networking (PETPLAT-9) -----------------------------------------------------
# Spec: docs/technical-spec.md#cidr-allocation

variable "vpc_cidr" {
  description = "CIDR block for the dev VPC (must not overlap the other environment)"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs, one per AZ (same order as availability_zones)"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "availability_zones" {
  description = "Availability zones for the public subnets"
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b"]
}
