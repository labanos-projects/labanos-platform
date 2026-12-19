variable "project_id" {
  type    = string
  default = "labanos-platform"
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "github_org" {
  type    = string
  default = "labanos-projects"
}

# App repos that deploy to this platform. Each gets its own deploy service account that only its repo can use.
variable "apps" {
  type    = list(string)
  default = ["cellar"]
}

variable "environments" {
  type    = list(string)
  default = ["staging", "prod"]
}

# Cloud SQL starts billing the moment it exists (smallest tier ≈ $8/month). Off until Peter says go.
variable "enable_sql" {
  type    = bool
  default = false
}

variable "sql_tier" {
  type    = string
  default = "db-f1-micro"
}
