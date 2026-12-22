# CLAUDE.md — labanos-platform

Shared platform for the apps in the **labanos-projects** GitHub org (cellar, di, investtracker, fitness_buddy).
Plan and decisions: Cellar project doc `claude/migration-plan-gcp.md` (parallel migration from one.com to Google Cloud,
app by app, Cellar first; frontends stay on one.com for now).

## What lives here
- `bootstrap/bootstrap.sh` — run **once** by Peter in Google Cloud Shell: APIs, OpenTofu state bucket, the `github-infra`
  service account and Workload Identity Federation (GitHub → Google without keys). Prints the org variables
  `GCP_PROJECT_ID`, `GCP_REGION`, `GCP_WIF_PROVIDER`, `GCP_INFRA_SA`.
- `infra/` — **everything else in Google Cloud as code** (OpenTofu): Artifact Registry `apps`, per app × env a files bucket and
  a Cloud Run runtime service account, per app a deploy service account only that app's repo can use (WIF), Cloud SQL
  (`labanos-mysql`, MySQL 8.4, one DB per app × env + `core_<env>`, passwords in Secret Manager).
  `.github/workflows/infra.yml`: PR → fmt/validate/plan, push to main → apply.
- Later: `php/` shared library (sessions/login, members, mail, flags, MCP + OAuth, migrations), `docker/` base image,
  reusable workflows in `.github/workflows/` (`workflow_call`) for app repos.

## Google Cloud
- Project `labanos-platform`, region `europe-west1`. Environments `staging` and `prod` share one Cloud SQL instance
  (separate databases) to keep cost down.
- **Money:** Cloud SQL (`enable_sql`, on since 2026-12-19) bills from the moment it exists. Don't switch on paid
  resources without Peter's yes.

## Working agreements
- Branch `claude/<topic>`, small PRs; Claude merges once checks pass (Peter prefers that).
- No keys or passwords in the repo or in workflow logs; GitHub ↔ Google only via WIF.
- Local `tofu init` can't reach the provider registry from Claude's sandbox — validation runs in CI.

## Platform services
- `services/claude-sql/` → Cloud Run `claude-sql` (deployed by `.github/workflows/services.yml`, infra in `infra/claude_sql.tf`):
  Claude's admin SQL endpoint for all apps' Cloud SQL databases. POST `{db, sql, params}` with `Authorization: Bearer <token>`;
  `db` ∈ `<app>_<env>` / `core_<env>` (default `cellar_prod`). DDL/GRANT blocked; queries logged without parameter values.
  Token: `gcloud secrets versions access latest --secret=claude-sql-token --project labanos-platform`. MySQL user `claude`.
  Replaces the one.com `labanos.dk/sql.php` (investtracker), whose data is frozen since the move.

## fitness-buddy
- `infra/fitness_buddy.tf`: buckets, accounts and the Gemini key secret for `fitness-buddy-<env>` (workout composer and exercise
  pictures, used by Fitness Buddy and Health Buddy). No database. Code and deploy workflow live in `fitness_buddy`.
