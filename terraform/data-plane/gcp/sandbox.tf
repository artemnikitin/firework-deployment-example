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
  sandbox_name   = "${var.deployment_name}-sandbox"
  sandbox_origin = "https://sandbox.${var.base_domain}"
}
resource "google_service_account" "sandbox" {
  for_each     = local.sandbox_hosts
  account_id   = local.sandbox_name
  display_name = "Firework dedicated sandbox host"
}
resource "google_secret_manager_secret_iam_member" "sandbox_token" {
  for_each  = local.sandbox_hosts
  secret_id = each.value.token_secret
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.sandbox[each.key].email}"
}
resource "google_secret_manager_secret_iam_member" "sandbox_tls" {
  for_each  = local.sandbox_hosts
  secret_id = each.value.tls_secret
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.sandbox[each.key].email}"
}
resource "google_storage_bucket_iam_member" "sandbox" {
  for_each = local.sandbox_hosts
  bucket   = var.images_bucket_name
  role     = "roles/storage.objectViewer"
  member   = "serviceAccount:${google_service_account.sandbox[each.key].email}"
  condition {
    title      = "sandbox-catalog-and-disks"
    expression = "resource.name.startsWith('projects/_/buckets/${var.images_bucket_name}/objects/sandbox/')"
  }
}
resource "google_compute_address" "sandbox" {
  for_each = local.sandbox_hosts
  name     = local.sandbox_name
}
resource "google_compute_disk" "sandbox" {
  for_each = local.sandbox_hosts
  name     = "${local.sandbox_name}-workspaces"
  zone     = local.effective_node_zones[0]
  type     = "pd-balanced"
  size     = each.value.volume_gib
}
resource "google_compute_firewall" "sandbox" {
  for_each                = local.sandbox_hosts
  name                    = "${local.sandbox_name}-https"
  network                 = google_compute_network.data_plane.name
  target_service_accounts = [google_service_account.sandbox[each.key].email]
  source_ranges           = each.value.allowed_cidrs
  allow {
    protocol = "tcp"
    ports    = ["443"]
  }
}
resource "google_compute_instance" "sandbox" {
  lifecycle {
    precondition {
      condition     = each.value.token_secret != try(local.control_plane_outputs.operator_token_secret_id, "")
      error_message = "Use an independent sandbox operator token secret."
    }
  }
  for_each         = local.sandbox_hosts
  name             = local.sandbox_name
  zone             = google_compute_disk.sandbox[each.key].zone
  machine_type     = "n2-standard-4"
  min_cpu_platform = "Intel Cascade Lake"
  advanced_machine_features {
    enable_nested_virtualization = true
  }
  scheduling {
    on_host_maintenance = "TERMINATE"
    automatic_restart   = true
  }
  boot_disk {
    initialize_params {
      image = each.value.image
      size  = 25
    }
  }
  attached_disk {
    source      = google_compute_disk.sandbox[each.key].self_link
    device_name = "firework-workspaces"
  }
  network_interface {
    subnetwork = google_compute_subnetwork.nodes.id
    access_config {
      nat_ip = google_compute_address.sandbox[each.key].address
    }
  }
  service_account {
    email  = google_service_account.sandbox[each.key].email
    scopes = ["cloud-platform"]
  }
  metadata_startup_script = templatefile("${path.module}/../sandbox/user-data.sh.tpl", { settings_b64 = base64encode(jsonencode({
    provider = "gcp", project = var.gcp_project, token_secret = each.value.token_secret, tls_secret = each.value.tls_secret,
    config = {
      bucket        = "gs://${var.images_bucket_name}", origin = local.sandbox_origin, mount = "/srv/sandbox",
      kernel        = "/var/lib/images/vmlinux-5.10", token_file = "/etc/firework/sandbox-token",
      cpu           = each.value.cpu, memory_mib = each.value.memory_mib, disk_bytes = (each.value.volume_gib-2) * 1073741824,
      max_seconds   = each.value.max_seconds, boot_seconds = each.value.boot_seconds, dns = each.value.dns,
      blocked_cidrs = concat([var.network_cidr, "${google_compute_address.sandbox[each.key].address}/32"], each.value.blocked_cidrs)
    }
  })) })
  depends_on = [google_secret_manager_secret_iam_member.sandbox_token, google_secret_manager_secret_iam_member.sandbox_tls, google_storage_bucket_iam_member.sandbox]
}
resource "google_dns_record_set" "sandbox" {
  for_each     = local.sandbox_hosts
  name         = "sandbox.${var.base_domain}."
  type         = "A"
  ttl          = 60
  managed_zone = data.google_dns_managed_zone.firework.name
  rrdatas      = [google_compute_address.sandbox[each.key].address]
}
output "sandbox_url" {
  value = var.sandbox == null ? null : local.sandbox_origin
}
