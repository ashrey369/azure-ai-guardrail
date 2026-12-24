#!/usr/bin/env bash
# Phase 3 of the guide: remote state + two OIDC identities. Run once, from the repo root,
# after `az login` and `gh auth login`. Usage: GH_OWNER=<you> ./bootstrap/bootstrap.sh
set -euo pipefail

# Git Bash on Windows rewrites arguments that start with "/" (like Azure resource IDs)
# into Windows paths. This turns that off so --scope /subscriptions/... reaches Azure intact.
export MSYS_NO_PATHCONV=1

: "${GH_OWNER:?Set GH_OWNER to your GitHub username}"
GH_REPO="${GH_REPO:-azure-ai-guardrail}"
LOCATION="${LOCATION:-eastus}"
SUB_ID=$(az account show --query id -o tsv)
TENANT_ID=$(az account show --query tenantId -o tsv)
STATE_SA="${STATE_SA:-sttfstate$(openssl rand -hex 4)}"

echo "Resource groups"
az group create -n rg-tfstate   -l "$LOCATION" --tags owner="$GH_OWNER" project=guardrail -o none
az group create -n rg-guardrail -l "$LOCATION" --tags owner="$GH_OWNER" project=guardrail -o none

echo "State storage: $STATE_SA"
az storage account create -n "$STATE_SA" -g rg-tfstate -l "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false --allow-shared-key-access false -o none
az storage account blob-service-properties update -n "$STATE_SA" -g rg-tfstate \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 7 -o none
STATE_SA_ID=$(az storage account show -n "$STATE_SA" -g rg-tfstate --query id -o tsv)
ME=$(az ad signed-in-user show --query id -o tsv)
az role assignment create --assignee "$ME" --role "Storage Blob Data Contributor" --scope "$STATE_SA_ID" -o none
echo "Waiting 60 seconds for the role assignment to apply"; sleep 60
az storage container create -n tfstate --account-name "$STATE_SA" --auth-mode login -o none

echo "Identities"
az identity create -n id-gh-plan  -g rg-tfstate -o none
az identity create -n id-gh-apply -g rg-tfstate -o none
PLAN_PID=$(az identity show -n id-gh-plan  -g rg-tfstate --query principalId -o tsv)
APPLY_PID=$(az identity show -n id-gh-apply -g rg-tfstate --query principalId -o tsv)
PLAN_CLIENT=$(az identity show -n id-gh-plan  -g rg-tfstate --query clientId -o tsv)
APPLY_CLIENT=$(az identity show -n id-gh-apply -g rg-tfstate --query clientId -o tsv)
APP_RG_ID=$(az group show -n rg-guardrail --query id -o tsv)
STATE_CONTAINER_SCOPE="$STATE_SA_ID/blobServices/default/containers/tfstate"

echo "Custom plan role"
# Relative path on purpose: Windows az cannot read Git Bash paths such as /tmp
sed "s|<SUB_ID>|$SUB_ID|" bootstrap/plan-role.json > bootstrap/plan-role.generated.json
az role definition create --role-definition @bootstrap/plan-role.generated.json -o none || \
  az role definition update --role-definition @bootstrap/plan-role.generated.json -o none
echo "Waiting 60 seconds for the role definition to replicate"; sleep 60

assign() { az role assignment create --assignee-object-id "$1" --assignee-principal-type ServicePrincipal \
  --role "$2" --scope "$3" -o none; }
assign "$PLAN_PID"  "Terraform Plan Reader - guardrail" "$APP_RG_ID"
assign "$PLAN_PID"  "Storage Blob Data Contributor"     "$STATE_CONTAINER_SCOPE"
for role in "Contributor" "Role Based Access Control Administrator" "Resource Policy Contributor"; do
  assign "$APPLY_PID" "$role" "$APP_RG_ID"
done
assign "$APPLY_PID" "Storage Blob Data Contributor" "$STATE_CONTAINER_SCOPE"

echo "Federated credentials (immutable subject format)"
OWNER_ID=$(gh api "repos/$GH_OWNER/$GH_REPO" --jq .owner.id)
REPO_ID=$(gh api "repos/$GH_OWNER/$GH_REPO" --jq .id)
SUBJECT_BASE="repo:${GH_OWNER}@${OWNER_ID}/${GH_REPO}@${REPO_ID}"
ISSUER=https://token.actions.githubusercontent.com
az identity federated-credential create -g rg-tfstate --identity-name id-gh-plan \
  --name gh-pull-request --issuer "$ISSUER" --subject "${SUBJECT_BASE}:pull_request" \
  --audiences api://AzureADTokenExchange -o none
az identity federated-credential create -g rg-tfstate --identity-name id-gh-apply \
  --name gh-env-production --issuer "$ISSUER" --subject "${SUBJECT_BASE}:environment:production" \
  --audiences api://AzureADTokenExchange -o none

echo "GitHub variables (identifiers only, no secrets)"
gh variable set AZURE_TENANT_ID       --repo "$GH_OWNER/$GH_REPO" --body "$TENANT_ID"
gh variable set AZURE_SUBSCRIPTION_ID --repo "$GH_OWNER/$GH_REPO" --body "$SUB_ID"
gh variable set AZURE_CLIENT_ID_PLAN  --repo "$GH_OWNER/$GH_REPO" --body "$PLAN_CLIENT"
gh variable set TF_STATE_RG           --repo "$GH_OWNER/$GH_REPO" --body rg-tfstate
gh variable set TF_STATE_SA           --repo "$GH_OWNER/$GH_REPO" --body "$STATE_SA"
gh variable set AZURE_CLIENT_ID_APPLY --repo "$GH_OWNER/$GH_REPO" --env production --body "$APPLY_CLIENT"

echo "Done. State storage account: $STATE_SA"
echo "Next: set ALERT_EMAIL, BUDGET_START_DATE and OWNER_TAG variables (Phase 4, step 2)."
