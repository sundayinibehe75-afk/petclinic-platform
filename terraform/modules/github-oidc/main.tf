# Module: github-oidc — GitHub Actions -> AWS OIDC federation (PETPLAT-52).
#
# GitHub Actions gets short-lived AWS credentials by trading its OIDC token for
# this role (sts:AssumeRoleWithWebIdentity). No long-lived access keys exist.
# The OIDC provider can exist only once per AWS account, so exactly one
# environment (dev) calls this module.
# Spec: docs/technical-spec.md#oidc-federation-no-long-lived-credentials

locals {
  github_oidc_host = "token.actions.githubusercontent.com"

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# Trusts tokens issued by GitHub Actions. Audience sts.amazonaws.com is what
# aws-actions/configure-aws-credentials requests.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.github_oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list omitted: IAM validates GitHub's issuer against its own
  # trusted root CAs, so a thumbprint isn't required.

  tags = merge(local.common_tags, {
    Name = "${var.project}-github-actions-oidc"
  })
}

# Trust policy: only the application repo, only its main branch.
data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "GitHubActionsAppRepoMain"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = ["${var.github_sub_prefix}:ref:refs/heads/${var.github_branch}"]
    }
  }
}

resource "aws_iam_role" "github_actions" {
  name                 = var.role_name
  description          = "Assumed by GitHub Actions in ${var.github_repository} (${var.github_branch}) via OIDC to push images to ECR"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600

  tags = merge(local.common_tags, {
    Name = var.role_name
  })
}

# Permissions: ECR push only. No S3, no DynamoDB (CI does not run Terraform).
data "aws_iam_policy_document" "ecr_push" {
  # GetAuthorizationToken has no resource-level permissions: AWS only
  # accepts Resource "*" for this one action.
  statement {
    sid       = "EcrLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] #tfsec:ignore:aws-iam-no-policy-wildcards
  }

  statement {
    sid    = "EcrPushToPetclinicRepos"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = var.ecr_repository_arns
  }
}

resource "aws_iam_role_policy" "ecr_push" {
  name   = "${var.role_name}-ecr-push"
  role   = aws_iam_role.github_actions.id
  policy = data.aws_iam_policy_document.ecr_push.json
}
