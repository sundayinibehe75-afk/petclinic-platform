# Module: eks — EKS cluster, IAM roles and OIDC provider (PETPLAT-12),
#              managed node group (PETPLAT-13), access entries (PETPLAT-14),
#              managed add-ons + EBS CSI IRSA role (PETPLAT-84).
#
# All-public design (ADR-0001): control plane ENIs and nodes sit in public
# subnets; the security groups from the vpc module are the perimeter.
# Spec: docs/technical-spec.md#eks-cluster
#       docs/technical-spec.md#irsa-roles

data "aws_partition" "current" {}
data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# Resolves an assumed-role session ARN to its IAM role ARN (with path), so the
# lockout check below works for both IAM users and roles.
data "aws_iam_session_context" "current" {
  arn = data.aws_caller_identity.current.arn
}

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
# Control plane logs — log group is created first so Terraform owns its
# retention (otherwise EKS creates it with "never expire").
# -----------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "cluster" {
  # AWS-managed encryption at rest is used; a customer KMS key costs $1/month.
  #checkov:skip=CKV_AWS_158:CloudWatch Logs encrypts at rest by default; CMK not used (cost)
  #checkov:skip=CKV_AWS_338:Short retention is intentional for a learning project (cost)
  name              = "/aws/eks/${local.cluster_name}/cluster"
  retention_in_days = var.cluster_log_retention_days

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-logs"
  })
}

# -----------------------------------------------------------------------------
# EKS cluster
# -----------------------------------------------------------------------------

resource "aws_eks_cluster" "main" {
  # Since 2025 EKS envelope-encrypts all Kubernetes API data (incl. Secrets)
  # with an AWS-owned key by default; a customer KMS key isn't needed here.
  #checkov:skip=CKV_AWS_58:Default EKS envelope encryption (AWS-owned key) is used; CMK not used (cost)
  #checkov:skip=CKV_AWS_39:Public endpoint is required (no VPN/bastion) but restricted by public_access_cidrs
  name     = local.cluster_name
  version  = var.cluster_version
  role_arn = aws_iam_role.cluster.arn

  enabled_cluster_log_types = var.cluster_log_types

  vpc_config {
    subnet_ids         = var.subnet_ids
    security_group_ids = [var.cluster_sg_id]

    # Public endpoint for kubectl from allowed CIDRs only; nodes inside the
    # VPC reach the API through the private endpoint.
    endpoint_public_access  = true
    endpoint_private_access = true
    public_access_cidrs     = var.endpoint_public_access_cidrs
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

  lifecycle {
    # The creator gets no implicit admin, so refuse to build a cluster that the
    # identity running Terraform could not access afterwards.
    precondition {
      condition     = contains(var.cluster_admin_principal_arns, data.aws_iam_session_context.current.issuer_arn)
      error_message = "The identity running Terraform (${data.aws_iam_session_context.current.issuer_arn}) must be listed in cluster_admin_principal_arns, otherwise nobody may be able to use the cluster."
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_cloudwatch_log_group.cluster,
  ]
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

  lifecycle {
    precondition {
      condition     = var.node_min_size <= var.node_desired_size && var.node_desired_size <= var.node_max_size
      error_message = "Node sizes must satisfy node_min_size <= node_desired_size <= node_max_size."
    }
  }

  # Nodes need their IAM policies before joining, and the CNI add-on (with
  # prefix delegation) so EKS computes maxPods from it and pods get IPs as
  # soon as nodes are Ready.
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
  # Prefix delegation: each ENI slot gets a /28 prefix (16 pod IPs) instead of
  # a single IP. The managed node group reads this setting when nodes are
  # created and sets kubelet maxPods itself (t4g.small: 11 -> 110, the EKS cap
  # for < 30 vCPUs); a maxPods we set would be overridden. That is why this
  # add-on is created before the node group. Node memory (2 GiB) is now the
  # real limit, not IP addresses.
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
    env = {
      ENABLE_PREFIX_DELEGATION = tostring(var.enable_prefix_delegation)
      WARM_PREFIX_TARGET       = "1" # keep one spare /28 per node, not more
    }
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

  lifecycle {
    # kube-proxy's version tracks the Kubernetes minor version, so this catches
    # a cluster_version bump without matching add-on versions.
    precondition {
      condition     = startswith(var.addon_versions.kube_proxy, "v${var.cluster_version}.")
      error_message = "addon_versions are for another Kubernetes version (kube-proxy ${var.addon_versions.kube_proxy} vs cluster ${var.cluster_version}). See docs/runbook.md 'Upgrade managed add-on versions'."
    }
  }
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
