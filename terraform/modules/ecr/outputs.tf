# Module: ecr — outputs for environments, CI (image push) and Helm values.
# Spec: docs/technical-spec.md#module-ecr

output "repository_urls" {
  description = "Map of service_name => ECR repository URL ({account}.dkr.ecr.{region}.amazonaws.com/petclinic-{env}/{service})"
  value       = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "repository_arns" {
  description = "Map of service_name => ECR repository ARN (for scoped IAM push/pull policies, e.g. CI OIDC role)"
  value       = { for name, repo in aws_ecr_repository.service : name => repo.arn }
}

output "repository_names" {
  description = "Map of service_name => repository name (petclinic-{env}/{service})"
  value       = { for name, repo in aws_ecr_repository.service : name => repo.name }
}

output "registry_url" {
  description = "Registry host for docker login ({account}.dkr.ecr.{region}.amazonaws.com)"
  value       = local.registry_url
}

output "registry_namespace_url" {
  description = "Registry + namespace ({account}.dkr.ecr.{region}.amazonaws.com/petclinic-{env}), used as image.registry in helm-values/{env}.yaml"
  value       = "${local.registry_url}/${local.namespace}"
}
