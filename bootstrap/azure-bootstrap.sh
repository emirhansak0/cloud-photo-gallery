#!/usr/bin/env bash
# One-time Azure bootstrap (run in Azure Cloud Shell as the subscription owner).
# Creates what Terraform itself needs before it can run - see README "Created by hand".
#   usage: bash azure-bootstrap.sh <github-owner>/<repo> <alert-email>
set -euo pipefail
REPO="$1"; EMAIL="$2"
LOC=germanywestcentral
SUB=$(az account show --query id -o tsv)
TENANT=$(az account show --query tenantId -o tsv)

echo "== 1. Budget alert (USD 5 / month)"
az rest --method put \
  --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Consumption/budgets/photogallery-5usd?api-version=2023-05-01" \
  --body "{\"properties\":{\"category\":\"Cost\",\"amount\":5,\"timeGrain\":\"Monthly\",\"timePeriod\":{\"startDate\":\"$(date -u +%Y-%m-01)T00:00:00Z\"},\"notifications\":{\"actual80\":{\"enabled\":true,\"operator\":\"GreaterThan\",\"threshold\":80,\"contactEmails\":[\"$EMAIL\"]},\"forecast100\":{\"enabled\":true,\"operator\":\"GreaterThan\",\"threshold\":100,\"thresholdType\":\"Forecasted\",\"contactEmails\":[\"$EMAIL\"]}}}}" \
  -o none || echo "!! budget could not be created (see README)"

echo "== 2. Resource providers used by the project"
for p in Microsoft.Storage Microsoft.Web Microsoft.DocumentDB Microsoft.KeyVault Microsoft.Insights; do
  az provider register -n "$p" -o none
done

echo "== 3. Terraform remote state storage"
az group create -n rg-photogallery-tfstate -l "$LOC" -o none
SA="tfstatephoto$(openssl rand -hex 3)"
az storage account create -n "$SA" -g rg-photogallery-tfstate -l "$LOC" --sku Standard_LRS \
  --min-tls-version TLS1_2 --allow-blob-public-access false -o none
az storage container create -n tfstate --account-name "$SA" --auth-mode key -o none

echo "== 4. GitHub Actions identity (OIDC federation, no client secret)"
APPID=$(az ad app create --display-name "gh-actions-cloud-photo-gallery" --query appId -o tsv)
az ad sp create --id "$APPID" -o none || true
SPOID=$(az ad sp show --id "$APPID" --query id -o tsv)
for s in "main:ref:refs/heads/main" "pr:pull_request"; do
  name=${s%%:*}; subject=${s#*:}
  az ad app federated-credential create --id "$APPID" -o none --parameters \
    "{\"name\":\"github-$name\",\"issuer\":\"https://token.actions.githubusercontent.com\",\"subject\":\"repo:$REPO:$subject\",\"audiences\":[\"api://AzureADTokenExchange\"]}"
done

echo "== 5. Permissions for the pipeline identity"
sleep 20
az role assignment create --assignee-object-id "$SPOID" --assignee-principal-type ServicePrincipal \
  --role Owner --scope "/subscriptions/$SUB" -o none
az role assignment create --assignee-object-id "$SPOID" --assignee-principal-type ServicePrincipal \
  --role "Storage Blob Data Contributor" \
  --scope "$(az storage account show -n "$SA" -g rg-photogallery-tfstate --query id -o tsv)" -o none
# Microsoft Graph Application.ReadWrite.All, so Terraform can manage the Entra app registration.
# (Granted as an app role assignment through Microsoft Graph; "az ad app permission admin-consent"
#  does not work from Cloud Shell's managed identity.)
GRAPH_SP=$(az ad sp show --id 00000003-0000-0000-c000-000000000000 --query id -o tsv)
az rest --method post --url "https://graph.microsoft.com/v1.0/servicePrincipals/$GRAPH_SP/appRoleAssignedTo" \
  --body "{\"principalId\":\"$SPOID\",\"resourceId\":\"$GRAPH_SP\",\"appRoleId\":\"1bfefb4e-e0b5-418b-a88f-73c46d2cc8e9\"}" -o none

echo
echo "AZURE_CLIENT_ID=$APPID"
echo "AZURE_TENANT_ID=$TENANT"
echo "AZURE_SUBSCRIPTION_ID=$SUB"
echo "TFSTATE_ACCOUNT=$SA"
