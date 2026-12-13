#!/usr/bin/env bash
# One-time Google Cloud bootstrap (run in Google Cloud Shell). See README "Created by hand".
#   usage: bash gcp-bootstrap.sh <github-owner>/<repo>
set -euo pipefail
REPO="$1"
PROJECT="${PROJECT:-photogallery-$(openssl rand -hex 3)}"   # re-run: PROJECT=<id> bash gcp-bootstrap.sh ...

echo "== 1. Project + billing (free trial billing account)"
gcloud projects describe "$PROJECT" >/dev/null 2>&1 || gcloud projects create "$PROJECT" --name="Cloud Photo Gallery"
gcloud config set project "$PROJECT"
gcloud services enable cloudbilling.googleapis.com
BILLING=$(gcloud billing accounts list --format='value(ACCOUNT_ID)' --filter='OPEN=True' | head -1)
[ -n "$BILLING" ] || BILLING=$(gcloud billing accounts list --format='value(name)' | head -1)
BILLING=${BILLING#billingAccounts/}
echo "billing account: $BILLING"
gcloud billing projects link "$PROJECT" --billing-account="$BILLING"

echo "== 2. APIs used by the project"
gcloud services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  cloudresourcemanager.googleapis.com serviceusage.googleapis.com storage.googleapis.com \
  cloudfunctions.googleapis.com run.googleapis.com eventarc.googleapis.com cloudbuild.googleapis.com \
  artifactregistry.googleapis.com secretmanager.googleapis.com pubsub.googleapis.com \
  logging.googleapis.com billingbudgets.googleapis.com

echo "== 3. Budget alert (USD 5)"
gcloud billing budgets create --billing-account="$BILLING" --display-name="photogallery-5usd" \
  --budget-amount=5USD --threshold-rule=percent=0.5 --threshold-rule=percent=0.8 --threshold-rule=percent=1.0 \
  || echo "!! budget could not be created (see README)"

echo "== 4. GitHub Actions identity (Workload Identity Federation, no keys)"
gcloud iam workload-identity-pools create github --location=global --display-name="GitHub Actions"
gcloud iam workload-identity-pools providers create-oidc github --location=global \
  --workload-identity-pool=github --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository" \
  --attribute-condition="assertion.repository=='$REPO'"
gcloud iam service-accounts create gh-actions --display-name="GitHub Actions (Terraform)"
SA="gh-actions@$PROJECT.iam.gserviceaccount.com"
PN=$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')
sleep 10
gcloud projects add-iam-policy-binding "$PROJECT" --member="serviceAccount:$SA" --role=roles/owner --condition=None >/dev/null
gcloud iam service-accounts add-iam-policy-binding "$SA" --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/$PN/locations/global/workloadIdentityPools/github/attribute.repository/$REPO" >/dev/null

echo
echo "GCP_PROJECT_ID=$PROJECT"
echo "GCP_WIF_PROVIDER=projects/$PN/locations/global/workloadIdentityPools/github/providers/github"
echo "GCP_SERVICE_ACCOUNT=$SA"
