data "google_project" "this" {}

locals {
  wif_pool = "projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/github"
  app_envs = { for pair in setproduct(var.apps, var.environments) : "${pair[0]}-${pair[1]}" => { app = pair[0], env = pair[1] } }
}

# ── Container images ────────────────────────────────────────────────────────────────
resource "google_artifact_registry_repository" "apps" {
  repository_id = "apps"
  location      = var.region
  format        = "DOCKER"
  description   = "Container images for labanos-projects apps"

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions { keep_count = 15 }
  }
  cleanup_policies {
    id     = "drop-old"
    action = "DELETE"
    condition { older_than = "2592000s" } # 30 days
  }
}

# ── Per app: files bucket per environment + a deploy account only that app's repo can use ──
resource "google_storage_bucket" "files" {
  for_each                    = local.app_envs
  name                        = "${var.project_id}-${each.key}-files"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning { enabled = true }
  lifecycle_rule {
    condition { num_newer_versions = 3 }
    action { type = "Delete" }
  }
}

# Runtime identity of each app's Cloud Run service (what the PHP code runs as).
resource "google_service_account" "run" {
  for_each     = local.app_envs
  account_id   = "run-${each.key}"
  display_name = "Cloud Run runtime: ${each.key}"
}

resource "google_storage_bucket_iam_member" "run_files" {
  for_each = local.app_envs
  bucket   = google_storage_bucket.files[each.key].name
  role     = "roles/storage.objectAdmin"
  member   = "serviceAccount:${google_service_account.run[each.key].email}"
}

# Deploy identity used by GitHub Actions in the app's own repo. run.admin (not developer) so a deploy can make the
# service public (allUsers → invoker); the app checks its own logins.
resource "google_service_account" "deploy" {
  for_each     = toset(var.apps)
  account_id   = "deploy-${each.key}"
  display_name = "GitHub Actions deploy: ${each.key}"
}

resource "google_service_account_iam_member" "deploy_wif" {
  for_each           = toset(var.apps)
  service_account_id = google_service_account.deploy[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.wif_pool}/attribute.repository/${var.github_org}/${each.key}"
}

resource "google_project_iam_member" "deploy_roles" {
  for_each = { for pair in setproduct(var.apps, ["roles/run.admin", "roles/artifactregistry.writer"]) : "${pair[0]}|${pair[1]}" => pair }
  project  = var.project_id
  role     = each.value[1]
  member   = "serviceAccount:${google_service_account.deploy[each.value[0]].email}"
}

# Deploys must be allowed to start Cloud Run as the app's runtime account.
resource "google_service_account_iam_member" "deploy_acts_as_run" {
  for_each           = local.app_envs
  service_account_id = google_service_account.run[each.key].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.deploy[each.value.app].email}"
}

# ── Database (off until enable_sql = true) ─────────────────────────────────────────
resource "google_sql_database_instance" "main" {
  count               = var.enable_sql ? 1 : 0
  name                = "labanos-mysql"
  database_version    = "MYSQL_8_4"
  region              = var.region
  deletion_protection = true

  settings {
    tier              = var.sql_tier
    edition           = "ENTERPRISE"
    availability_type = "ZONAL"
    disk_autoresize   = true
    disk_size         = 10
    backup_configuration {
      enabled                        = true
      binary_log_enabled             = true
      start_time                     = "02:00"
      transaction_log_retention_days = 7
      backup_retention_settings { retained_backups = 14 }
    }
    maintenance_window {
      day  = 7
      hour = 3
    }
    ip_configuration {
      ipv4_enabled = true # Cloud Run reaches it through the Cloud SQL connector, no open firewall
      ssl_mode     = "ENCRYPTED_ONLY"
    }
    database_flags {
      name  = "character_set_server"
      value = "utf8mb4"
    }
  }
}

# One database per app and environment, plus the shared core (users, sessions, OAuth).
resource "google_sql_database" "app" {
  for_each  = var.enable_sql ? merge(local.app_envs, { for e in var.environments : "core-${e}" => { app = "core", env = e } }) : {}
  name      = replace(each.key, "-", "_")
  instance  = google_sql_database_instance.main[0].name
  charset   = "utf8mb4"
  collation = "utf8mb4_unicode_ci"
}

resource "random_password" "db" {
  for_each = var.enable_sql ? local.app_envs : {}
  length   = 32
  special  = false
}

resource "google_sql_user" "app" {
  for_each = var.enable_sql ? local.app_envs : {}
  name     = replace(each.key, "-", "_")
  instance = google_sql_database_instance.main[0].name
  password = random_password.db[each.key].result
  host     = "%"
}

resource "google_secret_manager_secret" "db_password" {
  for_each  = var.enable_sql ? local.app_envs : {}
  secret_id = "${each.key}-db-password"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "db_password" {
  for_each    = var.enable_sql ? local.app_envs : {}
  secret      = google_secret_manager_secret.db_password[each.key].id
  secret_data = random_password.db[each.key].result
}

resource "google_secret_manager_secret_iam_member" "run_db_password" {
  for_each  = var.enable_sql ? local.app_envs : {}
  secret_id = google_secret_manager_secret.db_password[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.run[each.key].email}"
}

resource "google_project_iam_member" "run_sql_client" {
  for_each = var.enable_sql ? local.app_envs : {}
  project  = var.project_id
  role     = "roles/cloudsql.client"
  member   = "serviceAccount:${google_service_account.run[each.key].email}"
}

# ── Data sync ────────────────────────────────────────────────────────
# The app repo's "sync staging" workflow copies the live one.com data into <app>_staging and the files into the staging
# bucket. It runs as the deploy account, so that account gets SQL connect, the staging DB password and the staging bucket
# — never prod's.
resource "google_project_iam_member" "deploy_sql_client" {
  for_each = var.enable_sql ? toset(var.apps) : toset([])
  project  = var.project_id
  role     = "roles/cloudsql.client"
  member   = "serviceAccount:${google_service_account.deploy[each.key].email}"
}

resource "google_secret_manager_secret_iam_member" "deploy_staging_db_password" {
  for_each  = var.enable_sql ? toset(var.apps) : toset([])
  secret_id = google_secret_manager_secret.db_password["${each.key}-staging"].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.deploy[each.key].email}"
}

resource "google_storage_bucket_iam_member" "deploy_staging_files" {
  for_each = toset(var.apps)
  bucket   = google_storage_bucket.files["${each.key}-staging"].name
  role     = "roles/storage.objectAdmin"
  member   = "serviceAccount:${google_service_account.deploy[each.key].email}"
}

# gcloud storage rsync also reads the bucket itself (storage.buckets.get), which objectAdmin doesn't include.
resource "google_storage_bucket_iam_member" "deploy_staging_bucket_read" {
  for_each = toset(var.apps)
  bucket   = google_storage_bucket.files["${each.key}-staging"].name
  role     = "roles/storage.legacyBucketReader"
  member   = "serviceAccount:${google_service_account.deploy[each.key].email}"
}

# Cutover (and re-syncs until one.com is retired): the same sync into <app>_prod and the prod bucket.
resource "google_secret_manager_secret_iam_member" "deploy_prod_db_password" {
  for_each  = var.enable_sql ? toset(var.apps) : toset([])
  secret_id = google_secret_manager_secret.db_password["${each.key}-prod"].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.deploy[each.key].email}"
}

resource "google_storage_bucket_iam_member" "deploy_prod_files" {
  for_each = toset(flatten([for a in var.apps : [for r in ["roles/storage.objectAdmin", "roles/storage.legacyBucketReader"] : "${a}|${r}"]]))
  bucket   = google_storage_bucket.files["${split("|", each.key)[0]}-prod"].name
  role     = split("|", each.key)[1]
  member   = "serviceAccount:${google_service_account.deploy[split("|", each.key)[0]].email}"
}
