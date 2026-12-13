# Outputs for the dev environment (IDs, ARNs, endpoints).

output "vpc_id" {
  description = "ID of the dev VPC"
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "IDs of the dev public subnets"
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

# --- EKS (PETPLAT-15) ---

output "eks_cluster_name" {
  description = "Name of the dev EKS cluster"
  value       = module.eks.cluster_name
}

output "eks_cluster_endpoint" {
  description = "Kubernetes API endpoint of the dev cluster"
  value       = module.eks.cluster_endpoint
}

output "eks_cluster_ca_certificate" {
  description = "Base64 CA certificate of the dev cluster (public)"
  value       = module.eks.cluster_ca_certificate
}

output "eks_oidc_provider_url" {
  description = "OIDC issuer URL of the dev cluster"
  value       = module.eks.oidc_provider_url
}

output "eks_node_role_arn" {
  description = "IAM role ARN of the dev worker nodes"
  value       = module.eks.node_role_arn
}

output "eks_oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA roles"
  value       = module.eks.oidc_provider_arn
}

output "eks_node_group_name" {
  description = "Name of the dev managed node group"
  value       = module.eks.node_group_name
}

output "eks_ebs_csi_role_arn" {
  description = "IRSA role ARN of the EBS CSI driver"
  value       = module.eks.ebs_csi_role_arn
}

output "eks_kubeconfig_command" {
  description = "Run this to point kubectl at the dev cluster"
  value       = module.eks.kubeconfig_command
}

# --- ECR (PETPLAT-20) ---

output "ecr_repository_urls" {
  description = "Map of service => ECR repository URL for dev"
  value       = module.ecr.repository_urls
}

output "ecr_repository_arns" {
  description = "Map of service => ECR repository ARN for dev"
  value       = module.ecr.repository_arns
}

output "ecr_registry_url" {
  description = "ECR registry host for docker login"
  value       = module.ecr.registry_url
}

output "ecr_registry_namespace_url" {
  description = "Registry + namespace for helm-values/dev.yaml image.registry"
  value       = module.ecr.registry_namespace_url
}

# --- RDS (PETPLAT-25) ---

output "rds_endpoint" {
  description = "RDS endpoint hostname for dev"
  value       = module.rds.endpoint
}

output "rds_port" {
  description = "RDS port for dev"
  value       = module.rds.port
}

output "rds_db_instance_id" {
  description = "RDS instance identifier for dev"
  value       = module.rds.db_instance_id
}

output "rds_jdbc_url" {
  description = "JDBC URL for the dev services (SPRING_DATASOURCE_URL)"
  value       = module.rds.jdbc_url
}

output "rds_secret_arn" {
  description = "ARN of petclinic/dev/rds-credentials (for ESO)"
  value       = module.rds.secret_arn
}

output "rds_secret_name" {
  description = "Name of the dev RDS credentials secret"
  value       = module.rds.secret_name
}

output "eks_lb_controller_role_arn" {
  description = "IRSA role ARN for the dev AWS Load Balancer Controller (used by scripts/install-lb-controller.sh)"
  value       = module.eks.lb_controller_role_arn
}

# --- DNS (PETPLAT-32) ---

output "dns_zone_id" {
  description = "Route 53 hosted zone ID"
  value       = module.dns.zone_id
}

output "dns_zone_name_servers" {
  description = "Name servers to set as Custom DNS at the domain registrar"
  value       = module.dns.zone_name_servers
}

output "dns_certificate_arn" {
  description = "ACM certificate ARN (*.{domain}) for the Ingress certificate-arn annotation"
  value       = module.dns.certificate_arn
}

output "dns_alb_record_fqdn" {
  description = "petclinic-dev.{domain} once the ALB record exists (null before)"
  value       = module.dns.alb_record_fqdn
}

# --- Secrets / ESO (PETPLAT-33, PETPLAT-37) ---

output "secrets_openai_secret_arn" {
  description = "ARN of petclinic/dev/openai-api-key (for ESO)"
  value       = module.secrets.openai_secret_arn
}

output "eks_eso_role_arn" {
  description = "IRSA role ARN for the dev External Secrets Operator (eks.amazonaws.com/role-arn on external-secrets-sa)"
  value       = module.eks.eso_role_arn
}

# --- CI / GitHub OIDC (PETPLAT-52) ---

output "github_actions_role_arn" {
  description = "GitHub Actions role ARN; set as the AWS_ROLE_ARN secret in the application repo"
  value       = module.github_oidc.role_arn
}

output "github_oidc_provider_arn" {
  description = "ARN of the token.actions.githubusercontent.com OIDC provider"
  value       = module.github_oidc.oidc_provider_arn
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
  description = "Instance profile for Karpenter-launched dev nodes (EC2NodeClass spec.instanceProfile)"
  value       = module.karpenter.karpenter_instance_profile_name
}
