# Module: karpenter — input variables (PETPLAT-73).
# Spec: docs/technical-spec.md#module-karpenter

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

variable "cluster_name" {
  description = "EKS cluster name (scopes eks:DescribeCluster and the EC2 tag conditions)"
  type        = string
}

variable "oidc_provider_arn" {
  description = "IAM OIDC provider ARN of the EKS cluster (Federated principal in the IRSA trust policy)"
  type        = string
}

variable "oidc_provider_url" {
  description = "OIDC issuer URL of the EKS cluster (https://oidc.eks...), used for the :sub/:aud trust conditions"
  type        = string
}

variable "node_role_arn" {
  description = "ARN of the existing EKS node IAM role; put in the Karpenter instance profile and the only role Karpenter may pass"
  type        = string
}

variable "tags" {
  description = "Additional tags merged into every resource"
  type        = map(string)
  default     = {}
}
