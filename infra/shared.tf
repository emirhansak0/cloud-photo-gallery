resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

# Shared secret that the AWS Lambda sends to the Azure API on its callback.
# Stored in AWS Secrets Manager (read by Lambda) and Azure Key Vault (read by the API).
resource "random_password" "callback" {
  length  = 40
  special = false
}

locals {
  suffix     = random_string.suffix.result
  tags       = { Project = var.project, ManagedBy = "terraform" }
  web_url    = azurerm_storage_account.web.primary_web_endpoint # ends with "/"
  web_origin = trimsuffix(azurerm_storage_account.web.primary_web_endpoint, "/")
  api_url    = "https://${azurerm_windows_function_app.api.default_hostname}"
}
