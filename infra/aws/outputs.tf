# infra/snowflake reads network, storage and iam through terraform_remote_state.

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
  sensitive = true # holds the Snowflake external ID
}

output "host" {
  value = module.host
}
