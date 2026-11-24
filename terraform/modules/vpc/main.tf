# Module: vpc — VPC, public subnets, IGW, route table (PETPLAT-6)
#              and baseline security groups (PETPLAT-8).
#
# All-public subnet design: no NAT Gateway, no private subnets, no VPC
# endpoints. Security groups are the access-control perimeter (ADR-0001).
# Spec: docs/technical-spec.md#vpc-network-design
#       docs/technical-spec.md#security-groups

locals {
  name_prefix  = "${var.project}-${var.environment}"
  cluster_name = "${var.project}-${var.environment}"

  # Required tags (Project, Environment, ManagedBy) plus any extra tags.
  # The environment's provider default_tags sets the same values; setting
  # them here too keeps the module correct if it's called without them.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# -----------------------------------------------------------------------------
# VPC
# -----------------------------------------------------------------------------

resource "aws_vpc" "main" {
  # No VPC flow logs — decided against (not in spec/ACs; CloudWatch ingestion
  # costs money for a learning project).
  #checkov:skip=CKV2_AWS_11:VPC flow logs intentionally not used (cost); not in spec or PETPLAT-6 ACs
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

# Lock down the VPC's default security group: no ingress, no egress.
# Anything that forgets to set a security group gets no network access.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-default-sg-deny-all"
  })
}

# -----------------------------------------------------------------------------
# Public subnets (one per AZ) — used by EKS nodes, RDS and the ALB
# -----------------------------------------------------------------------------

resource "aws_subnet" "public" {
  count = length(var.public_subnet_cidrs)

  vpc_id     = aws_vpc.main.id
  cidr_block = var.public_subnet_cidrs[count.index]
  # element() (not [count.index]) so a CIDR/AZ count mismatch never fails with
  # "index out of range" — the precondition below reports it clearly instead.
  availability_zone = element(var.availability_zones, count.index)

  # Intentional (ADR-0001): nodes need public IPs to reach ECR, S3 and
  # Secrets Manager through the IGW, since there is no NAT Gateway.
  #checkov:skip=CKV_AWS_130:All-public subnet design by decision (ADR-0001); SGs are the perimeter
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name                                          = "${local.name_prefix}-public-${element(var.availability_zones, count.index)}"
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
    "kubernetes.io/role/elb"                      = "1"
  })

  lifecycle {
    # Works on Terraform >= 1.6 (cross-variable validation needs 1.9).
    precondition {
      condition     = length(var.public_subnet_cidrs) == length(var.availability_zones)
      error_message = "public_subnet_cidrs and availability_zones must have the same number of entries (one subnet per AZ)."
    }
  }
}

# -----------------------------------------------------------------------------
# Internet Gateway + single public route table (0.0.0.0/0 -> IGW)
# No NAT Gateway — intentional cost saving (ADR-0001).
# -----------------------------------------------------------------------------

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-rt"
  })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# -----------------------------------------------------------------------------
# Security groups (PETPLAT-8)
# Groups are created empty; every rule is a separate resource so the groups
# can reference each other without dependency cycles.
# name_prefix (not name) lets create_before_destroy work: AWS appends a
# unique suffix, so a replacement SG never clashes with the old one's name.
# The Name tag still carries the petclinic-{env}-{resource} convention.
# -----------------------------------------------------------------------------

resource "aws_security_group" "eks_cluster" {
  name_prefix = "${local.name_prefix}-eks-cluster-sg-"
  description = "EKS control plane: HTTPS API access from worker nodes"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-cluster-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "eks_node" {
  name_prefix = "${local.name_prefix}-eks-node-sg-"
  description = "EKS worker nodes: traffic from control plane, other nodes and ALB"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "rds" {
  name_prefix = "${local.name_prefix}-rds-sg-"
  description = "RDS MySQL: port 3306 from EKS worker nodes only"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "alb" {
  name_prefix = "${local.name_prefix}-alb-sg-"
  description = "Public ALB: HTTP/HTTPS from the internet, forwards to EKS nodes"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --- EKS cluster SG rules ----------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "eks_cluster_https_from_nodes" {
  security_group_id            = aws_security_group.eks_cluster.id
  description                  = "Kubernetes API (HTTPS) from worker nodes"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.eks_node.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-cluster-https-from-nodes" })
}

resource "aws_vpc_security_group_egress_rule" "eks_cluster_all_out" {
  security_group_id = aws_security_group.eks_cluster.id
  description       = "All outbound (control plane to nodes and AWS APIs)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-cluster-all-out" })
}

# --- EKS node SG rules -------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "eks_node_all_from_cluster" {
  security_group_id            = aws_security_group.eks_node.id
  description                  = "All traffic from the EKS control plane"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.eks_cluster.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-all-from-cluster" })
}

resource "aws_vpc_security_group_ingress_rule" "eks_node_all_from_self" {
  security_group_id            = aws_security_group.eks_node.id
  description                  = "Inter-node and pod-to-pod traffic"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.eks_node.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-all-from-self" })
}

# Already covered by "all from cluster" above; kept as an explicit rule so the
# kubelet dependency stays documented if that broad rule is ever tightened.
resource "aws_vpc_security_group_ingress_rule" "eks_node_kubelet_from_cluster" {
  security_group_id            = aws_security_group.eks_node.id
  description                  = "Kubelet API from the EKS control plane"
  ip_protocol                  = "tcp"
  from_port                    = 10250
  to_port                      = 10250
  referenced_security_group_id = aws_security_group.eks_cluster.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-kubelet-from-cluster" })
}

resource "aws_vpc_security_group_ingress_rule" "eks_node_nodeport_from_alb" {
  security_group_id            = aws_security_group.eks_node.id
  description                  = "NodePort services from the ALB"
  ip_protocol                  = "tcp"
  from_port                    = 30000
  to_port                      = 32767
  referenced_security_group_id = aws_security_group.alb.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-nodeport-from-alb" })
}

# Matches the ALB's 8080 health-check egress. Without it, health checks to
# pod IPs (ALB target type "ip") would be dropped at the node SG.
resource "aws_vpc_security_group_ingress_rule" "eks_node_healthcheck_from_alb" {
  security_group_id            = aws_security_group.eks_node.id
  description                  = "ALB health checks and traffic to api-gateway (8080)"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  referenced_security_group_id = aws_security_group.alb.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-healthcheck-from-alb" })
}

resource "aws_vpc_security_group_egress_rule" "eks_node_all_out" {
  security_group_id = aws_security_group.eks_node.id
  description       = "All outbound (ECR, S3, Secrets Manager, RDS via IGW/VPC)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-eks-node-all-out" })
}

# --- RDS SG rules ------------------------------------------------------------
# Only one ingress rule: MySQL from EKS nodes. Never 0.0.0.0/0.
# No egress rules: RDS doesn't start outbound connections.

resource "aws_vpc_security_group_ingress_rule" "rds_mysql_from_nodes" {
  security_group_id            = aws_security_group.rds.id
  description                  = "MySQL from EKS worker nodes only"
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  referenced_security_group_id = aws_security_group.eks_node.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-rds-mysql-from-nodes" })
}

# --- ALB SG rules ------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "alb_http_from_internet" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet (redirected to HTTPS by the ALB)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-http-from-internet" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_from_internet" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the internet"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-https-from-internet" })
}

resource "aws_vpc_security_group_egress_rule" "alb_nodeport_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward to NodePort targets on EKS nodes"
  ip_protocol                  = "tcp"
  from_port                    = 30000
  to_port                      = 32767
  referenced_security_group_id = aws_security_group.eks_node.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-nodeport-to-nodes" })
}

resource "aws_vpc_security_group_egress_rule" "alb_healthcheck_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Health checks to the api-gateway port (8080) on EKS nodes"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  referenced_security_group_id = aws_security_group.eks_node.id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-healthcheck-to-nodes" })
}
