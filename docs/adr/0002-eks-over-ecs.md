# ADR-0002: EKS over ECS

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
The 8 Spring Petclinic services need a container platform on AWS. The two AWS-managed options are ECS (simpler, AWS-specific) and EKS (managed Kubernetes). The project's goal is to learn skills that transfer to most employers, and the rest of the toolchain (Helm, ArgoCD, Karpenter, External Secrets Operator, Prometheus) is Kubernetes-native.

**Decision:**
Use **Amazon EKS** (`terraform/modules/eks/`, PETPLAT-12..17), one cluster per environment (`petclinic-dev`, `petclinic-prod`), with a managed node group of 2 × `t4g.small` Graviton nodes, EKS access entries (`API_AND_CONFIG_MAP`), an OIDC provider for IRSA, and the managed add-ons `vpc-cni`, `kube-proxy`, `coredns` and `aws-ebs-csi-driver` pinned in `var.addon_versions`.

**Consequences:**
- Positive: industry-relevant Kubernetes skills; one deployment model (Helm + ArgoCD) for every service and tool.
- Negative: higher fixed cost than ECS (EKS control plane about $73/month per running cluster) and more moving parts to operate and upgrade (see the runbook procedure "Upgrade the EKS Kubernetes version", PETPLAT-91).
- Deviation from the spec: Kubernetes **1.37** instead of `1.29` (spec: Cluster Configuration). 1.29 is no longer supported by EKS; 1.37 is in standard support until 2027-12-01. `upgrade_policy = STANDARD` keeps the cluster out of paid extended support.
- Deviation from the spec: AMI type **`AL2023_ARM_64_STANDARD`** instead of `AL2_ARM_64`. EKS does not publish Amazon Linux 2 AMIs for Kubernetes 1.33 and later.
- Deviation from the spec: `vpc-cni` runs with `enableNetworkPolicy = "true"`, so the Kubernetes NetworkPolicies from the spec's Security Controls (PETPLAT-67) are enforced.
- Change after the security audit (PETPLAT-66, Checkov `CKV_AWS_38`): the API endpoint stays public as the spec says, but `public_access_cidrs` limits it to the admins' IP addresses.
- Deviation from the spec: with the observability stack installed, dev needs **5** nodes (spec max size 4). The 4 nodes ran out of pod slots (`Too many pods`); see the runbook "Observability: Epic 11 notes".
