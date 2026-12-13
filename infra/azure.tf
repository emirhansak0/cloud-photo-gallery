# ---------------------------------------------------------------- Azure side
# Web front end (static website), HTTP API (Functions), database (Cosmos DB),
# secrets (Key Vault) and the Entra ID app registration used for sign-in.

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "main" {
  name     = "rg-photogallery"
  location = var.azure_location
  tags     = local.tags
}

# ---------- Web interface: Azure Storage static website
resource "azurerm_storage_account" "web" {
  name                            = "stphotoweb${local.suffix}"
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false

  static_website {
    index_document     = "index.html"
    error_404_document = "index.html"
  }
  tags = local.tags
}

# ---------- Database: Cosmos DB for NoSQL, serverless (pay per request, scales to zero)
resource "azurerm_cosmosdb_account" "db" {
  name                = "cosmos-photogal-${local.suffix}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.cosmos_location
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"

  capabilities {
    name = "EnableServerless"
  }
  consistency_policy {
    consistency_level = "Session"
  }
  geo_location {
    location          = var.cosmos_location
    failover_priority = 0
  }
  tags = local.tags
}

resource "azurerm_cosmosdb_sql_database" "app" {
  name                = "gallery"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.db.name
}

resource "azurerm_cosmosdb_sql_container" "photos" {
  name                = "photos"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.db.name
  database_name       = azurerm_cosmosdb_sql_database.app.name
  partition_key_paths = ["/userId"]
}

# ---------- Secrets: Key Vault (RBAC mode)
resource "azurerm_key_vault" "kv" {
  name                       = "kv-photogal-${local.suffix}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  enable_rbac_authorization  = true
  purge_protection_enabled   = false
  soft_delete_retention_days = 7
  tags                       = local.tags
}

# The pipeline identity writes the secrets ...
resource "azurerm_role_assignment" "ci_kv_officer" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# ... and RBAC needs a moment to propagate before the first secret write.
resource "time_sleep" "kv_rbac" {
  depends_on      = [azurerm_role_assignment.ci_kv_officer]
  create_duration = "60s"
}

resource "azurerm_key_vault_secret" "cosmos_key" {
  name         = "cosmos-key"
  value        = azurerm_cosmosdb_account.db.primary_key
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [time_sleep.kv_rbac]
}

resource "azurerm_key_vault_secret" "aws_access_key_id" {
  name         = "aws-access-key-id"
  value        = aws_iam_access_key.api.id
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [time_sleep.kv_rbac]
}

resource "azurerm_key_vault_secret" "aws_secret_access_key" {
  name         = "aws-secret-access-key"
  value        = aws_iam_access_key.api.secret
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [time_sleep.kv_rbac]
}

resource "azurerm_key_vault_secret" "callback" {
  name         = "callback-secret"
  value        = random_password.callback.result
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [time_sleep.kv_rbac]
}

# ---------- Backend: Azure Functions (Consumption plan = scales to zero)
resource "azurerm_storage_account" "func" {
  name                     = "stphotofunc${local.suffix}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = var.function_location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  min_tls_version          = "TLS1_2"
  tags                     = local.tags
}

resource "azurerm_service_plan" "func" {
  name                = "asp-photogal-${local.suffix}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.function_location
  os_type             = "Windows"
  sku_name            = "Y1"
  tags                = local.tags
}

resource "azurerm_windows_function_app" "api" {
  name                        = "func-photogal-${local.suffix}"
  resource_group_name         = azurerm_resource_group.main.name
  location                    = var.function_location
  service_plan_id             = azurerm_service_plan.func.id
  storage_account_name        = azurerm_storage_account.func.name
  storage_account_access_key  = azurerm_storage_account.func.primary_access_key
  https_only                  = true
  functions_extension_version = "~4"

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_stack {
      node_version = "~20"
    }
    cors {
      allowed_origins = [local.web_origin]
    }
  }

  app_settings = {
    WEBSITE_RUN_FROM_PACKAGE = "1"
    ENTRA_TENANT_ID          = data.azurerm_client_config.current.tenant_id
    ENTRA_API_CLIENT_ID      = azuread_application.web.client_id
    COSMOS_ENDPOINT          = azurerm_cosmosdb_account.db.endpoint
    COSMOS_DATABASE          = azurerm_cosmosdb_sql_database.app.name
    COSMOS_CONTAINER         = azurerm_cosmosdb_sql_container.photos.name
    UPLOADS_BUCKET           = aws_s3_bucket.uploads.bucket
    UPLOADS_BUCKET_REGION    = var.aws_region
    COSMOS_KEY               = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.cosmos_key.versionless_id})"
    AWS_ACCESS_KEY_ID        = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.aws_access_key_id.versionless_id})"
    AWS_SECRET_ACCESS_KEY    = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.aws_secret_access_key.versionless_id})"
    CALLBACK_SECRET          = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.callback.versionless_id})"
  }
  tags = local.tags
}

resource "azurerm_role_assignment" "api_kv_reader" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_windows_function_app.api.identity[0].principal_id
}

# The project owner may read secret metadata in the portal (for the demo); values stay in the vault.
resource "azurerm_role_assignment" "owner_kv_reader" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = var.owner_object_id
}

# The pipeline uploads the built front end into the $web container with its Entra identity.
resource "azurerm_role_assignment" "ci_web_blob" {
  scope                = azurerm_storage_account.web.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

# ---------- Authentication: Microsoft Entra ID app registration (SPA + API scope)
resource "random_uuid" "scope_id" {}

resource "azuread_application" "web" {
  display_name     = "Cloud Photo Gallery"
  sign_in_audience = "AzureADMyOrg"
  owners           = [data.azurerm_client_config.current.object_id]

  api {
    requested_access_token_version = 2
    oauth2_permission_scope {
      id                         = random_uuid.scope_id.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Use Cloud Photo Gallery"
      admin_consent_description  = "Allows the web app to call the photo gallery API as the signed-in user."
      user_consent_display_name  = "Use Cloud Photo Gallery"
      user_consent_description   = "Allows the web app to call the photo gallery API for you."
    }
  }

  single_page_application {
    redirect_uris = [local.web_url]
  }

  # identifier_uris is managed by azuread_application_identifier_uri below
  lifecycle {
    ignore_changes = [identifier_uris]
  }
}

resource "azuread_application_identifier_uri" "web" {
  application_id = azuread_application.web.id
  identifier_uri = "api://${azuread_application.web.client_id}"
}

resource "azuread_service_principal" "web" {
  client_id = azuread_application.web.client_id
  owners    = [data.azurerm_client_config.current.object_id]
}
