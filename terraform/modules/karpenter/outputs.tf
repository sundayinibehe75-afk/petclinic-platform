# Module: karpenter — outputs for the Karpenter Helm install (PETPLAT-73).
# Spec: docs/technical-spec.md#module-karpenter

output "karpenter_role_arn" {
  description = "Karpenter controller IRSA role ARN (annotation on the kube-system/karpenter ServiceAccount)"
  value       = aws_iam_role.karpenter.arn
}

output "karpenter_queue_name" {
  description = "SQS interruption queue name (Karpenter settings.interruptionQueue)"
  value       = aws_sqs_queue.interruption.name
}

output "karpenter_instance_profile_name" {
  description = "Instance profile for Karpenter-launched nodes (EC2NodeClass spec.instanceProfile)"
  value       = aws_iam_instance_profile.node.name
}
