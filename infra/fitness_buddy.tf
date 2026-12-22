# ── fitness-buddy: workout composer and exercise pictures for Fitness Buddy and Health Buddy ──────────────────────────
# Not in var.apps: the repo name has an underscore (not allowed in account ids) and it needs no database. Pictures live
# as files in the bucket, mounted into Cloud Run. Code and deploy: labanos-projects/fitness_buddy.

locals {
  fitness_buddy_repo = "fitness_buddy"
}

resource "google_storage_bucket" "fitness_buddy_files" {
  for_each                    = toset(var.environments)
  name                        = "${var.project_id}-fitness-buddy-${each.key}-files"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning { enabled = true }
  lifecycle_rule {
    condition { num_newer_versions = 3 }
    action { type = "Delete" }
  }
}

resource "google_service_account" "fitness_buddy_run" {
  for_each     = toset(var.environments)
  account_id   = "run-fitness-buddy-${each.key}"
  display_name = "Cloud Run runtime: fitness-buddy-${each.key}"
}

resource "google_storage_bucket_iam_member" "fitness_buddy_run_files" {
  for_each = toset(var.environments)
  bucket   = google_storage_bucket.fitness_buddy_files[each.key].name
  role     = "roles/storage.objectAdmin"
  member   = "serviceAccount:${google_service_account.fitness_buddy_run[each.key].email}"
}

resource "google_service_account" "fitness_buddy_deploy" {
  account_id   = "deploy-fitness-buddy"
  display_name = "GitHub Actions deploy: fitness-buddy"
}

resource "google_service_account_iam_member" "fitness_buddy_deploy_wif" {
  service_account_id = google_service_account.fitness_buddy_deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.wif_pool}/attribute.repository/${var.github_org}/${local.fitness_buddy_repo}"
}

resource "google_project_iam_member" "fitness_buddy_deploy_roles" {
  for_each = toset(["roles/run.admin", "roles/artifactregistry.writer"])
  project  = var.project_id
  role     = each.key
  member   = "serviceAccount:${google_service_account.fitness_buddy_deploy.email}"
}

resource "google_service_account_iam_member" "fitness_buddy_deploy_acts_as_run" {
  for_each           = toset(var.environments)
  service_account_id = google_service_account.fitness_buddy_run[each.key].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.fitness_buddy_deploy.email}"
}

# The repo's sync workflow copies the pictures from one.com into the buckets.
resource "google_storage_bucket_iam_member" "fitness_buddy_deploy_files" {
  for_each = { for p in setproduct(var.environments, ["roles/storage.objectAdmin", "roles/storage.legacyBucketReader"]) : "${p[0]}|${p[1]}" => p }
  bucket   = google_storage_bucket.fitness_buddy_files[each.value[0]].name
  role     = each.value[1]
  member   = "serviceAccount:${google_service_account.fitness_buddy_deploy.email}"
}

# Google AI key. The value comes from the repo's GitHub secret GEMINI_API_KEY; its deploy workflow adds a new version
# when it changed, so the key is never in this repo or in the state.
resource "google_secret_manager_secret" "fitness_buddy_gemini" {
  secret_id = "fitness-buddy-gemini-key"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_iam_member" "fitness_buddy_run_gemini" {
  for_each  = toset(var.environments)
  secret_id = google_secret_manager_secret.fitness_buddy_gemini.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.fitness_buddy_run[each.key].email}"
}

resource "google_secret_manager_secret_iam_member" "fitness_buddy_deploy_gemini" {
  for_each  = toset(["roles/secretmanager.secretAccessor", "roles/secretmanager.secretVersionAdder"])
  secret_id = google_secret_manager_secret.fitness_buddy_gemini.id
  role      = each.key
  member    = "serviceAccount:${google_service_account.fitness_buddy_deploy.email}"
}
