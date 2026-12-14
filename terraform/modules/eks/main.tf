# Module: eks — EKS cluster, IAM roles and OIDC provider (PETPLAT-12),
#              managed node group (PETPLAT-13), access entries (PETPLAT-14),
#              managed add-ons + EBS CSI IRSA role (PETPLAT-84),
#              External Secrets Operator IRSA role (PETPLAT-37).
#
# All-public design (ADR-0001): control plane ENIs and nodes sit in public
# subnets; the security groups from the vpc module are the perimeter.
# Spec: docs/technical-spec.md#eks-cluster
#       docs/technical-spec.md#irsa-roles

data "aws_partition" "current" {}
data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  name_prefix  = "${var.project}-${var.environment}"
  cluster_name = "${var.project}-${var.environment}"
  partition    = data.aws_partition.current.partition

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })

  # Issuer host/path without "https://", as used in IRSA trust conditions.
  oidc_provider = replace(aws_eks_cluster.main.identity[0].oidc[0].issuer, "https://", "")
}

# -----------------------------------------------------------------------------
# Cluster IAM role — assumed by the EKS control plane
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "cluster_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.name_prefix}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-cluster-role"
  })
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

# -----------------------------------------------------------------------------
# EKS cluster
# -----------------------------------------------------------------------------

resource "aws_eks_cluster" "main" {
  # Since 2025 EKS envelope-encrypts all Kubernetes API data (incl. Secrets)
  # with an AWS-owned key by default; a customer KMS key isn't needed here.
  #checkov:skip=CKV_AWS_58:Default EKS envelope encryption (AWS-owned key) is used; CMK not used (cost)
  #checkov:skip=CKV_AWS_39:Public API endpoint per spec (no VPN/bastion)
  #checkov:skip=CKV_AWS_37:Log types are api, audit, authenticator per spec (technical-spec.md#cluster-configuration); others skipped for CloudWatch cost
  #checkov:skip=CKV_AWS_339:False positive; Checkov's version list lacks 1.37, which AWS lists as STANDARD_SUPPORT until 2027-12-01
  name     = local.cluster_name
  version  = var.cluster_version
  role_arn = aws_iam_role.cluster.arn

  enabled_cluster_log_types = var.cluster_log_types

  vpc_config {
    subnet_ids         = var.subnet_ids
    security_group_ids = [var.cluster_sg_id]

    # Public endpoint for kubectl (spec); nodes inside the VPC reach the API
    # through the private endpoint. The public endpoint only accepts the
    # admin CIDRs (PETPLAT-66, CKV_AWS_38).
    endpoint_public_access  = true
    endpoint_private_access = true
    public_access_cidrs     = var.public_access_cidrs
  }

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
    # Admins are granted explicitly below (aws_eks_access_entry), so the
    # creator gets no hidden, untracked admin permission.
    bootstrap_cluster_creator_admin_permissions = false
  }

  # Never slip into paid extended support ($0.60/hr) — EKS auto-upgrades
  # the control plane at the end of standard support instead.
  upgrade_policy {
    support_type = "STANDARD"
  }

  tags = merge(local.common_tags, {
    Name = local.cluster_name
  })

  depends_on = [aws_iam_role_policy_attachment.cluster_policy]
}

# -----------------------------------------------------------------------------
# OIDC provider for IRSA (IAM Roles for Service Accounts)
# -----------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "eks" {
  url            = aws_eks_cluster.main.identity[0].oidc[0].issuer
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list omitted: IAM validates EKS OIDC issuers against its own
  # trusted root CAs, so a thumbprint isn't required.

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-oidc"
  })
}

# -----------------------------------------------------------------------------
# Cluster access (PETPLAT-14) — EKS access entries, cluster-admin scope
# -----------------------------------------------------------------------------

resource "aws_eks_access_entry" "admin" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.main.name
  principal_arn = each.value
  type          = "STANDARD"

  tags = local.common_tags
}

resource "aws_eks_access_policy_association" "admin" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_eks_access_entry.admin[each.key].principal_arn
  policy_arn    = "arn:${local.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# -----------------------------------------------------------------------------
# Node IAM role (PETPLAT-13)
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "node_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.name_prefix}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-role"
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryReadOnly",
  ])

  role       = aws_iam_role.node.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/${each.value}"
}

# -----------------------------------------------------------------------------
# Launch template — attaches the node SG, encrypts the root volume, enforces
# IMDSv2 and tags the EC2 instances/volumes (default_tags don't reach them).
# -----------------------------------------------------------------------------

resource "aws_launch_template" "node" {
  name_prefix            = "${local.name_prefix}-eks-node-"
  description            = "Launch template for ${local.name_prefix} EKS managed nodes"
  update_default_version = true

  # With SGs set here, EKS does not add its own cluster SG to the nodes;
  # the vpc module's node SG already allows all traffic from the cluster SG.
  vpc_security_group_ids = [var.node_sg_id]

  block_device_mappings {
    device_name = "/dev/xvda" # AL2023 root device

    ebs {
      volume_size           = var.node_disk_size
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # pods can't reach node credentials via IMDS
  }

  tag_specifications {
    resource_type = "instance"
    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-eks-node"
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-eks-node-root"
    })
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-lt"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# -----------------------------------------------------------------------------
# Managed node group (PETPLAT-13)
# -----------------------------------------------------------------------------

resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.name_prefix}-nodes"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.subnet_ids

  ami_type       = var.node_ami_type
  capacity_type  = var.node_capacity_type
  instance_types = var.node_instance_types

  scaling_config {
    min_size     = var.node_min_size
    max_size     = var.node_max_size
    desired_size = var.node_desired_size
  }

  update_config {
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  labels = merge(var.node_labels, {
    environment  = var.environment
    "managed-by" = "terraform"
  })

  dynamic "taint" {
    for_each = var.node_taints

    content {
      key    = taint.value.key
      value  = taint.value.value
      effect = taint.value.effect
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nodes"
  })

  # Nodes need their IAM policies before joining, and the CNI add-on so pods
  # get IPs as soon as nodes are Ready.
  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_eks_addon.vpc_cni,
    aws_eks_addon.kube_proxy,
  ]
}

# -----------------------------------------------------------------------------
# Managed add-ons (PETPLAT-84) — versions pinned via var.addon_versions.
# OVERWRITE lets Terraform take over the self-managed defaults EKS installs.
# -----------------------------------------------------------------------------

# Networking add-ons are created before the node group.
resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  addon_version               = var.addon_versions.vpc_cni
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  # enableNetworkPolicy: enforce Kubernetes NetworkPolicy (spec: Security
  # Controls > Network Policies).
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
  })

  tags = local.common_tags
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  addon_version               = var.addon_versions.kube_proxy
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = local.common_tags
}

# These run as Deployments, so they need nodes to become ACTIVE.
resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  addon_version               = var.addon_versions.coredns
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = local.common_tags

  depends_on = [aws_eks_node_group.main]
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "aws-ebs-csi-driver"
  addon_version               = var.addon_versions.aws_ebs_csi_driver
  service_account_role_arn    = aws_iam_role.ebs_csi.arn
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  tags = local.common_tags

  depends_on = [
    aws_eks_node_group.main,
    aws_iam_role_policy_attachment.ebs_csi,
  ]
}

# -----------------------------------------------------------------------------
# IRSA role for the EBS CSI controller (spec: petclinic-{env}-ebs-csi-role)
# Trusted only by kube-system/ebs-csi-controller-sa on this cluster's OIDC.
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "ebs_csi_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:kube-system:ebs-csi-controller-sa"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  name               = "${local.name_prefix}-ebs-csi-role"
  assume_role_policy = data.aws_iam_policy_document.ebs_csi_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ebs-csi-role"
  })
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

# -----------------------------------------------------------------------------
# IRSA role for the AWS Load Balancer Controller (PETPLAT-29)
# Spec: petclinic-{env}-lb-controller-role, trusted only by
# kube-system/aws-load-balancer-controller on this cluster's OIDC.
# Policy: the official controller IAM policy for v3.7.1, copied unchanged from
# kubernetes-sigs/aws-load-balancer-controller docs/install/iam_policy.json.
# -----------------------------------------------------------------------------

resource "aws_iam_policy" "lb_controller" {
  name        = "${local.name_prefix}-lb-controller-policy"
  description = "AWS Load Balancer Controller IAM policy (v3.7.1) for ${local.cluster_name}"
  policy      = file("${path.module}/lb-controller-iam-policy.json")

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-lb-controller-policy"
  })
}

data "aws_iam_policy_document" "lb_controller_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:kube-system:aws-load-balancer-controller"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lb_controller" {
  name               = "${local.name_prefix}-lb-controller-role"
  assume_role_policy = data.aws_iam_policy_document.lb_controller_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-lb-controller-role"
  })
}

resource "aws_iam_role_policy_attachment" "lb_controller" {
  role       = aws_iam_role.lb_controller.name
  policy_arn = aws_iam_policy.lb_controller.arn
}

# -----------------------------------------------------------------------------
# IRSA role for the External Secrets Operator (PETPLAT-37)
# Spec: petclinic-{env}-eso-role, trusted only by
# external-secrets/external-secrets-sa on this cluster's OIDC.
# Read-only access to this environment's secrets only (petclinic/{env}/*):
# dev and prod share one AWS account, so petclinic/* would let the dev
# cluster read prod secrets.
# No kms:Decrypt: secrets use the AWS-managed aws/secretsmanager key (spec),
# which Secrets Manager decrypts on the caller's behalf.
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "eso_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:external-secrets:external-secrets-sa"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "eso" {
  statement {
    sid    = "ReadPetclinicSecrets"
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
    ]
    resources = [
      "arn:${local.partition}:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${var.project}/${var.environment}/*",
    ]
  }
}

resource "aws_iam_policy" "eso" {
  name        = "${local.name_prefix}-eso-policy"
  description = "External Secrets Operator: read ${var.project}/${var.environment}/* secrets from Secrets Manager"
  policy      = data.aws_iam_policy_document.eso.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eso-policy"
  })
}

resource "aws_iam_role" "eso" {
  name               = "${local.name_prefix}-eso-role"
  assume_role_policy = data.aws_iam_policy_document.eso_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eso-role"
  })
}

resource "aws_iam_role_policy_attachment" "eso" {
  role       = aws_iam_role.eso.name
  policy_arn = aws_iam_policy.eso.arn
}
