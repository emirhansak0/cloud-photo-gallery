output "web_url" {
  value = local.web_url
}

output "web_storage_account" {
  value = azurerm_storage_account.web.name
}

output "api_url" {
  value = local.api_url
}

output "function_app_name" {
  value = azurerm_windows_function_app.api.name
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "entra_client_id" {
  value = azuread_application.web.client_id
}

output "entra_tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "api_scope" {
  value = "api://${azuread_application.web.client_id}/access_as_user"
}

output "key_vault_name" {
  value = azurerm_key_vault.kv.name
}

output "uploads_bucket" {
  value = aws_s3_bucket.uploads.bucket
}

output "lambda_function" {
  value = aws_lambda_function.process.function_name
}
