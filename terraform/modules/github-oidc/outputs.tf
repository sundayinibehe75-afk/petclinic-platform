# Module: github-oidc — outputs (PETPLAT-52).

output "oidc_provider_arn" {
  description = "ARN of the GitHub Actions OIDC provider (token.actions.githubusercontent.com)"
  value       = aws_iam_openid_connect_provider.github.arn
}

output "role_arn" {
  description = "ARN of the GitHub Actions role; set it as the AWS_ROLE_ARN secret in the application repo"
  value       = aws_iam_role.github_actions.arn
}

output "role_name" {
  description = "Name of the GitHub Actions role"
  value       = aws_iam_role.github_actions.name
}
