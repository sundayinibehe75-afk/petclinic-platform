# ADR-0001: All-public subnet design (no NAT Gateway)

**Status:** Accepted
**Date:** 2026-11-24
**Context:**
The platform is a learning project with a small budget. A classic AWS layout puts EKS nodes and RDS in private subnets and gives them outbound internet access through a NAT Gateway. A NAT Gateway costs about $35–65 per month per environment (spec: VPC Network Design), which is more than the rest of the dev environment. VPC endpoints for ECR, S3, STS and Secrets Manager would remove the need for NAT but also cost money per endpoint per AZ.

**Decision:**
Use **public subnets only**: no private subnets, no NAT Gateway, no VPC endpoints (`terraform/modules/vpc/`, PETPLAT-6..10). Each VPC (`10.0.0.0/16` dev, `10.1.0.0/16` prod) has two public subnets in two AZs with a route to the Internet Gateway. Security groups are the perimeter:

- RDS accepts `3306` only from the EKS node security group and has no public IP.
- The EKS node security group accepts traffic only from the cluster security group, from other nodes and from the ALB security group.
- Only the ALB accepts `0.0.0.0/0`, and only on `80` and `443`.
- The default security group of the VPC denies everything.

**Consequences:**
- Positive: saves the NAT Gateway cost in both environments, and nodes pull images and reach AWS APIs directly.
- Negative: less defense in depth. A wrong security group rule exposes a resource directly to the internet, so security group changes need review (Checkov `CKV_AWS_130` is skipped on purpose with a reference to this ADR).
- Negative: nodes have public IPs. For real production, move nodes and RDS into private subnets with NAT or VPC endpoints.
- Deviation from the spec: the node security group has an extra ingress rule, `TCP 8080` from the ALB security group (spec table "EKS Node Security Group" lists only the NodePort range from the ALB). The AWS Load Balancer Controller sends traffic and health checks straight to the `api-gateway` pod IP on port 8080, so without this rule the target stays unhealthy.
