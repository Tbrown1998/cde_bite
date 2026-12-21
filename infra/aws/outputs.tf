output "account" {
  value = module.account
}

output "network" {
  value = module.network
}

output "storage" {
  value = module.storage
}

output "iam" {
  value     = module.iam
  sensitive = true # Snowflake external ID
}

output "host" {
  value = module.host
}
