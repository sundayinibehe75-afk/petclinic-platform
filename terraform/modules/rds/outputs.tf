# Module: rds — outputs for environments, K8s ConfigMaps and ESO.
# Spec: docs/technical-spec.md#module-rds

output "endpoint" {
  description = "RDS endpoint hostname (no port)"
  value       = aws_db_instance.main.address
}

output "port" {
  description = "RDS port"
  value       = aws_db_instance.main.port
}

output "db_instance_id" {
  description = "RDS DB instance identifier (petclinic-{env}-mysql)"
  value       = aws_db_instance.main.identifier
}

output "db_instance_arn" {
  description = "RDS DB instance ARN"
  value       = aws_db_instance.main.arn
}

output "db_name" {
  description = "Shared application database name"
  value       = aws_db_instance.main.db_name
}

output "jdbc_url" {
  description = "JDBC URL for the services' SPRING_DATASOURCE_URL (no credentials)"
  value       = "jdbc:mysql://${aws_db_instance.main.address}:${aws_db_instance.main.port}/${aws_db_instance.main.db_name}"
}

output "secret_arn" {
  description = "Secrets Manager ARN of petclinic/{env}/rds-credentials (for the ESO IRSA policy)"
  value       = aws_secretsmanager_secret.rds.arn
}

output "secret_name" {
  description = "Secrets Manager name of the RDS credentials secret (ExternalSecret remoteRef.key)"
  value       = aws_secretsmanager_secret.rds.name
}
