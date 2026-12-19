output "artifact_registry" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
}

output "deploy_service_accounts" {
  value = { for k, sa in google_service_account.deploy : k => sa.email }
}

output "runtime_service_accounts" {
  value = { for k, sa in google_service_account.run : k => sa.email }
}

output "file_buckets" {
  value = { for k, b in google_storage_bucket.files : k => b.name }
}

output "sql_connection_name" {
  value = var.enable_sql ? google_sql_database_instance.main[0].connection_name : null
}
