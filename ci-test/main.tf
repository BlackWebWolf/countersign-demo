# Synthetic stack for the infra-countersign CI test: no cloud, no credentials.

locals {
  tags = {
    owner   = "platform"
    purpose = "countersign-ci-test"
    team    = "infra"
  }
}

resource "random_pet" "name" {
  length = 2
}

resource "random_id" "suffix" {
  byte_length = 4
}

resource "null_resource" "bootstrap" {
  triggers = {
    name = random_pet.name.id
  }
}

resource "local_file" "inventory" {
  filename        = "${var.out_dir}/inventory.json"
  file_permission = "0644"
  content = jsonencode({
    name  = "${random_pet.name.id}-${random_id.suffix.hex}"
    owner = local.tags.owner
  })
}
