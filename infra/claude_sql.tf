# ── claude-sql: Claude's admin SQL endpoint for all apps' Cloud SQL databases ─────────────────────────────────────────
# Same API as investtracker's old labanos.dk/sql.php (POST {sql, params}, Bearer token) plus "db" to pick a database.
# Runs as its own runtime account and MySQL user; code in services/claude-sql/, deployed by .github/workflows/services.yml.
# The token is generated here and only lives in Secret Manager (Peter reads it with `gcloud secrets versions access`).

resource "google_service_account" "claude_sql" {
  account_id   = "run-claude-sql"
  display_name = "Cloud Run runtime: claude-sql"
}

resource "random_password" "claude_sql_token" {
  length  = 48
  special = false
}

resource "random_password" "claude_sql_db" {
  count   = var.enable_sql ? 1 : 0
  length  = 32
  special = false
}

resource "google_sql_user" "claude" {
  count    = var.enable_sql ? 1 : 0
  name     = "claude"
  instance = google_sql_database_instance.main[0].name
  password = random_password.claude_sql_db[0].result
  host     = "%"
}

resource "google_secret_manager_secret" "claude_sql" {
  for_each  = toset(["claude-sql-token", "claude-sql-db-password"])
  secret_id = each.key
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "claude_sql_token" {
  secret      = google_secret_manager_secret.claude_sql["claude-sql-token"].id
  secret_data = random_password.claude_sql_token.result
}

resource "google_secret_manager_secret_version" "claude_sql_db_password" {
  count       = var.enable_sql ? 1 : 0
  secret      = google_secret_manager_secret.claude_sql["claude-sql-db-password"].id
  secret_data = random_password.claude_sql_db[0].result
}

resource "google_secret_manager_secret_iam_member" "claude_sql_reads" {
  for_each  = google_secret_manager_secret.claude_sql
  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.claude_sql.email}"
}

resource "google_project_iam_member" "claude_sql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.claude_sql.email}"
}
