# Module: vpc — input variables (PETPLAT-6, PETPLAT-8).
# Spec: docs/technical-spec.md#module-vpc

variable "project" {
  description = "Project name, used as the resource name prefix and Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod), used in resource names and tags"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC (e.g. 10.0.0.0/16 for dev, 10.1.0.0/16 for prod)"
  type        = string

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && try(tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28, false)
    error_message = "vpc_cidr must be a valid IPv4 CIDR block between /16 and /28 (AWS VPC limits), e.g. 10.0.0.0/16."
  }
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for the public subnets, one per availability zone (same order as availability_zones)"
  type        = list(string)

  validation {
    condition     = length(var.public_subnet_cidrs) >= 2 && alltrue([for c in var.public_subnet_cidrs : can(cidrnetmask(c))])
    error_message = "public_subnet_cidrs must contain at least 2 valid IPv4 CIDR blocks (EKS needs subnets in 2 AZs)."
  }
}

variable "availability_zones" {
  description = "Availability zones for the public subnets (same order as public_subnet_cidrs)"
  type        = list(string)

  validation {
    condition     = length(var.availability_zones) >= 2 && length(distinct(var.availability_zones)) == length(var.availability_zones)
    error_message = "availability_zones must contain at least 2 distinct AZs."
  }

  # Equal-length check with public_subnet_cidrs is a precondition on
  # aws_subnet.public in main.tf (cross-variable validation needs TF >= 1.9).
}

variable "tags" {
  description = "Additional tags merged into every resource's tags"
  type        = map(string)
  default     = {}
}
