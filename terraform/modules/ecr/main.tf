# Module: ecr — one private ECR repository per microservice (PETPLAT-18)
#              with lifecycle policy and tag mutability (PETPLAT-19).
#
# Repositories: petclinic-{env}/{service}, e.g. petclinic-dev/api-gateway.
# Image URI:    {account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/{service}:{tag}
# Spec: docs/technical-spec.md#ecr-container-registry

locals {
  namespace = "${var.project}-${var.environment}"

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })

  # Rules are evaluated by priority (lowest number first). An image expired by
  # rule 1 is not counted by rule 2.
  lifecycle_policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images ${var.untagged_expiry_days} days after push"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = var.untagged_expiry_days
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the last ${var.keep_tagged_images} tagged images"
        selection = {
          # "*" matches every tag, so this counts all tagged images
          # (commit-SHA tags from CI and vX.Y.Z tags from manual pushes).
          tagStatus      = "tagged"
          tagPatternList = ["*"]
          countType      = "imageCountMoreThan"
          countNumber    = var.keep_tagged_images
        }
        action = { type = "expire" }
      },
    ]
  })
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  registry_url = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${data.aws_region.current.name}.amazonaws.com"
}

resource "aws_ecr_repository" "service" {
  for_each = toset(var.service_names)

  # Spec: Encryption AES256 (default). A customer KMS key costs $1/month.
  #checkov:skip=CKV_AWS_136:AES256 (ECR default, AWS-managed) per spec; KMS CMK not used (cost)
  # Dev is MUTABLE by design (re-push same tag during development); prod sets IMMUTABLE.
  #checkov:skip=CKV_AWS_51:Tag mutability is variable-driven: MUTABLE dev, IMMUTABLE prod (spec)
  name                 = "${local.namespace}/${each.value}"
  image_tag_mutability = var.image_tag_mutability
  force_delete         = var.force_delete

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = merge(local.common_tags, {
    Name    = "${local.namespace}/${each.value}"
    Service = each.value
  })

  lifecycle {
    # Prod tags must never be overwritten or lost with a destroy, whatever the
    # caller passes (the checkov skips above are not a licence for prod).
    precondition {
      condition     = var.environment != "prod" || (var.image_tag_mutability == "IMMUTABLE" && !var.force_delete)
      error_message = "Prod ECR repositories must be IMMUTABLE with force_delete = false."
    }
  }
}

resource "aws_ecr_lifecycle_policy" "service" {
  for_each = aws_ecr_repository.service

  repository = each.value.name
  policy     = local.lifecycle_policy
}
