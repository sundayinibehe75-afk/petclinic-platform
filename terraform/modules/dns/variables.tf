# Module: dns — input variables.
# Spec: docs/technical-spec.md#module-dns

variable "domain_name" {
  description = "Domain name for the hosted zone (the certificate covers *.{domain_name})"
  type        = string
}

variable "tags" {
  description = "Additional tags (Project/Environment/ManagedBy come from the provider's default_tags)"
  type        = map(string)
  default     = {}
}

# --- ALB record (PETPLAT-31) ---

variable "record_name" {
  description = "Host part of the A/alias record to the ALB, e.g. petclinic-dev -> petclinic-dev.{domain_name}"
  type        = string
  default     = null
}

variable "alb_dns_name" {
  description = "DNS name of the ALB created by the AWS Load Balancer Controller (kubectl get ingress). null = no record yet"
  type        = string
  default     = null
}
