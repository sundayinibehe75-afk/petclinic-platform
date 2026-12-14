# Module: dns — Route 53 hosted zone + wildcard ACM certificate (PETPLAT-28),
#              A/alias record to the ALB (PETPLAT-31).
#
# The domain is registered outside Route 53, so its name servers must be set
# at the registrar to this zone's name_servers before ACM can validate.
# Spec: docs/technical-spec.md#dns-and-ingress
#       docs/technical-spec.md#module-dns

# -----------------------------------------------------------------------------
# Route 53 hosted zone ({domain})
# -----------------------------------------------------------------------------

resource "aws_route53_zone" "main" {
  #checkov:skip=CKV2_AWS_39:Route 53 query logging not in spec (technical-spec.md#route-53); skipped for CloudWatch cost
  name    = var.domain_name
  comment = "Public hosted zone for ${var.domain_name} (managed by Terraform)"

  tags = merge(var.tags, {
    Name = var.domain_name
  })
}

# -----------------------------------------------------------------------------
# ACM certificate (*.{domain}) with DNS validation in this zone
# Same region as the ALB (the provider's region, eu-central-1).
# -----------------------------------------------------------------------------

resource "aws_acm_certificate" "main" {
  domain_name       = "*.${var.domain_name}"
  validation_method = "DNS"

  # ACM tag values may not contain "*", so the Name tag spells out "wildcard".
  tags = merge(var.tags, {
    Name = "wildcard.${var.domain_name}"
  })
}

# The CNAME records ACM asks for to prove we own the domain.
resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.main.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  zone_id = aws_route53_zone.main.zone_id
  name    = each.value.name
  type    = each.value.type
  records = [each.value.record]
  ttl     = 60
}

# Waits until ACM reports the certificate as ISSUED.
resource "aws_acm_certificate_validation" "main" {
  certificate_arn         = aws_acm_certificate.main.arn
  validation_record_fqdns = [for record in aws_route53_record.cert_validation : record.fqdn]
}

# -----------------------------------------------------------------------------
# A record (alias) {record_name}.{domain} -> ALB (PETPLAT-31)
# The ALB is created by the AWS Load Balancer Controller from the Ingress, so
# the record is only created once alb_dns_name is set.
# -----------------------------------------------------------------------------

# Canonical hosted zone ID of ALBs in this region (needed for the alias).
data "aws_lb_hosted_zone_id" "alb" {
  load_balancer_type = "application"
}

resource "aws_route53_record" "alb" {
  count = var.alb_dns_name == null ? 0 : 1

  zone_id = aws_route53_zone.main.zone_id
  name    = "${var.record_name}.${var.domain_name}"
  type    = "A"

  alias {
    name                   = var.alb_dns_name
    zone_id                = data.aws_lb_hosted_zone_id.alb.id
    evaluate_target_health = true
  }
}
