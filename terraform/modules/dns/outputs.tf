# Module: dns — outputs.
# Spec: docs/technical-spec.md#module-dns (name_servers);
# PETPLAT-28 acceptance criteria (zone_name_servers). Both are exported.

output "zone_id" {
  description = "Route 53 hosted zone ID"
  value       = aws_route53_zone.main.zone_id
}

output "name_servers" {
  description = "NS records for delegation (set these at the domain registrar)"
  value       = aws_route53_zone.main.name_servers
}

output "zone_name_servers" {
  description = "NS records for delegation (same as name_servers; name used in PETPLAT-28)"
  value       = aws_route53_zone.main.name_servers
}

output "certificate_arn" {
  description = "ARN of the validated ACM certificate (*.{domain}) for the ALB Ingress"
  value       = aws_acm_certificate_validation.main.certificate_arn
}

output "alb_record_fqdn" {
  description = "FQDN of the A/alias record to the ALB (null until alb_dns_name is set)"
  value       = one(aws_route53_record.alb[*].fqdn)
}
