# Cloud Photo Gallery — a multi-cloud term project (Azure + AWS)

**CSE 415 Fundamentals of Cloud Computing — Term Project · Emirhan Sak (20230808040)**

A small private photo gallery. Users sign in with **Microsoft Entra ID**, upload photos, and see them
in a grid. Every upload goes straight to a **private Amazon S3 bucket**; the upload **event**
(`s3:ObjectCreated`) triggers an **AWS Lambda** function that reads the image format and dimensions
and reports them back to the **Azure Functions API**, which stores them in **Azure Cosmos DB**. Everything is created with
**Terraform** and deployed by **GitHub Actions** using **OIDC** (no stored cloud credentials).

- **Live app:** https://stphotowebksop7v.z1.web.core.windows.net/ (API: https://func-photogal-ksop7v.azurewebsites.net/api/health)
- **Demo video:** https://youtu.be/qSwcOvSqcaw

![Running app: photo uploaded to S3, processed by AWS Lambda, stored in Cosmos DB](docs/app-screenshot.jpg)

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
    F -- "3. pre-signed PUT/GET URLs" --> U
    U -- "4. upload file" --> S3[("Amazon S3<br/>private bucket")]
    S3 -- "5. ObjectCreated event" --> L["AWS Lambda<br/>process-photo"]
    L -. "callback secret" .-> SM["AWS Secrets Manager"]
    L -- "6. POST /api/photos/processed" --> F

    subgraph Azure
      W
      F
      C
      KV
      E
    end
    subgraph AWS
      S3
      L
      SM
    end
```

**Request flow**

1. The browser signs the user in with Entra ID (MSAL.js, authorization code + PKCE) and gets an access
   token for the API scope `api://<client-id>/access_as_user`.
2. The front end calls the Azure Functions API with the bearer token. The API validates the token
   signature against the tenant JWKS, the issuer, audience, expiry and scope.
3. `POST /api/photos` creates a record (status `uploading`) in Cosmos DB and returns a 5-minute
   **pre-signed S3 PUT URL**. The bucket blocks all public access.
4. The browser uploads the file directly to S3 and sends the GA4 custom event **`upload_photo`**.
5. S3 emits an `ObjectCreated` event that invokes the Lambda (event-driven, not HTTP).
6. The Lambda reads the first bytes of the image, detects format / width / height and calls
   `POST /api/photos/processed` on Azure with a shared secret it reads from AWS Secrets Manager.
   The API checks the secret (stored in Azure Key Vault) and marks the photo `processed`.
   The gallery then shows the image through a short-lived pre-signed GET URL.

## Which component runs where, and why

| Component | Cloud / service | Why there |
|---|---|---|
| Web interface | **Azure** Storage static website | Free-tier friendly static hosting with HTTPS, no server, same cloud as the API |
| Backend API | **Azure** Functions (Consumption, Node 20) | Scales to zero, 1M free executions/month, native Entra ID ecosystem and Key Vault references |
| Database | **Azure** Cosmos DB for NoSQL (serverless) | Pay-per-request, no idle cost, JSON documents partitioned by user |
| Secrets (API) | **Azure** Key Vault (RBAC) | Cosmos key, AWS access key and callback secret; the Function App reads them through its managed identity |
| Authentication | **Microsoft Entra ID** app registration | Required by the assignment; SPA + exposed API scope, v2 access tokens |
| Object storage | **AWS** S3 private bucket (all public access blocked, SSE) | Cheap durable storage; S3 event notifications are the simplest native upload trigger |
| Serverless function (event) | **AWS** Lambda (Node 20), triggered by S3 `ObjectCreated` | Runs only when a file arrives, scales to zero, 1M free requests/month |
| Secrets (function) | **AWS** Secrets Manager | Lambda's callback secret, read at runtime with its IAM role |
| Analytics | Google Analytics 4 | `upload_photo`, `delete_photo` and `login` custom events |
| IaC | Terraform (azurerm, azuread, aws) | One stack, remote state in Azure Blob Storage with Entra auth and blob lease locking |
| CI/CD | GitHub Actions + OIDC | Plan on pull request, apply + deploy on merge to `main` |

**Cross-cloud communication:** Azure → AWS (the API signs S3 URLs with an IAM user restricted to
`s3:PutObject/GetObject` on `uploads/*`), and AWS → Azure (the Lambda calls the API callback endpoint).

## Repository layout

```
app/frontend/        static web app (HTML, CSS, MSAL.js bundled with esbuild, GA4)
app/api/             Azure Functions v4 (Node.js) HTTP API
app/lambda/          AWS Lambda (S3 trigger) + unit tests
infra/               Terraform: providers/backend, azure.tf, aws.tf, shared.tf, outputs.tf
bootstrap/           one-time scripts for what must exist before Terraform can run
.github/workflows/   ci.yml (PR: tests + terraform plan), deploy.yml (main: apply + deploy), destroy.yml
```

## Secrets — where they live

| Secret | Stored in | Used by |
|---|---|---|
| Cosmos DB key | Azure Key Vault `cosmos-key` | Function App (Key Vault reference) |
| AWS access key for S3 URL signing | Azure Key Vault `aws-access-key-id`, `aws-secret-access-key` | Function App (Key Vault reference) |
| Lambda → API callback secret | Azure Key Vault `callback-secret` **and** AWS Secrets Manager | API / Lambda |
| Cloud credentials for CI | *none* — GitHub OIDC federation to Azure (federated credential) and AWS (IAM OIDC provider + role) | GitHub Actions |

The repository contains only identifiers (tenant, subscription, client ID, AWS role ARN, GA4 measurement ID),
which are not secrets. Secret values are generated by Terraform (`random_password`, IAM access key,
Cosmos keys) and never written to the repo. Terraform state is remote and access-controlled.

## How to deploy

1. **Bootstrap once** (see *Created by hand* below):
   - Azure Cloud Shell: `bash bootstrap/azure-bootstrap.sh <owner>/<repo> <email>`
   - AWS CloudShell: `bash bootstrap/aws-bootstrap.sh <owner>/<repo> <email>`
2. Put the printed identifiers into `.github/workflows/*.yml` (`ARM_*`, `AWS_ROLE_ARN`, `GA_MEASUREMENT_ID`)
   and the state storage account name into `infra/providers.tf`.
3. Open a pull request → **CI** runs app tests, `terraform fmt/validate/plan` for both clouds.
4. Merge to `main` → **Deploy** runs `terraform apply`, deploys the API zip to Azure Functions,
   builds the front end, writes `config.js` from Terraform outputs and uploads it to the `$web` container,
   then smoke-tests `/api/health`.
5. Tear down: run the **Destroy environment** workflow (or `terraform destroy` in `infra/`).

## Created by hand (and why)

| Item | Why it is not in Terraform |
|---|---|
| Budget alerts (USD 5) on Azure and AWS | The assignment asks for them *before* building anything |
| Azure: state resource group + storage account + `tfstate` container | Terraform's remote state must exist before `terraform init` (chicken-and-egg) |
| Azure: `gh-actions-cloud-photo-gallery` app registration, federated credentials, Owner role, Graph `Application.ReadWrite.All` consent | This is the identity Terraform itself runs as; it cannot create itself |
| Azure: resource provider registration | One-time subscription setting; lets CI run with `resource_provider_registrations = "none"` |
| AWS: GitHub OIDC identity provider + `gh-actions-cloud-photo-gallery` role | Same chicken-and-egg reason as above |
| AWS: account plan settings (paid plan with a USD 20 monthly spending limit and cost controls, set before building; advanced features for IAM OIDC) | Account-level settings in the AWS Settings console, not resources. The USD 5 AWS budget alert itself is in Terraform (`aws_budgets_budget`) |
| Google Analytics 4 property + web stream | GA4 is not an Azure/AWS resource; created in the GA console |

All of these are scripted in `bootstrap/` so they are reproducible.

## Cost

Region choices: Azure `germanywestcentral` (allowed by the Azure for Students policy; the Function App runs in `belgiumcentral` because the student subscription has no Consumption-plan quota in germanywestcentral), AWS `eu-north-1` (Stockholm).

| Service | Pricing model | Expected cost for this project |
|---|---|---|
| Azure Functions (Consumption) | 1M executions + 400k GB-s free / month | $0 |
| Azure Cosmos DB serverless | per RU + storage | < $0.10 |
| Azure Storage (web + function storage) | per GB + transactions | < $0.05 |
| Azure Key Vault | $0.03 / 10k operations | < $0.01 |
| AWS S3 | per GB + requests (covered by AWS credits) | < $0.01 |
| AWS Lambda | 1M requests free / month | $0 |
| AWS Secrets Manager | $0.40 / secret / month, prorated (covered by AWS credits) | < $0.05 |
| **Total** | | **well under $1** (limit: $30) |

No always-on resources: no VMs, NAT gateways or Kubernetes. Everything scales to zero.

**Actual cost (13 December 2026, after deployment and testing):**

| Azure for Students credit (USD 99 of 100 left, December cost USD 0.00) | AWS credits (USD 0.00 used of 120) |
|---|---|
| ![Azure cost](docs/cost-azure.jpg) | ![AWS credits](docs/cost-aws.jpg) |

The project itself costs a few cents; the USD 1 already used from the Azure credit is mostly an earlier course homework (two VMs) on the same subscription.

## How to test it

1. Open the live app and choose **Sign in with Microsoft** (Entra ID).
2. Pick a JPEG/PNG/GIF/WebP file and press **Upload** — the card appears as `uploading`.
3. Within a few seconds the S3 event triggers the Lambda, which calls back the API: the card turns
   `processed` and shows the format, size and `by aws-lambda:eu-north-1`.
4. In GA4 → Reports → Realtime the `login` and `upload_photo` events appear.

## Contribution

| Member | Contribution |
|---|---|
| Emirhan Sak (20230808040) | Sole member: idea, architecture, application code, Terraform, CI/CD, deployment and demo |

## What I would improve

- Replace the IAM access key in Key Vault with web-identity federation (Azure managed identity token → AWS STS) so no long-lived key exists at all.
- Generate real thumbnails in the Lambda (resize with `sharp`) and store them in a second prefix.
- Split Terraform into one stack per cloud with separate state files and least-privilege CI roles.
- Add Application Insights / CloudWatch alarms and a custom domain with Azure Front Door.
