# Module: karpenter — AWS prerequisites for Karpenter (PETPLAT-73):
#   - IRSA role + policy for the controller (kube-system/karpenter)
#   - instance profile for Karpenter-launched nodes (existing EKS node role)
#   - SQS interruption queue + EventBridge rules feeding it
#
# Karpenter itself (Helm), NodePool and EC2NodeClass are Kubernetes-side and
# not part of this module.
#
# Node join: Karpenter nodes use the SAME node role as the managed node group.
# EKS created an EC2_LINUX access entry for that role with the node group, so
# the nodes join through it — no new access entry needed.
#
# Spec: docs/technical-spec.md#karpenter-node-autoscaling
#       docs/technical-spec.md#irsa-roles
#       docs/technical-spec.md#module-karpenter

data "aws_partition" "current" {}
data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project}-${var.environment}"
  partition   = data.aws_partition.current.partition
  region      = data.aws_region.current.name
  account_id  = data.aws_caller_identity.current.account_id

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })

  # Issuer host/path without "https://", as used in IRSA trust conditions.
  oidc_provider = replace(var.oidc_provider_url, "https://", "")

  # Role name is the last path segment of the role ARN.
  node_role_name = reverse(split("/", var.node_role_arn))[0]

  cluster_arn = "arn:${local.partition}:eks:${local.region}:${local.account_id}:cluster/${var.cluster_name}"

  # Tag Karpenter puts on everything it launches for this cluster; the EC2
  # statements below only allow resources carrying it.
  cluster_tag_key = "kubernetes.io/cluster/${var.cluster_name}"

  ec2_arn = "arn:${local.partition}:ec2:${local.region}"
}

# -----------------------------------------------------------------------------
# Controller IRSA role — petclinic-{env}-karpenter-role
# Trusted only by kube-system/karpenter on this cluster's OIDC provider.
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "karpenter_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:kube-system:karpenter"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

# Controller policy. Explicit actions from Karpenter's own controller policy
# (karpenter.sh/docs/reference/cloudformation) instead of the spec's ec2:* /
# sqs:* — user decision 2026-12-13 (least privilege, CLAUDE.md rule 5).
data "aws_iam_policy_document" "karpenter" {
  # --- EC2 -------------------------------------------------------------------

  # Launch instances using existing images, snapshots, SGs, subnets.
  statement {
    sid     = "AllowScopedEC2InstanceAccessActions"
    effect  = "Allow"
    actions = ["ec2:RunInstances", "ec2:CreateFleet"]
    resources = [
      "${local.ec2_arn}::image/*",
      "${local.ec2_arn}::snapshot/*",
      "${local.ec2_arn}:*:security-group/*",
      "${local.ec2_arn}:*:subnet/*",
      "${local.ec2_arn}:*:capacity-reservation/*",
      "${local.ec2_arn}:*:placement-group/*",
    ]
  }

  # Launch only from launch templates Karpenter created for this cluster.
  statement {
    sid       = "AllowScopedEC2LaunchTemplateAccessActions"
    effect    = "Allow"
    actions   = ["ec2:RunInstances", "ec2:CreateFleet"]
    resources = ["${local.ec2_arn}:*:launch-template/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.cluster_tag_key}"
      values   = ["owned"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:ResourceTag/karpenter.sh/nodepool"
      values   = ["*"]
    }
  }

  # Create instances/fleets/launch templates only when tagged for this cluster.
  statement {
    sid     = "AllowScopedEC2InstanceActionsWithTags"
    effect  = "Allow"
    actions = ["ec2:RunInstances", "ec2:CreateFleet", "ec2:CreateLaunchTemplate"]
    resources = [
      "${local.ec2_arn}:*:fleet/*",
      "${local.ec2_arn}:*:instance/*",
      "${local.ec2_arn}:*:volume/*",
      "${local.ec2_arn}:*:network-interface/*",
      "${local.ec2_arn}:*:launch-template/*",
      "${local.ec2_arn}:*:spot-instances-request/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.cluster_tag_key}"
      values   = ["owned"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/eks:eks-cluster-name"
      values   = [var.cluster_name]
    }

    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/karpenter.sh/nodepool"
      values   = ["*"]
    }
  }

  # Tag resources only while creating them.
  statement {
    sid     = "AllowScopedResourceCreationTagging"
    effect  = "Allow"
    actions = ["ec2:CreateTags"]
    resources = [
      "${local.ec2_arn}:*:fleet/*",
      "${local.ec2_arn}:*:instance/*",
      "${local.ec2_arn}:*:volume/*",
      "${local.ec2_arn}:*:network-interface/*",
      "${local.ec2_arn}:*:launch-template/*",
      "${local.ec2_arn}:*:spot-instances-request/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.cluster_tag_key}"
      values   = ["owned"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/eks:eks-cluster-name"
      values   = [var.cluster_name]
    }

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances", "CreateFleet", "CreateLaunchTemplate"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/karpenter.sh/nodepool"
      values   = ["*"]
    }
  }

  # Later tagging of its own instances, limited to three tag keys.
  statement {
    sid       = "AllowScopedResourceTagging"
    effect    = "Allow"
    actions   = ["ec2:CreateTags"]
    resources = ["${local.ec2_arn}:*:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.cluster_tag_key}"
      values   = ["owned"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:ResourceTag/karpenter.sh/nodepool"
      values   = ["*"]
    }

    condition {
      test     = "StringEqualsIfExists"
      variable = "aws:RequestTag/eks:eks-cluster-name"
      values   = [var.cluster_name]
    }

    condition {
      test     = "ForAllValues:StringEquals"
      variable = "aws:TagKeys"
      values   = ["eks:eks-cluster-name", "karpenter.sh/nodeclaim", "Name"]
    }
  }

  # Terminate/delete only instances and launch templates Karpenter owns.
  statement {
    sid     = "AllowScopedDeletion"
    effect  = "Allow"
    actions = ["ec2:TerminateInstances", "ec2:DeleteLaunchTemplate"]
    resources = [
      "${local.ec2_arn}:*:instance/*",
      "${local.ec2_arn}:*:launch-template/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.cluster_tag_key}"
      values   = ["owned"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:ResourceTag/karpenter.sh/nodepool"
      values   = ["*"]
    }
  }

  # Describe calls can't be resource-scoped; limited to this region.
  statement {
    sid    = "AllowRegionalReadActions"
    effect = "Allow"
    actions = [
      "ec2:DescribeCapacityReservations",
      "ec2:DescribeImages",
      "ec2:DescribeInstances",
      "ec2:DescribeInstanceStatus",
      "ec2:DescribeInstanceTypeOfferings",
      "ec2:DescribeInstanceTypes",
      "ec2:DescribeLaunchTemplates",
      "ec2:DescribePlacementGroups",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSpotPriceHistory",
      "ec2:DescribeSubnets",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # --- IAM: pass ONLY the existing node role, ONLY to EC2 ----------------------
  statement {
    sid       = "AllowPassingInstanceRole"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [var.node_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  # --- IAM: list instance profiles under Karpenter's own path only ----------
  # Necessary deviation from the spec's IAM list (only iam:PassRole), user
  # approved 2026-12-13: Karpenter 1.15's instance-profile garbage collector
  # calls ListInstanceProfiles on /karpenter/{region}/{cluster}/ and logs
  # AccessDenied errors without it. Scoped to that path, not "*".
  statement {
    sid       = "AllowInstanceProfileListAction"
    effect    = "Allow"
    actions   = ["iam:ListInstanceProfiles"]
    resources = ["arn:${local.partition}:iam::${local.account_id}:instance-profile/karpenter/${local.region}/${var.cluster_name}/*"]
  }

  # --- SSM: public AWS parameters (EKS AL2023 AMI IDs for al2023@latest) ------
  statement {
    sid       = "AllowSSMReadActions"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:${local.partition}:ssm:${local.region}::parameter/aws/service/*"]
  }

  # --- Pricing: GetProducts has no resource-level permissions -----------------
  statement {
    sid       = "AllowPricingReadActions"
    effect    = "Allow"
    actions   = ["pricing:GetProducts"]
    resources = ["*"]
  }

  # --- SQS: read/delete on the interruption queue only ------------------------
  statement {
    sid    = "AllowInterruptionQueueActions"
    effect = "Allow"
    actions = [
      "sqs:DeleteMessage",
      "sqs:GetQueueUrl",
      "sqs:ReceiveMessage",
    ]
    resources = [aws_sqs_queue.interruption.arn]
  }

  # --- EKS: discover the API endpoint of this cluster only --------------------
  statement {
    sid       = "AllowAPIServerEndpointDiscovery"
    effect    = "Allow"
    actions   = ["eks:DescribeCluster"]
    resources = [local.cluster_arn]
  }
}

resource "aws_iam_policy" "karpenter" {
  name        = "${local.name_prefix}-karpenter-policy"
  description = "Karpenter controller: launch/terminate its own EC2 nodes, pass the node role, read the interruption queue"
  policy      = data.aws_iam_policy_document.karpenter.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-policy"
  })
}

resource "aws_iam_role" "karpenter" {
  name               = "${local.name_prefix}-karpenter-role"
  assume_role_policy = data.aws_iam_policy_document.karpenter_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-role"
  })
}

resource "aws_iam_role_policy_attachment" "karpenter" {
  role       = aws_iam_role.karpenter.name
  policy_arn = aws_iam_policy.karpenter.arn
}

# -----------------------------------------------------------------------------
# Instance profile for Karpenter-launched nodes — reuses the EKS node role.
# Referenced by EC2NodeClass spec.instanceProfile.
# -----------------------------------------------------------------------------

resource "aws_iam_instance_profile" "node" {
  name = "${local.name_prefix}-karpenter-node-profile"
  role = local.node_role_name

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-node-profile"
  })
}

# -----------------------------------------------------------------------------
# Interruption queue — EventBridge drops EC2/Health events here; Karpenter
# reads them and drains nodes before they disappear.
# Retention 300 s + SSE-SQS as in Karpenter's reference template (user
# decision 2026-12-13): a notice older than a few minutes is useless.
# -----------------------------------------------------------------------------

resource "aws_sqs_queue" "interruption" {
  name                      = "${local.name_prefix}-karpenter-interruption"
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-interruption"
  })
}

# Only EventBridge may send, and only from this module's rules.
data "aws_iam_policy_document" "interruption_queue" {
  statement {
    sid       = "AllowEventBridgeSendMessage"
    effect    = "Allow"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.interruption.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [for rule in aws_cloudwatch_event_rule.interruption : rule.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "interruption" {
  queue_url = aws_sqs_queue.interruption.id
  policy    = data.aws_iam_policy_document.interruption_queue.json
}

# -----------------------------------------------------------------------------
# EventBridge rules -> interruption queue
# -----------------------------------------------------------------------------

locals {
  interruption_rules = {
    # Spot instance will be reclaimed in 2 minutes.
    spot-interruption = {
      description = "EC2 Spot Instance Interruption Warning"
      pattern = {
        source      = ["aws.ec2"]
        detail-type = ["EC2 Spot Instance Interruption Warning"]
      }
    }
    # Spot instance at elevated risk of interruption.
    rebalance = {
      description = "EC2 Instance Rebalance Recommendation"
      pattern = {
        source      = ["aws.ec2"]
        detail-type = ["EC2 Instance Rebalance Recommendation"]
      }
    }
    # Instance stopping/terminated outside Karpenter.
    instance-state-change = {
      description = "EC2 Instance State-change Notification"
      pattern = {
        source      = ["aws.ec2"]
        detail-type = ["EC2 Instance State-change Notification"]
      }
    }
    # AWS Health scheduled changes (e.g. instance retirement).
    scheduled-change = {
      description = "AWS Health Event (scheduled change)"
      pattern = {
        source      = ["aws.health"]
        detail-type = ["AWS Health Event"]
      }
    }
  }
}

resource "aws_cloudwatch_event_rule" "interruption" {
  for_each = local.interruption_rules

  name          = "${local.name_prefix}-karpenter-${each.key}"
  description   = "Karpenter interruption handling: ${each.value.description}"
  event_pattern = jsonencode(each.value.pattern)

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-karpenter-${each.key}"
  })
}

resource "aws_cloudwatch_event_target" "interruption" {
  for_each = local.interruption_rules

  rule      = aws_cloudwatch_event_rule.interruption[each.key].name
  target_id = "KarpenterInterruptionQueueTarget"
  arn       = aws_sqs_queue.interruption.arn
}
