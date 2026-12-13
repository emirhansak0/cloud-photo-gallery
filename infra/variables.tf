variable "project" {
  description = "Project name used in resource names and tags."
  type        = string
  default     = "cloud-photo-gallery"
}

variable "azure_location" {
  description = "Azure region (Azure for Students allows only a few European regions)."
  type        = string
  default     = "germanywestcentral"
}

variable "function_location" {
  description = "Azure region for the Function App (Consumption plan quota for students is 0 in germanywestcentral)."
  type        = string
  default     = "belgiumcentral"
}

variable "cosmos_location" {
  description = "Azure region for Cosmos DB (kept separate in case a region has no capacity)."
  type        = string
  default     = "germanywestcentral"
}

variable "aws_region" {
  description = "AWS region for S3, Lambda and Secrets Manager."
  type        = string
  default     = "eu-north-1"
}

variable "owner_object_id" {
  description = "Entra object ID of the project owner, allowed to view Key Vault secret names in the portal."
  type        = string
  default     = "7975001c-aa4d-44ab-a456-a56aad1c69e8"
}
