output "name" {
  value = "${random_pet.name.id}-${random_id.suffix.hex}"
}

output "tags" {
  value = local.tags
}
