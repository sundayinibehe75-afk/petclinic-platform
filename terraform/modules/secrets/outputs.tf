# Module: secrets — outputs (PETPLAT-33).
# Spec: docs/technical-spec.md#module-secrets

output "openai_secret_arn" {
  description = "Secrets Manager ARN for the OpenAI API key (petclinic/{env}/openai-api-key)"
  value       = aws_secretsmanager_secret.openai_api_key.arn
}
