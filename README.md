# Cloud Photo Gallery — a multi-cloud term project (Azure + Google Cloud)

**CSE 415 Fundamentals of Cloud Computing — Term Project · Emirhan Sak (20230808040)**

A small private photo gallery. Users sign in with **Microsoft Entra ID**, upload photos, and see them
in a grid. Every upload goes straight to a **private Google Cloud Storage bucket**; the upload **event**
(Eventarc, `object.finalized`) triggers a **Cloud Run function** that reads the image format and
dimensions and reports them back to the **Azure Functions API**, which stores them in **Azure Cosmos DB**. Everything is created with
**Terraform** and deployed by **GitHub Actions** using **OIDC** (no stored cloud credentials).

- **Live app:** REPLACE_WEB_URL
- **Demo video:** REPLACE_VIDEO_LINK

## Architecture

```mermaid
flowchart LR
    U([User browser]) -- "1. sign in (MSAL)" --> E[Microsoft Entra ID]
    U -- "page + JS" --> W["Azure Storage<br/>static website"]
    U -- "GA4 events" --> GA[Google Analytics 4]
    U -- "2. REST + bearer token" --> F["Azure Functions<br/>HTTP API (Node 20)"]
    F -- "validate JWT (JWKS)" --> E
    F -- "photo records" --> C[("Azure Cosmos DB<br/>serverless")]
    F -. "Key Vault references" .-> KV["Azure Key Vault"]
    F -- "3. signed PUT/GET URLs" --> U
    U -- "4. upload file" --> GCS[("Cloud Storage<br/>private bucket")]
    GCS -- "5. object.finalized (Eventarc)" --> CF["Cloud Run function<br/>process-photo"]
    CF -. "callback secret" .-> SM["Secret Manager"]
    CF -- "6. POST /api/photos/processed" --> F

    subgraph Azure
      W
      F
      C
      KV
      E
    end
    subgraph Google Cloud
      GCS
      CF
      SM
    end
```

**Request flow**

1. The browser signs the user in with Entra ID (MSAL.js, authorization code + PKCE) and gets an access
   token for the API scope `api://<client-id>/access_as_user`.
2. The front end calls the Azure Functions API with the bearer token. The API validates the token
   signature against the tenant JWKS, the issuer, audience, expiry and scope.
3. `POST /api/photos` creates a record (status `uploading`) in Cosmos DB and returns a 5-minute
   **V4 signed Cloud Storage PUT URL**. The bucket has public access prevention enforced.
4. The browser uploads the file directly to Cloud Storage and sends the GA4 custom event **`upload_photo`**.
5. Cloud Storage emits `google.cloud.storage.object.v1.finalized`; Eventarc delivers it to the
   function (event-driven, not HTTP).
6. The function reads the first bytes of the image, detects format / width / height and calls
   `POST /api/photos/processed` on Azure with a shared secret injected from Google Secret Manager.
   The API checks the secret (stored in Azure Key Vault) and marks the photo `processed`.
   The gallery then shows the image through a short-lived signed GET URL.

## Which component runs where, and why

| Component | Cloud / service | Why there |
|---|---|---|
| Web interface | **Azure** Storage static website | Free-tier friendly static hosting with HTTPS, no server, same cloud as the API |
| Backend API | **Azure** Functions (Consumption, Node 20) | Scales to zero, 1M free executions/month, native Entra ID ecosystem and Key Vault references |
| Database | **Azure** Cosmos DB for NoSQL (serverless) | Pay-per-request, no idle cost, JSON documents partitioned by user |
| Secrets (API) | **Azure** Key Vault (RBAC) | Cosmos key, Google signer key and callback secret; the Function App reads them through its managed identity |
| Authentication | **Microsoft Entra ID** app registration | Required by the assignment; SPA + exposed API scope, v2 access tokens |
| Object storage | **Google Cloud** Storage, private bucket (uniform access, public access prevention) | 5 GB free; native Eventarc events on upload |
| Serverless function (event) | **Google Cloud** Run functions (2nd gen), Eventarc trigger `object.finalized` | Runs only when a file arrives, scales to zero, 2M free invocations/month |
| Secrets (function) | **Google** Secret Manager | Callback secret injected as an environment variable at runtime with the function's service account |
| Analytics | Google Analytics 4 | `upload_photo`, `delete_photo` and `login` custom events |
| IaC | Terraform (azurerm, azuread, google) | One stack, remote state in Azure Blob Storage with Entra auth and blob lease locking |
| CI/CD | GitHub Actions + OIDC | Plan on pull request, apply + deploy on merge to `main` |

**Cross-cloud communication:** Azure → Google Cloud (the API signs Cloud Storage URLs with a service
account that only has `storage.objectAdmin` on the uploads bucket), and Google Cloud → Azure (the
function calls the API callback endpoint).

## Repository layout

```
app/frontend/        static web app (HTML, CSS, MSAL.js bundled with esbuild, GA4)
app/api/             Azure Functions v4 (Node.js) HTTP API
app/function/        Google Cloud Run function (Cloud Storage trigger) + unit tests
infra/               Terraform: providers/backend, azure.tf, gcp.tf, shared.tf, outputs.tf
bootstrap/           one-time scripts for what must exist before Terraform can run
.github/workflows/   ci.yml (PR: tests + terraform plan), deploy.yml (main: apply + deploy), destroy.yml
```

## Secrets — where they live

| Secret | Stored in | Used by |
|---|---|---|
| Cosmos DB key | Azure Key Vault `cosmos-key` | Function App (Key Vault reference) |
| Google service-account key for URL signing | Azure Key Vault `gcp-signer-key` | Function App (Key Vault reference) |
| Function → API callback secret | Azure Key Vault `callback-secret` **and** Google Secret Manager `callback-secret` | API / function |
| Cloud credentials for CI | *none* — GitHub OIDC federation to Azure and Google Cloud (Workload Identity Federation) | GitHub Actions |

The repository contains only identifiers (tenant, subscription, client ID, GCP project / WIF provider, GA4 measurement ID),
which are not secrets. Secret values are generated by Terraform (`random_password`, service-account key,
Cosmos keys) and never written to the repo. Terraform state is remote and access-controlled.

## How to deploy

1. **Bootstrap once** (see *Created by hand* below):
   - Azure Cloud Shell: `bash bootstrap/azure-bootstrap.sh <owner>/<repo> <email>`
   - Google Cloud Shell: `bash bootstrap/gcp-bootstrap.sh <owner>/<repo>`
2. Put the printed identifiers into `.github/workflows/*.yml` (`ARM_*`, `GCP_*`, `TF_VAR_gcp_project_id`, `GA_MEASUREMENT_ID`)
   and the state storage account name into `infra/providers.tf`.
3. Open a pull request → **CI** runs app tests, `terraform fmt/validate/plan` for both clouds.
4. Merge to `main` → **Deploy** runs `terraform apply`, deploys the API zip to Azure Functions,
   builds the front end, writes `config.js` from Terraform outputs and uploads it to the `$web` container,
   then smoke-tests `/api/health`.
5. Tear down: run the **Destroy environment** workflow (or `terraform destroy` in `infra/`).

## Created by hand (and why)

| Item | Why it is not in Terraform |
|---|---|
| Budget alerts (USD 5) on Azure and Google Cloud | The assignment asks for them *before* building anything |
| Azure: state resource group + storage account + `tfstate` container | Terraform's remote state must exist before `terraform init` (chicken-and-egg) |
| Azure: `gh-actions-cloud-photo-gallery` app registration, federated credentials, Owner role, Graph `Application.ReadWrite.All` consent | This is the identity Terraform itself runs as; it cannot create itself |
| Azure: resource provider registration | One-time subscription setting; lets CI run with `resource_provider_registrations = "none"` |
| Google Cloud: project, billing link, API enablement | A project must exist (and be linked to the trial billing account) before Terraform can create anything in it |
| Google Cloud: Workload Identity pool/provider + `gh-actions` service account (Owner on the project) | Same chicken-and-egg reason as above |
| Google Analytics 4 property + web stream | GA4 is not an Azure/Google Cloud resource; created in the GA console |

All of these are scripted in `bootstrap/` so they are reproducible.

## Cost

Region choices: Azure `germanywestcentral` (allowed by the Azure for Students policy), Google Cloud `europe-west1` (Belgium).

| Service | Pricing model | Expected cost for this project |
|---|---|---|
| Azure Functions (Consumption) | 1M executions + 400k GB-s free / month | $0 |
| Azure Cosmos DB serverless | per RU + storage | < $0.10 |
| Azure Storage (web + function storage) | per GB + transactions | < $0.05 |
| Azure Key Vault | $0.03 / 10k operations | < $0.01 |
| Google Cloud Storage | 5 GB free (US regions), otherwise ~$0.02/GB (covered by trial credit) | < $0.01 |
| Cloud Run functions + Cloud Build | 2M invocations free / month; build minutes free tier | $0 |
| Secret Manager | 6 active versions free | $0 |
| Eventarc / Pub/Sub | free tier | $0 |
| **Total** | | **well under $1** (limit: $30) |

No always-on resources: no VMs, NAT gateways or Kubernetes. Everything scales to zero.

**Actual cost screenshots:** REPLACE_COST_SCREENSHOTS

## Contribution

| Member | Contribution |
|---|---|
| Emirhan Sak (20230808040) | Sole member: idea, architecture, application code, Terraform, CI/CD, deployment and demo |

## What I would improve

- Replace the Google service-account key in Key Vault with workload identity federation from the Azure managed identity, so no long-lived key exists at all.
- Generate real thumbnails in the function (resize with `sharp`) and store them in a second prefix.
- Split Terraform into one stack per cloud with separate state files and least-privilege CI roles.
- Add Application Insights / Cloud Monitoring alerts and a custom domain with Azure Front Door.
