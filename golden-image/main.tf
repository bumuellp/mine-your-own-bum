# What goes into the golden images, and the hash that identifies it.
#
# Packer gets its image settings only from here, and the hash covers exactly
# those settings plus every file in packer/. The build stores the hash in the
# snapshot label "config_hash", and the server start only uses images with the
# current one. A setting that is missing here stops the build.
#
# The shell scripts read it through scripts/lib/golden-image.sh. Don't move it
# into packer/: OpenTofu writes a temporary state file next to it, which would
# change the hash.
locals {
  config_dir    = "${path.module}/../config"
  settings_file = fileexists("${local.config_dir}/settings.yaml") ? "${local.config_dir}/settings.yaml" : "${local.config_dir}/settings.example.yaml"
  settings      = yamldecode(file(local.settings_file))
}

module "image" {
  source = "git::https://github.com/bumuellp/tofu-bum.git//modules/packer-image-hash?ref=v1.2.0"
  root   = "${path.module}/../packer"

  settings = {
    keyboard_layout  = tostring(local.settings.server.keyboard_layout)
    container_images = sort(distinct(compact(values(local.settings.containers))))
  }
}

output "hash" {
  description = "Identifies the contents of a golden image built from the current config"
  value       = module.image.hash
}
