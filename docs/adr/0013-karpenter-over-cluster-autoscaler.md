# ADR-0013: Karpenter over Cluster Autoscaler

**Status:** Accepted
**Date:** 2026-12-13
**Context:**
The managed node group has a fixed size range, so the clusters need a node autoscaler for load spikes and for Spot capacity later. The options were Cluster Autoscaler (scales Auto Scaling groups, slower, limited to the instance types of each group) and Karpenter (creates EC2 instances directly through the EC2 Fleet API and chooses the instance type per pending pod).

Numbering: the spec's ADR index lists this decision as ADR-0009, but the backlog (PETPLAT-81) uses 0009–0011 for ECR, Secrets Manager and Loki, and 0012 already exists, so it is recorded here as ADR-0013.

**Decision:**
Use **Karpenter** (chart 1.15.4, PETPLAT-72..76):

- Terraform (`terraform/modules/karpenter/`): an IRSA role for the controller, an instance profile for Karpenter nodes, and an SQS interruption queue fed by EventBridge rules.
- Kubernetes (`k8s/base/karpenter/`): one on-demand `NodePool` `default` with an `EC2NodeClass` that uses the AL2023 AMI alias. A `spot` NodePool is prepared for when the Graviton free trial ends.

The managed node group stays as the base capacity, where Karpenter itself runs.

**Consequences:**
- Positive: faster scale-up, instance types chosen per workload, Spot diversification and interruption handling, and node consolidation when load drops.
- Negative: more complex IAM and one more controller to install and upgrade, in step with the Kubernetes version (see the runbook's EKS add-on compatibility matrix).
- Deviation from the spec: the controller policy uses Karpenter's official **explicit, tag-scoped EC2 statements** and `sqs:` `GetQueueUrl`/`ReceiveMessage`/`DeleteMessage` on the interruption queue only, instead of `ec2:*` and `sqs:*` (spec: IRSA Roles). This follows the least-privilege rule in CLAUDE.md.
- Deviation from the spec: the policy also allows `iam:ListInstanceProfiles`, scoped to Karpenter's instance-profile path for this cluster. Karpenter's garbage-collection controller failed with `AccessDenied` without it.
- Deviation from the spec: the `EC2NodeClass` selects the node security group by `Name=petclinic-{env}-eks-node-sg`, the name the vpc module actually creates. The spec's name, `petclinic-{env}-node-sg`, matches no security group.
- Deviation from the spec: Spot capacity is a separate NodePool, `spot` (`nodepool-spot-dev.yaml`, not applied while the free trial lasts), with the same limits as `default`.
