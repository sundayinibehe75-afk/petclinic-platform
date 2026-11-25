# Module: eks — input variables (PETPLAT-12, 13, 14, 84).
# Spec: docs/technical-spec.md#module-eks

variable "project" {
  description = "Project name, used as the resource name prefix and Project tag"
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod), used in resource names and tags"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

# --- Cluster (PETPLAT-12) --------------------------------------------------------

variable "cluster_version" {
  description = "Kubernetes version. Must be in EKS standard support (check: aws eks describe-cluster-versions)"
  type        = string
  default     = "1.37"

  validation {
    condition     = can(regex("^1\\.[0-9]+$", var.cluster_version))
    error_message = "cluster_version must look like \"1.37\"."
  }
}

variable "subnet_ids" {
  description = "Public subnet IDs (at least 2 AZs) for the control plane ENIs and the worker nodes"
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "EKS needs subnets in at least 2 availability zones."
  }
}

variable "cluster_sg_id" {
  description = "Security group attached to the EKS control plane ENIs (vpc module output eks_cluster_sg_id)"
  type        = string
}

variable "node_sg_id" {
  description = "Security group attached to the worker nodes (vpc module output eks_node_sg_id)"
  type        = string
}

variable "endpoint_public_access_cidrs" {
  description = "CIDRs allowed to reach the public Kubernetes API endpoint (e.g. your IP as x.x.x.x/32). Nodes use the private endpoint."
  type        = list(string)

  validation {
    condition = length(var.endpoint_public_access_cidrs) > 0 && alltrue([
      for c in var.endpoint_public_access_cidrs : can(cidrnetmask(c)) && try(tonumber(split("/", c)[1]) >= 8, false)
    ])
    error_message = "endpoint_public_access_cidrs must contain at least one valid IPv4 CIDR with prefix /8 or longer (0.0.0.0/0 is not allowed)."
  }
}

variable "cluster_log_types" {
  description = "Control plane log types sent to CloudWatch Logs"
  type        = list(string)
  default     = ["api", "audit", "authenticator"]
}

variable "cluster_log_retention_days" {
  description = "Retention (days) for the control plane CloudWatch log group"
  type        = number
  default     = 7
}

# --- Access (PETPLAT-14) ---------------------------------------------------------

variable "cluster_admin_principal_arns" {
  description = "IAM user/role ARNs given cluster-admin via EKS access entries (AmazonEKSClusterAdminPolicy)"
  type        = list(string)

  validation {
    condition     = length(var.cluster_admin_principal_arns) > 0 && alltrue([for a in var.cluster_admin_principal_arns : can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/.+$", a))])
    error_message = "cluster_admin_principal_arns must contain at least one IAM user or role ARN."
  }
}

# --- Managed node group (PETPLAT-13) ---------------------------------------------

variable "node_instance_types" {
  description = "EC2 instance types for the managed node group (ARM/Graviton to match node_ami_type)"
  type        = list(string)
  default     = ["t4g.small"]
}

variable "node_ami_type" {
  description = "AMI type for the nodes. AL2 AMIs don't exist for K8s >= 1.33, so AL2023 is used"
  type        = string
  default     = "AL2023_ARM_64_STANDARD"
}

variable "node_capacity_type" {
  description = "Node capacity type: ON_DEMAND or SPOT"
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.node_capacity_type)
    error_message = "node_capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "node_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
  default     = 4
}

variable "node_desired_size" {
  description = "Desired number of worker nodes"
  type        = number
  default     = 2
}

variable "node_disk_size" {
  description = "Root EBS volume size in GiB per node (encrypted gp3). EBS free tier is 30 GiB in total across all volumes"
  type        = number
  default     = 20

  validation {
    condition     = var.node_disk_size >= 20
    error_message = "node_disk_size must be at least 20 GiB (EKS AMI minimum)."
  }
}

variable "node_labels" {
  description = "Extra Kubernetes labels for the nodes (environment and managed-by are always added)"
  type        = map(string)
  default     = {}
}

variable "node_taints" {
  description = "Kubernetes taints for the nodes"
  type = list(object({
    key    = string
    value  = optional(string)
    effect = string # NO_SCHEDULE | NO_EXECUTE | PREFER_NO_SCHEDULE
  }))
  default = []

  validation {
    condition     = alltrue([for t in var.node_taints : contains(["NO_SCHEDULE", "NO_EXECUTE", "PREFER_NO_SCHEDULE"], t.effect)])
    error_message = "Taint effect must be NO_SCHEDULE, NO_EXECUTE or PREFER_NO_SCHEDULE."
  }
}

# --- Add-ons (PETPLAT-84) --------------------------------------------------------

variable "enable_prefix_delegation" {
  description = "VPC CNI prefix delegation: each ENI slot gets a /28 (16 IPs) instead of 1 IP, raising t4g.small from 11 to 110 max pods. Applies to nodes created after the change"
  type        = bool
  default     = true
}

variable "addon_versions" {
  description = "Pinned EKS add-on versions (must match cluster_version). List: aws eks describe-addon-versions --kubernetes-version <v> --addon-name <name>"
  type = object({
    vpc_cni            = string
    kube_proxy         = string
    coredns            = string
    aws_ebs_csi_driver = string
  })
  # Must be bumped together with cluster_version (a precondition checks kube-proxy).
  # Default versions for Kubernetes 1.37 in eu-central-1 (checked 2026-11-25).
  default = {
    vpc_cni            = "v1.22.4-eksbuild.14"
    kube_proxy         = "v1.37.0-eksbuild.39"
    coredns            = "v1.14.7-eksbuild.35"
    aws_ebs_csi_driver = "v1.68.1-eksbuild.1"
  }
}

variable "tags" {
  description = "Additional tags merged into every resource's tags"
  type        = map(string)
  default     = {}
}
