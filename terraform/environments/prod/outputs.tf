# Outputs for the prod environment (IDs, ARNs, endpoints).

output "vpc_id" {
  description = "ID of the prod VPC"
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "IDs of the prod public subnets"
  value       = module.vpc.public_subnet_ids
}

output "eks_cluster_sg_id" {
  description = "ID of the EKS cluster security group"
  value       = module.vpc.eks_cluster_sg_id
}

output "eks_node_sg_id" {
  description = "ID of the EKS node security group"
  value       = module.vpc.eks_node_sg_id
}

output "rds_sg_id" {
  description = "ID of the RDS security group"
  value       = module.vpc.rds_sg_id
}

output "alb_sg_id" {
  description = "ID of the ALB security group"
  value       = module.vpc.alb_sg_id
}

# --- EKS (PETPLAT-17) ---

output "eks_cluster_name" {
  description = "Name of the prod EKS cluster"
  value       = module.eks.cluster_name
}

output "eks_cluster_endpoint" {
  description = "Kubernetes API endpoint of the prod cluster"
  value       = module.eks.cluster_endpoint
}

output "eks_cluster_ca_certificate" {
  description = "Base64 CA certificate of the prod cluster (public)"
  value       = module.eks.cluster_ca_certificate
}

output "eks_oidc_provider_url" {
  description = "OIDC issuer URL of the prod cluster"
  value       = module.eks.oidc_provider_url
}

output "eks_node_role_arn" {
  description = "IAM role ARN of the prod worker nodes"
  value       = module.eks.node_role_arn
}

output "eks_oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA roles"
  value       = module.eks.oidc_provider_arn
}

output "eks_node_group_name" {
  description = "Name of the prod managed node group"
  value       = module.eks.node_group_name
}

output "eks_ebs_csi_role_arn" {
  description = "IRSA role ARN of the EBS CSI driver"
  value       = module.eks.ebs_csi_role_arn
}

output "eks_kubeconfig_command" {
  description = "Run this to point kubectl at the prod cluster"
  value       = module.eks.kubeconfig_command
}

# --- ECR (PETPLAT-19) ---

output "ecr_repository_urls" {
  description = "Map of service => ECR repository URL for prod"
  value       = module.ecr.repository_urls
}

output "ecr_repository_arns" {
  description = "Map of service => ECR repository ARN for prod"
  value       = module.ecr.repository_arns
}

output "ecr_registry_url" {
  description = "ECR registry host for docker login"
  value       = module.ecr.registry_url
}

output "ecr_registry_namespace_url" {
  description = "Registry + namespace for helm-values/prod.yaml image.registry"
  value       = module.ecr.registry_namespace_url
}

# --- RDS (PETPLAT-27) ---

output "rds_endpoint" {
  description = "RDS endpoint hostname for prod"
  value       = module.rds.endpoint
}

output "rds_port" {
  description = "RDS port for prod"
  value       = module.rds.port
}

output "rds_db_instance_id" {
  description = "RDS instance identifier for prod"
  value       = module.rds.db_instance_id
}

output "rds_jdbc_url" {
  description = "JDBC URL for the prod services (SPRING_DATASOURCE_URL)"
  value       = module.rds.jdbc_url
}

output "rds_secret_arn" {
  description = "ARN of petclinic/prod/rds-credentials (for ESO)"
  value       = module.rds.secret_arn
}

output "rds_secret_name" {
  description = "Name of the prod RDS credentials secret"
  value       = module.rds.secret_name
}

output "eks_lb_controller_role_arn" {
  description = "IRSA role ARN for the prod AWS Load Balancer Controller (used by scripts/install-lb-controller.sh)"
  value       = module.eks.lb_controller_role_arn
}

# --- Secrets / ESO (PETPLAT-33, PETPLAT-37) ---

output "secrets_openai_secret_arn" {
  description = "ARN of petclinic/prod/openai-api-key (for ESO)"
  value       = module.secrets.openai_secret_arn
}

output "eks_eso_role_arn" {
  description = "IRSA role ARN for the prod External Secrets Operator (eks.amazonaws.com/role-arn on external-secrets-sa)"
  value       = module.eks.eso_role_arn
}

# --- Karpenter (PETPLAT-73) — values for the Karpenter Helm install ---

output "karpenter_role_arn" {
  description = "Karpenter controller IRSA role ARN (eks.amazonaws.com/role-arn on kube-system/karpenter)"
  value       = module.karpenter.karpenter_role_arn
}

output "karpenter_queue_name" {
  description = "SQS interruption queue name (Karpenter settings.interruptionQueue)"
  value       = module.karpenter.karpenter_queue_name
}

output "karpenter_instance_profile_name" {
  description = "Instance profile for Karpenter-launched prod nodes (EC2NodeClass spec.instanceProfile)"
  value       = module.karpenter.karpenter_instance_profile_name
}
