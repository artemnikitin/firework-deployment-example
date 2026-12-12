packer {
  required_plugins {
    amazon = {
      version = ">= 1.3.0"
      source  = "github.com/hashicorp/amazon"
    }
    googlecompute = {
      version = ">= 1.1.0"
      source  = "github.com/hashicorp/googlecompute"
    }
  }
}

variable "sandbox_source" {
  type        = string
  description = "Path to the sandbox directory from the approved Firework revision."
}
variable "aws_region" {
  type    = string
  default = "us-east-1"
}
variable "gcp_project" {
  type    = string
  default = ""
}
variable "gcp_zone" {
  type    = string
  default = "us-central1-a"
}
variable "aws_subnet_id" {
  type    = string
  default = ""
}
source "amazon-ebs" "sandbox" {
  region        = var.aws_region
  subnet_id     = var.aws_subnet_id == "" ? null : var.aws_subnet_id
  instance_type = "t3.large"
  ssh_username  = "ec2-user"
  ami_name      = "firework-sandbox-{{timestamp}}"
  source_ami_filter {
    filters     = { name = "al2023-ami-2023.*-kernel-6.1-x86_64", architecture = "x86_64", root-device-type = "ebs" }
    most_recent = true
    owners      = ["amazon"]
  }
  tags = { Base_AMI = "{{ .SourceAMI }}", Component = "firework-sandbox" }
}
source "googlecompute" "sandbox" {
  project_id              = var.gcp_project
  zone                    = var.gcp_zone
  machine_type            = "n2-standard-2"
  source_image_project_id = ["debian-cloud"]
  source_image_family     = "debian-12"
  image_family            = "firework-sandbox"
  image_name              = "firework-sandbox-{{timestamp}}"
  ssh_username            = "packer"
  use_os_login            = true
}
build {
  sources = ["source.amazon-ebs.sandbox", "source.googlecompute.sandbox"]
  provisioner "shell" {
    only   = ["amazon-ebs.sandbox"]
    script = "${path.root}/../aws/01-system-setup.sh"
  }
  provisioner "shell" {
    only   = ["googlecompute.sandbox"]
    script = "${path.root}/../gcp/01-system-setup-gcp.sh"
  }
  provisioner "shell" {
    environment_vars = ["FIRECRACKER_VERSION=1.18.0", "FIRECRACKER_SHA256=1ac8eec866dd5eea14efecf6323e22b23eea24054545338a5b34bc5bca6623cd"]
    script           = "${path.root}/../scripts/02-install-firecracker.sh"
  }
  provisioner "shell" {
    environment_vars = ["FIRECRACKER_VERSION=1.18.0"]
    script           = "${path.root}/../scripts/02a-download-kernel.sh"
  }
  provisioner "shell" {
    inline = ["mkdir -p /tmp/sandbox"]
  }
  provisioner "file" {
    source      = "${var.sandbox_source}/"
    destination = "/tmp/sandbox/"
  }
  provisioner "file" {
    source      = "${path.root}/bootstrap.sh"
    destination = "/tmp/bootstrap-sandbox"
  }
  provisioner "shell" {
    script = "${path.root}/install.sh"
  }
  post-processor "manifest" {
    output = "sandbox-manifest.json"
  }
}
