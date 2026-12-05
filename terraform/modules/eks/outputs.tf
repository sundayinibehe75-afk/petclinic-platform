# Module: eks — outputs for environments and downstream modules (IRSA roles,
# Helm/ArgoCD, Karpenter). Spec: docs/technical-spec.md#module-eks

output "cluster_name" {
  description = "EKS cluster name"
  value       = aws_eks_cluster.main.name
}

output "cluster_arn" {
  description = "EKS cluster ARN"
  value       = aws_eks_cluster.main.arn
}

output "cluster_version" {
  description = "Kubernetes version of the control plane"
  value       = aws_eks_cluster.main.version
}

output "cluster_endpoint" {
  description = "EKS Kubernetes API endpoint"
  value       = aws_eks_cluster.main.endpoint
}

output "cluster_ca_certificate" {
  description = "Cluster CA certificate (base64-encoded; public, not a secret)"
  value       = aws_eks_cluster.main.certificate_authority[0].data
}

output "cluster_primary_security_group_id" {
  description = "Security group EKS creates for the cluster (in addition to the vpc module's cluster SG)"
  value       = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider ARN (Federated principal in IRSA trust policies)"
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "oidc_provider_url" {
  description = "OIDC issuer URL of the cluster (https://oidc.eks...)"
  value       = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

output "oidc_provider" {
  description = "OIDC issuer without https:// (prefix for :sub/:aud conditions in IRSA trust policies)"
  value       = local.oidc_provider
}

output "node_group_name" {
  description = "Managed node group name"
  value       = aws_eks_node_group.main.node_group_name
}

output "node_role_arn" {
  description = "IAM role ARN used by the worker nodes"
  value       = aws_iam_role.node.arn
}

output "ebs_csi_role_arn" {
  description = "IRSA role ARN used by the EBS CSI driver controller"
  value       = aws_iam_role.ebs_csi.arn
}

output "kubeconfig_command" {
  description = "Command that adds this cluster to your local kubeconfig"
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.main.name} --region ${data.aws_region.current.name}"
}

output "lb_controller_role_arn" {
  description = "IRSA role ARN for the AWS Load Balancer Controller service account (PETPLAT-29)"
  value       = aws_iam_role.lb_controller.arn
}

output "eso_role_arn" {
  description = "IRSA role ARN for the External Secrets Operator service account (PETPLAT-37)"
  value       = aws_iam_role.eso.arn
}
