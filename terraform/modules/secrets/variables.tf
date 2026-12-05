# Module: secrets — input variables (PETPLAT-33).
# Spec: docs/technical-spec.md#module-secrets

variable "project" {
  description = "Project name, used in secret names and the Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod), used in secret names and tags"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "openai_api_key" {
  description = "OpenAI API key value stored in petclinic/{env}/openai-api-key. Pass it with TF_VAR_openai_api_key; never commit it"
  type        = string
  sensitive   = true
}

variable "tags" {
  description = "Additional tags merged with the required Project/Environment/ManagedBy tags"
  type        = map(string)
  default     = {}
}
