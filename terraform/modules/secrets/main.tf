# Module: secrets — non-RDS application secrets in AWS Secrets Manager (PETPLAT-33).
#
# RDS credentials are NOT created here: the rds module owns
# petclinic/{env}/rds-credentials (PETPLAT-23).
# Secret values are never hardcoded: they come in as sensitive variables.
# Spec: docs/technical-spec.md#secrets-management
#       docs/technical-spec.md#module-secrets

locals {
  openai_secret_name = "${var.project}/${var.environment}/openai-api-key"

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# OpenAI API key for genai-service (plaintext secret, synced to K8s by ESO).
resource "aws_secretsmanager_secret" "openai_api_key" {
  # Encrypted with the AWS-managed aws/secretsmanager key (spec).
  #checkov:skip=CKV_AWS_149:AWS-managed aws/secretsmanager key per spec; CMK not used (cost)
  #checkov:skip=CKV2_AWS_57:External API key; rotation is done by hand at the provider
  name        = local.openai_secret_name
  description = "OpenAI API key for genai-service (${var.project}-${var.environment})"

  tags = merge(local.common_tags, {
    Name = local.openai_secret_name
  })
}

resource "aws_secretsmanager_secret_version" "openai_api_key" {
  secret_id     = aws_secretsmanager_secret.openai_api_key.id
  secret_string = var.openai_api_key
}
