packer {
  required_plugins {
    hcloud = {
      version = ">= 1.4.0"
      source  = "github.com/hetznercloud/hcloud"
    }
  }
}

variable "hcloud_token" {
  type      = string
  sensitive = true
}

variable "server_type" {
  type        = string
  default     = "cax11"
  description = "Builder instance model (e.g. cax11 for ARM, cpx11 for x86)"
}

variable "architecture" {
  type        = string
  default     = "arm"
  description = "CPU architecture (arm or x86)"
}

variable "location" {
  type        = string
  default     = "fsn1"
  description = "Hetzner Cloud data center location"
}

# Image settings come from the golden-image/ module, which also hashes them.
# They have no defaults on purpose: a forgotten one has to stop the build.
variable "container_images" {
  type        = list(string)
  description = "Container images to pull in advance (all of 'containers' in settings.yaml)"
}

variable "keyboard_layout" {
  type        = string
  description = "Virtual console keyboard layout (from settings.yaml)"
}

variable "config_hash" {
  type        = string
  description = "Hash of the image contents, stored as a label"
}

source "hcloud" "golden_image" {
  token        = var.hcloud_token
  image        = "docker-ce"
  server_type  = var.server_type
  location     = var.location
  ssh_username = "root"

  snapshot_name = "minecraft-golden-image-${var.architecture}-{{timestamp}}"
  snapshot_labels = {
    role         = "minecraft-golden-image"
    architecture = var.architecture
    config_hash  = var.config_hash
    managed_by   = "packer"
    created_at   = "{{timestamp}}"
  }
}

build {
  sources = ["source.hcloud.golden_image"]

  provisioner "shell" {
    inline = concat([
      "export DEBIAN_FRONTEND=noninteractive",
      "while [ ! -f /var/lib/cloud/instance/boot-finished ]; do echo 'Waiting for initial cloud-init...'; sleep 2; done",
      "if [ $(free -m | awk '/Mem:/ {print $2}') -lt 1500 ]; then echo '==> Low memory detected (<1.5GB). Configuring transient swapfile...'; fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile; fi",
      "systemctl start docker",
      "echo '==> Pre-caching Docker container images...'",
      ], [for image in var.container_images : "docker pull '${image}'"], [
      "echo '==> Pre-configuring keyboard layout...'",
      "localectl set-keymap ${var.keyboard_layout} || loadkeys ${var.keyboard_layout} || true",
      "echo '==> Sanitizing instance state...'",
      "if [ -f /swapfile ]; then echo '==> Removing transient swapfile...'; swapoff /swapfile && rm -f /swapfile; fi",
      "docker image prune -f",
      "cloud-init clean --logs --seed",
      "rm -rf /tmp/* /var/tmp/*",
      "sync"
    ])
  }
}
