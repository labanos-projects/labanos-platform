#!/usr/bin/env bash
# One-time bootstrap for the labanos-platform Google Cloud project.
# Run it ONCE in Google Cloud Shell (console.cloud.google.com → the >_ icon, top right), logged in as the project owner:
#   ⋮ menu → Upload → pick this file, then:   bash bootstrap.sh
# (The repo is private, so uploading the file is simpler than cloning it in Cloud Shell.)
#
# It sets up what GitHub needs to manage everything else by code (infra/ + .github/workflows/infra.yml):
#   - turns on the Google Cloud APIs the platform uses
#   - a bucket for the OpenTofu state (versioned)
#   - a service account for infrastructure deploys (github-infra)
#   - Workload Identity Federation: GitHub Actions in labanos-projects/labanos-platform can act as that
#     service account without any stored key
# Safe to run again: every step checks whether it's already done.
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-labanos-platform}"
REGION="${REGION:-europe-west1}"
GITHUB_ORG="labanos-projects"
INFRA_REPO="labanos-projects/labanos-platform"
STATE_BUCKET="${PROJECT_ID}-tfstate"
POOL="github"
PROVIDER="github-actions"
INFRA_SA="github-infra"

gcloud config set project "$PROJECT_ID" >/dev/null
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"

if [ -z "$(gcloud billing projects describe "$PROJECT_ID" --format='value(billingEnabled)' 2>/dev/null | grep -i true)" ]; then
  echo "Billing is not enabled on $PROJECT_ID yet."
  echo "Link a billing account first: https://console.cloud.google.com/billing/linkedaccount?project=$PROJECT_ID"
  exit 1
fi

echo "== APIs"
gcloud services enable \
  iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  cloudresourcemanager.googleapis.com serviceusage.googleapis.com \
  storage.googleapis.com artifactregistry.googleapis.com run.googleapis.com \
  sqladmin.googleapis.com secretmanager.googleapis.com cloudscheduler.googleapis.com \
  cloudbilling.googleapis.com billingbudgets.googleapis.com

echo "== State bucket gs://$STATE_BUCKET"
if ! gcloud storage buckets describe "gs://$STATE_BUCKET" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://$STATE_BUCKET" --location="$REGION" --uniform-bucket-level-access --public-access-prevention
fi
gcloud storage buckets update "gs://$STATE_BUCKET" --versioning >/dev/null

echo "== Service account $INFRA_SA"
SA_EMAIL="${INFRA_SA}@${PROJECT_ID}.iam.gserviceaccount.com"
gcloud iam service-accounts describe "$SA_EMAIL" >/dev/null 2>&1 || \
  gcloud iam service-accounts create "$INFRA_SA" --display-name="GitHub Actions: infrastructure (labanos-platform)"
# Infrastructure-as-code manages the whole (single-purpose) project, so it gets owner on this project only.
gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:$SA_EMAIL" --role="roles/owner" --condition=None >/dev/null

echo "== Workload Identity Federation (GitHub → Google, no keys)"
gcloud iam workload-identity-pools describe "$POOL" --location=global >/dev/null 2>&1 || \
  gcloud iam workload-identity-pools create "$POOL" --location=global --display-name="GitHub Actions"
gcloud iam workload-identity-pools providers describe "$PROVIDER" --location=global --workload-identity-pool="$POOL" >/dev/null 2>&1 || \
  gcloud iam workload-identity-pools providers create-oidc "$PROVIDER" --location=global --workload-identity-pool="$POOL" \
    --display-name="GitHub labanos-projects" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.ref=assertion.ref" \
    --attribute-condition="assertion.repository_owner == '${GITHUB_ORG}'"
# Only the platform repo may act as the infrastructure account. App repos get their own, narrower accounts (made by infra/).
gcloud iam service-accounts add-iam-policy-binding "$SA_EMAIL" --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL}/attribute.repository/${INFRA_REPO}" >/dev/null

WIF_PROVIDER="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL}/providers/${PROVIDER}"
cat <<MSG

Done. Add these as ORGANISATION VARIABLES in GitHub (labanos-projects → Settings → Secrets and variables →
Actions → Variables tab → New organization variable). They are not secret.

  GCP_PROJECT_ID     = ${PROJECT_ID}
  GCP_REGION         = ${REGION}
  GCP_WIF_PROVIDER   = ${WIF_PROVIDER}
  GCP_INFRA_SA       = ${SA_EMAIL}

MSG
