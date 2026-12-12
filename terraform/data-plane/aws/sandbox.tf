variable "sandbox" {
  description = "Dedicated operator host. Set the immutable sandbox image and separate pre-provisioned operator and TLS secrets to enable it."
  type = object({
    image         = string
    token_secret  = string
    tls_secret    = string
    allowed_cidrs = list(string)
    volume_gib    = optional(number, 32)
    cpu           = optional(number, 2)
    memory_mib    = optional(number, 4096)
    max_seconds   = optional(number, 3600)
    boot_seconds  = optional(number, 180)
    dns           = optional(string, "1.1.1.1")
    blocked_cidrs = optional(list(string), [])
  })
  default = null
  validation {
    condition = var.sandbox == null ? true : (
      var.sandbox.token_secret != var.sandbox.tls_secret && var.sandbox.token_secret != "" &&
      var.sandbox.tls_secret != "" && var.sandbox.image != "" && length(var.sandbox.allowed_cidrs) > 0 &&
      var.sandbox.volume_gib >= 4 && var.sandbox.cpu >= 1 && var.sandbox.cpu <= 3 &&
      var.sandbox.memory_mib > 0 && var.sandbox.memory_mib <= 12288 &&
      var.sandbox.max_seconds > 0 && var.sandbox.boot_seconds > 0
    )
    error_message = "Supply a pinned host image, distinct secret references, operator CIDRs, and capacity within the four-vCPU host budget."
  }
}

locals {
  sandbox_hosts  = var.sandbox == null ? {} : { dedicated = var.sandbox }
  sandbox_origin = "https://sandbox.${var.domain_name}"
}
resource "aws_security_group" "sandbox" {
  for_each    = local.sandbox_hosts
  name_prefix = "${var.project_name}-sandbox-"
  vpc_id      = aws_vpc.main.id
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = each.value.allowed_cidrs
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_iam_role" "sandbox" {
  for_each           = local.sandbox_hosts
  name_prefix        = "${var.project_name}-sandbox-"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy" "sandbox" {
  for_each = local.sandbox_hosts
  role     = aws_iam_role.sandbox[each.key].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["s3:GetObject"], Resource = ["${var.s3_images_bucket_arn}/sandbox/*"] },
    { Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = [each.value.token_secret, each.value.tls_secret] }
  ] })
}
resource "aws_iam_instance_profile" "sandbox" {
  for_each    = local.sandbox_hosts
  name_prefix = "${var.project_name}-sandbox-"
  role        = aws_iam_role.sandbox[each.key].name
}
resource "aws_ebs_volume" "sandbox" {
  for_each          = local.sandbox_hosts
  availability_zone = local.azs_sorted[0]
  size              = each.value.volume_gib
  encrypted         = true
  type              = "gp3"
  tags              = { Name = "${var.project_name}-sandbox-workspaces" }
}
resource "aws_eip" "sandbox" {
  for_each = local.sandbox_hosts
  domain   = "vpc"
}
resource "aws_instance" "sandbox" {
  lifecycle {
    precondition {
      condition     = each.value.token_secret != try(local.control_plane_outputs.operator_token_secret_arn, "")
      error_message = "Use an independent sandbox operator token secret."
    }
  }
  for_each      = local.sandbox_hosts
  ami           = each.value.image
  instance_type = "m8i.xlarge"
  cpu_options {
    nested_virtualization = "enabled"
  }
  subnet_id              = aws_subnet.public[local.azs_sorted[0]].id
  vpc_security_group_ids = [aws_security_group.sandbox[each.key].id]
  iam_instance_profile   = aws_iam_instance_profile.sandbox[each.key].name
  metadata_options {
    http_tokens = "required"
  }
  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/../sandbox/user-data.sh.tpl", { settings_b64 = base64encode(jsonencode({
    provider  = "aws", region = var.aws_region, token_secret = each.value.token_secret, tls_secret = each.value.tls_secret,
    volume_id = aws_ebs_volume.sandbox[each.key].id,
    config = {
      bucket        = "s3://${var.s3_images_bucket_id}", origin = local.sandbox_origin, mount = "/srv/sandbox",
      kernel        = "/var/lib/images/vmlinux-5.10", token_file = "/etc/firework/sandbox-token",
      cpu           = each.value.cpu, memory_mib = each.value.memory_mib, disk_bytes = (each.value.volume_gib-2) * 1073741824,
      max_seconds   = each.value.max_seconds, boot_seconds = each.value.boot_seconds, dns = each.value.dns,
      blocked_cidrs = concat([var.vpc_cidr, "${aws_eip.sandbox[each.key].public_ip}/32"], each.value.blocked_cidrs)
    }
  })) })
  tags       = { Name = "${var.project_name}-sandbox" }
  depends_on = [aws_iam_role_policy.sandbox]
}
resource "aws_volume_attachment" "sandbox" {
  for_each    = local.sandbox_hosts
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.sandbox[each.key].id
  instance_id = aws_instance.sandbox[each.key].id
}
resource "aws_eip_association" "sandbox" {
  for_each      = local.sandbox_hosts
  allocation_id = aws_eip.sandbox[each.key].id
  instance_id   = aws_instance.sandbox[each.key].id
}
resource "aws_route53_record" "sandbox" {
  for_each = local.sandbox_hosts
  zone_id  = data.aws_route53_zone.main.zone_id
  name     = "sandbox.${var.domain_name}"
  type     = "A"
  ttl      = 60
  records  = [aws_eip.sandbox[each.key].public_ip]
}
output "sandbox_url" {
  value = var.sandbox == null ? null : local.sandbox_origin
}
