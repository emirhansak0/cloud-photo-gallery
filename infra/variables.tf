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
